type note_candidate = {
  id : string;
  relative_path : string;
  filename : string;
  title : string;
  aliases : string list;
}

let canonical text = text |> Unicode_string.normalize |> Unicode_string.lowercase

type index = {
  all : note_candidate list;
  sort_keys : (string, int * string) Hashtbl.t;
  by_filename : (string, note_candidate) Hashtbl.t;
  by_alias : (string, note_candidate) Hashtbl.t;
  by_title : (string, note_candidate) Hashtbl.t;
}

let path_without_extension path = Filename.remove_extension path

let starts_with ~prefix value =
  let prefix_length = String.length prefix in
  String.length value >= prefix_length
  && String.sub value 0 prefix_length = prefix

let path_prefix target =
  match List.rev (String.split_on_char '/' target) with
  | [] | [ _ ] -> None
  | _ :: reversed_prefix ->
      Some (String.concat "/" (List.rev reversed_prefix))

let candidate_path_key candidate = path_without_extension candidate.relative_path
let path_segments path = String.split_on_char '/' path

let suffixes path =
  let rec loop acc = function
    | [] -> List.rev acc
    | _ :: rest as parts -> loop (String.concat "/" parts :: acc) rest
  in
  loop [] (path_segments path)

let shortest_unique_suffix_length all candidate =
  let path = candidate_path_key candidate |> canonical in
  let all_paths =
    List.map (fun candidate -> candidate_path_key candidate |> canonical) all
  in
  suffixes path
  |> List.find_opt (fun suffix ->
         all_paths
         |> List.filter (fun candidate_path ->
                String.equal candidate_path suffix
                || String.ends_with ~suffix:("/" ^ suffix) candidate_path)
         |> List.length
         |> Int.equal 1)
  |> Option.value ~default:path
  |> String.length

let candidate_sort_key all candidate =
  ( shortest_unique_suffix_length all candidate,
    canonical (candidate_path_key candidate) )

let candidate_sort sort_keys left right =
  let left_key = Hashtbl.find sort_keys left.id in
  let right_key = Hashtbl.find sort_keys right.id in
  match Int.compare (fst left_key) (fst right_key) with
  | 0 -> String.compare (snd left_key) (snd right_key)
  | value -> value

let choose_candidate index candidates =
  match List.sort (candidate_sort index.sort_keys) candidates with
  | [] -> None
  | candidate :: _ -> Some candidate.id

let under_prefix prefix candidate =
  starts_with ~prefix:(canonical prefix ^ "/")
    (canonical (candidate_path_key candidate))

let matches_path_suffix target candidate =
  let path = candidate_path_key candidate |> canonical in
  let target = canonical target in
  String.equal path target || String.ends_with ~suffix:("/" ^ target) path

let filename_stem filename =
  filename |> Filename.basename |> Filename.remove_extension

let add_candidate table key candidate =
  Hashtbl.add table (canonical key) candidate

let build candidates =
  let size = max 16 (List.length candidates) in
  let by_filename = Hashtbl.create size in
  let by_alias = Hashtbl.create size in
  let by_title = Hashtbl.create size in
  let sort_keys = Hashtbl.create size in
  List.iter
    (fun candidate ->
      Hashtbl.replace sort_keys candidate.id (candidate_sort_key candidates candidate);
      add_candidate by_filename (filename_stem candidate.filename) candidate;
      (* inv-n9xe: the clean (timestamp-stripped) stem also resolves, so
         `[[nbis]]` reaches a note stored as `202606191451-nbis.md`. *)
      add_candidate by_filename (Slug.clean_stem (filename_stem candidate.filename)) candidate;
      add_candidate by_title candidate.title candidate;
      List.iter (fun alias -> add_candidate by_alias alias candidate) candidate.aliases)
    candidates;
  { all = candidates; sort_keys; by_filename; by_alias; by_title }

let resolve index target =
  let basename = Filename.basename target in
  let target_key = canonical basename in
  let candidates table key = Hashtbl.find_all table (canonical key) in
  let filename_matches, alias_matches, title_matches =
    match path_prefix target with
    | None ->
        ( candidates index.by_filename basename,
          candidates index.by_alias target,
          candidates index.by_title target )
    | Some prefix ->
        let scoped =
          List.filter
            (fun candidate ->
              under_prefix prefix candidate || matches_path_suffix target candidate)
            index.all
        in
        ( List.filter
            (fun candidate ->
              String.equal (canonical (filename_stem candidate.filename)) target_key)
            scoped,
          List.filter
            (fun candidate ->
              List.exists
                (fun alias -> String.equal (canonical alias) target_key)
                candidate.aliases)
            scoped,
          List.filter
            (fun candidate -> String.equal (canonical candidate.title) target_key)
            scoped )
  in
  (* Path-scoped lookups filter the candidate set, but the sort key stays global
     so the same target text keeps the same deterministic winner everywhere. *)
  match choose_candidate index filename_matches with
  | Some _ as id -> id
  | None -> (
      match choose_candidate index alias_matches with
      | Some _ as id -> id
      | None -> choose_candidate index title_matches)

let resolve_candidate candidates target = resolve (build candidates) target
