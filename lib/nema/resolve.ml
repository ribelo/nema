type document = {
  path : string;
  title : string;
  aliases : string list;
}

type index = {
  all : document list;
  by_filename : (string, document) Hashtbl.t;
  by_path : (string, document) Hashtbl.t;
  by_alias : (string, document) Hashtbl.t;
}

let canonical text =
  text |> Unicode_string.normalize |> Unicode_string.lowercase

let path_without_extension path = Filename.remove_extension path

let filename_stem path =
  path |> Filename.basename |> Filename.remove_extension

let add table key document = Hashtbl.add table (canonical key) document

let build documents =
  let size = max 16 (List.length documents) in
  let by_filename = Hashtbl.create size in
  let by_path = Hashtbl.create size in
  let by_alias = Hashtbl.create size in
  List.iter
    (fun (document : document) ->
      Hashtbl.replace by_path (canonical document.path) document;
      Hashtbl.replace by_path
        (canonical (path_without_extension document.path))
        document;
      add by_filename (filename_stem document.path) document;
      List.iter (fun alias -> add by_alias alias document) document.aliases)
    documents;
  { all = documents; by_filename; by_path; by_alias }

let unique_paths documents =
  documents
  |> List.map (fun (d : document) -> d.path)
  |> List.sort_uniq String.compare

let choose_unique = function
  | [ path ] -> Ok path
  | [] -> Error `Not_found
  | _ -> Error `Ambiguous

let normalize_relative ~source_path target =
  let source_dir = Filename.dirname source_path in
  let combined = if source_dir = "." then target else source_dir ^ "/" ^ target in
  let rec fold acc = function
    | [] -> Some (String.concat "/" (List.rev acc))
    | "" :: rest | "." :: rest -> fold acc rest
    | ".." :: rest -> (
        match acc with [] -> None | _ :: acc -> fold acc rest)
    | segment :: rest -> fold (segment :: acc) rest
  in
  fold [] (String.split_on_char '/' combined)

let resolve_document ?(source_relative = false) index ~source_path target =
  let target = String.trim target in
  let find_path path = Hashtbl.find_opt index.by_path (canonical path) in
  if target = "" then Option.map (fun document -> document.path) (find_path source_path)
  else
    let relative =
      source_relative
      ||
      String.starts_with ~prefix:"./" target
      || String.starts_with ~prefix:"../" target
    in
    if relative then
      match normalize_relative ~source_path target with
      | None -> None
      | Some path -> Option.map (fun document -> document.path) (find_path path)
    else
      let source_dir = Filename.dirname source_path in
      let local = if source_dir = "." then target else source_dir ^ "/" ^ target in
      let direct =
        if String.contains target '/' then find_path target else find_path local
      in
      match direct with
      | Some document -> Some document.path
      | None -> (
          let basename = Filename.basename target in
          let matches table key = Hashtbl.find_all table (canonical key) in
          let candidates =
            matches index.by_filename basename @ matches index.by_alias target
          in
          match unique_paths candidates with
          | [ path ] -> Some path
          | _ ->
              let target_key = canonical (path_without_extension target) in
              let suffix_matches =
                index.all
                |> List.filter (fun (document : document) ->
                       let path_key =
                         canonical (path_without_extension document.path)
                       in
                       String.equal path_key target_key
                       || String.ends_with ~suffix:("/" ^ target_key) path_key)
                |> unique_paths
              in
              (match suffix_matches with [ path ] -> Some path | _ -> None))

let resolve_ref index ref_ =
  if not (Filename.is_relative ref_) then Error `Not_found
  else
    match Filter.normalize_vault_path ref_ with
    | Ok path -> (
        match Hashtbl.find_opt index.by_path (canonical path) with
        | Some document -> Ok document.path
        | None ->
            let basename = Filename.basename path in
            let candidates =
              Hashtbl.find_all index.by_filename (canonical basename)
              @ Hashtbl.find_all index.by_alias (canonical path)
              @ Hashtbl.find_all index.by_alias (canonical basename)
              |> unique_paths
            in
            choose_unique candidates)
    | Error _ ->
        (* An arbitrary alias may not be a valid Vault path. Invalid path syntax
           must not, however, fall back to a guessed basename. *)
        let candidates =
          Hashtbl.find_all index.by_alias (canonical ref_) |> unique_paths
        in
        choose_unique candidates
