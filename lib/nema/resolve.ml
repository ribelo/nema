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
  by_title : (string, document) Hashtbl.t;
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
  let by_title = Hashtbl.create size in
  List.iter
    (fun (document : document) ->
      Hashtbl.replace by_path (canonical document.path) document;
      Hashtbl.replace by_path
        (canonical (path_without_extension document.path))
        document;
      add by_filename (filename_stem document.path) document;
      add by_filename (Slug.clean_stem (filename_stem document.path)) document;
      add by_title document.title document;
      List.iter (fun alias -> add by_alias alias document) document.aliases)
    documents;
  { all = documents; by_filename; by_path; by_alias; by_title }

let unique_paths documents =
  documents
  |> List.map (fun (d : document) -> d.path)
  |> List.sort_uniq String.compare

let resolve_document index target =
  if target = "" then None
  else
    let target = String.trim target in
    match Hashtbl.find_opt index.by_path (canonical target) with
    | Some document -> Some document.path
    | None -> (
        let basename = Filename.basename target in
        let matches table key = Hashtbl.find_all table (canonical key) in
        let candidates =
          matches index.by_filename basename
          @ matches index.by_alias target
          @ matches index.by_title target
        in
        match unique_paths candidates with
        | [ path ] -> Some path
        | _ ->
            (* Path-suffix match: notes/foo.md for target notes/foo or foo *)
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
  if Filename.is_relative ref_ |> not then Error `Not_found
  else
    match Filter.normalize_vault_path ref_ with
    | Ok path -> (
        match Hashtbl.find_opt index.by_path (canonical path) with
        | Some document -> Ok document.path
        | None -> (
            match resolve_document index ref_ with
            | Some path -> Ok path
            | None -> Error `Not_found))
    | Error _ -> (
        match resolve_document index ref_ with
        | Some path -> Ok path
        | None ->
            let basename = Filename.basename ref_ in
            let candidates =
              Hashtbl.find_all index.by_filename (canonical basename)
              |> unique_paths
            in
            (match candidates with
            | [] -> Error `Not_found
            | [ path ] -> Ok path
            | _ -> Error `Ambiguous))
