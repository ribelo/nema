type error =
  | File_error of string
  | Parse_error of Parse_error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Embedding_error of string
  | Duplicate_note_id of {
      id : string;
      existing_path : string;
      new_path : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

let pp_error ppf = function
  | File_error message -> Format.pp_print_string ppf message
  | Parse_error error -> Parse_error.pp ppf error
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Embedding_error message -> Format.pp_print_string ppf message
  | Duplicate_note_id { id; existing_path; new_path } ->
      Format.fprintf ppf
        "duplicate note id %S: already used by %S, cannot index %S; fix frontmatter id or delete/recreate the workspace"
        id existing_path new_path
  | Duplicate_block_id { note_id; block_id } ->
      Format.fprintf ppf
        "duplicate block id %S in note %S; make block ids unique before indexing"
        block_id note_id

type summary = {
  files_scanned : int;
  files_indexed : int;
  files_skipped : int;
  files_deleted : int;
  files_failed : int;
}

type drift_summary = {
  files_scanned : int;
  files_current : int;
  files_new : int;
  files_changed : int;
  files_deleted : int;
  files_failed : int;
}

type embedding_summary = {
  sections_scanned : int;
  sections_embedded : int;
  sections_skipped : int;
  sections_failed : int;
}

type embedding_provider = {
  model_id : string;
  dimensions : int;
  config_hash : string;
  embed : string list -> (float list list, error) Eta.Effect.t;
}

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let trim_slashes path =
  let length = String.length path in
  let start = ref 0 in
  while !start < length && path.[!start] = '/' do
    incr start
  done;
  let stop = ref length in
  while !stop > !start && path.[!stop - 1] = '/' do
    decr stop
  done;
  String.sub path !start (!stop - !start)

let relative_path ~root path =
  let root = trim_slashes root in
  let path = trim_slashes path in
  let prefix = root ^ "/" in
  if String.length path >= String.length prefix
     && String.sub path 0 (String.length prefix) = prefix
  then String.sub path (String.length prefix) (String.length path - String.length prefix)
  else Filename.basename path

let drop_markdown_extension path =
  if Filename.check_suffix path ".markdown" then
    String.sub path 0 (String.length path - String.length ".markdown")
  else if Filename.check_suffix path ".md" then
    String.sub path 0 (String.length path - String.length ".md")
  else path

let contains_parent_segment path =
  path
  |> String.map (function '\\' -> '/' | char -> char)
  |> String.split_on_char '/'
  |> List.exists (String.equal "..")

let windows_absolute_target target =
  let target = String.map (function '\\' -> '/' | char -> char) target in
  String.starts_with ~prefix:"//" target
  || (String.length target >= 3
     && (match target.[0] with 'A' .. 'Z' | 'a' .. 'z' -> true | _ -> false)
     && target.[1] = ':'
     && target.[2] = '/')

let unsafe_wikilink_target target =
  (not (Filename.is_relative target))
  || contains_parent_segment target
  || windows_absolute_target target

let yaml_string key fields =
  List.find_map
    (fun (name, value) ->
      if String.equal name key then
        match value with Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some value | _ -> None
      else None)
    fields

let substring source start stop = String.sub source start (max 0 (stop - start))

let uniq strings =
  List.fold_left
    (fun acc value -> if List.exists (String.equal value) acc then acc else value :: acc)
    [] strings
  |> List.rev

let json_for_db value = Output.Json.to_string value

let frontmatter_fields = function
  | None -> "{}"
  | Some (frontmatter : Ast.frontmatter) ->
      Output.Json.Object
        [
          ("raw", String frontmatter.raw);
          ( "fields",
            Object
              (List.map
                 (fun (key, value) -> (key, Json_view.yaml value))
                 frontmatter.fields) );
        ]
      |> json_for_db

let yaml_string_list key fields =
  List.find_map
    (fun (name, value) ->
      if String.equal name key then
        match value with
        | Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some [ value ]
        | Yaml_list values ->
            let values =
              List.filter_map
                (function
                  | Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some value
                  | _ -> None)
                values
            in
            Some values
        | _ -> Some []
      else None)
    fields
  |> Option.value ~default:[]

let frontmatter_tags fields =
  let strip_hash tag =
    if String.length tag > 0 && tag.[0] = '#' then
      String.sub tag 1 (String.length tag - 1)
    else tag
  in
  yaml_string_list "tags" fields @ yaml_string_list "tag" fields
  |> List.map strip_hash
  |> List.filter (fun tag -> tag <> "")

let universal_frontmatter_keys =
  [ "kind"; "id"; "title"; "created"; "modified"; "aliases"; "tags"; "tag" ]

let is_string_scalar = function
  | Ast.Yaml_string _ | Yaml_date _ | Yaml_number _ -> true
  | _ -> false

let validate_list_of_strings name values =
  List.fold_left
    (fun result item ->
      match result with
      | Error _ as error -> error
      | Ok () ->
          if is_string_scalar item then Ok ()
          else Error (name ^ " must be a list of strings"))
    (Ok ()) values

let validate_universal_key name value =
  match name with
  | "id" | "kind" | "title" ->
      if is_string_scalar value then Ok ()
      else Error (name ^ " must be a string")
  | "created" -> (
      match value with
      | Ast.Yaml_string text | Yaml_date text | Yaml_number text ->
          let n = String.length text in
          let is_digit = function '0' .. '9' -> true | _ -> false in
          if
            n >= 10
            && is_digit text.[0]
            && is_digit text.[1]
            && is_digit text.[2]
            && is_digit text.[3]
            && text.[4] = '-'
            && is_digit text.[5]
            && is_digit text.[6]
            && text.[7] = '-'
            && is_digit text.[8]
            && is_digit text.[9]
            && (n = 10 || text.[10] = 'T' || text.[10] = ' ')
          then Ok ()
          else Error (name ^ " must be a valid ISO 8601 date or datetime")
      | _ -> Error (name ^ " must be a string"))
  | "aliases" | "tags" | "tag" -> (
      match value with
      | Ast.Yaml_string _ | Yaml_date _ | Yaml_number _ -> Ok ()
      | Yaml_list values -> validate_list_of_strings name values
      | _ -> Error (name ^ " must be a string or list of strings"))
  | _ -> Ok ()

let frontmatter_scalar_text = function
  | Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some value
  | Yaml_bool true -> Some "true"
  | Yaml_bool false -> Some "false"
  | Yaml_null | Yaml_list _ | Yaml_object _ -> None

let exact_wikilink text =
  match Parser.parse (text ^ "\n") with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Wikilink link; _ } ]; _ } ]; _ } ->
      Ok link
  | Ok _ | Error _ -> Error "must be an exact wikilink string"

let validate_relation_link field value =
  match frontmatter_scalar_text value with
  | None -> Error (field ^ " must be a wikilink string")
  | Some text -> (
      match exact_wikilink text with
      | Error message -> Error (field ^ " " ^ message)
      | Ok link when link.Ast.heading <> None || link.block <> None ->
          Error (field ^ " must target a note, not a section or block")
      | Ok _ -> Ok ())

let validate_field_value field_name (rule : Config.note_field) value =
  match rule.field_type with
  | Config.Field_string -> (
      match value with
      | Ast.Yaml_string _ | Yaml_date _ -> Ok ()
      | _ -> Error (field_name ^ " must be a string"))
  | Config.Field_number -> (
      match value with
      | Ast.Yaml_number _ -> Ok ()
      | _ -> Error (field_name ^ " must be a number"))
  | Config.Field_bool -> (
      match value with
      | Ast.Yaml_bool _ -> Ok ()
      | _ -> Error (field_name ^ " must be a bool"))
  | Config.Field_enum values -> (
      match frontmatter_scalar_text value with
      | Some value when List.exists (String.equal value) values -> Ok ()
      | Some value ->
          Error
            (Printf.sprintf "%s must be one of [%s], got %S" field_name
               (String.concat ", " values) value)
      | None -> Error (field_name ^ " must be a scalar enum value"))
  | Config.Field_link -> validate_relation_link field_name value
  | Config.Field_link_list -> (
      match value with
      | Ast.Yaml_list values ->
          values
          |> List.mapi (fun index value ->
                 validate_relation_link
                   (Printf.sprintf "%s[%d]" field_name index)
                   value)
          |> List.fold_left
               (fun result item ->
                 match (result, item) with
                 | Error _ as error, _ | _, (Error _ as error) -> error
                 | Ok (), Ok () -> Ok ())
               (Ok ())
      | _ -> Error (field_name ^ " must be a list of wikilink strings"))

let frontmatter_error path message =
  File_error
    (Printf.sprintf "frontmatter validation failed for %s: %s" path message)

let resolve_frontmatter_kind ~path ~(config : Config.t) fields =
  let resolve kind =
    match Config.find_note_kind config kind with
    | None -> Error (frontmatter_error path (Printf.sprintf "unknown kind %S" kind))
    | Some kind_config -> Ok (kind, kind_config)
  in
  match yaml_string "kind" fields with
  | Some kind -> resolve kind
  | None -> (
      match config.kindless_kind with
      | None -> Error (frontmatter_error path "missing kind")
      | Some kind -> resolve kind)

let validate_frontmatter ~path ~(config : Config.t) frontmatter =
  let fields =
    match frontmatter with
    | None -> []
    | Some (frontmatter : Ast.frontmatter) -> frontmatter.fields
  in
  match resolve_frontmatter_kind ~path ~config fields with
  | Error _ as error -> error
  | Ok (kind, kind_config) ->
      let field_rule name = List.assoc_opt name kind_config.fields in
      let rec require_fields = function
        | [] -> Ok ()
        | field :: rest ->
            if String.equal field "kind" || List.mem_assoc field fields then
              require_fields rest
            else
              Error
                (frontmatter_error path
                   (Printf.sprintf "required field %S is missing" field))
      in
      let validate_one (name, value) =
        if List.exists (String.equal name) universal_frontmatter_keys then
          match validate_universal_key name value with
          | Ok () -> Ok ()
          | Error message -> Error (frontmatter_error path message)
        else
          match field_rule name with
          | None when kind_config.extra_fields -> Ok ()
          | None ->
              Error
                (frontmatter_error path
                   (Printf.sprintf "field %S is not declared for kind %S" name kind))
          | Some rule -> (
              match validate_field_value name rule value with
              | Ok () -> Ok ()
              | Error message -> Error (frontmatter_error path message))
      in
      let rec validate_fields = function
        | [] -> Ok ()
        | field :: rest -> (
            match validate_one field with
            | Error _ as error -> error
            | Ok () -> validate_fields rest)
      in
      match require_fields kind_config.required with
      | Error _ as error -> error
      | Ok () -> (
          match validate_fields fields with
          | Error _ as error -> error
          | Ok () -> Ok (kind, kind_config))

let inline_field_values fields =
  fields
  |> List.rev
  |> List.map (fun (key, value) ->
         Output.Json.Object
           [ ("key", Output.Json.String key); ("value", Output.Json.String value) ])
  |> fun fields -> json_for_db (List fields)

let yaml_value_type = function
  | Ast.Yaml_null -> "null"
  | Yaml_bool _ -> "bool"
  | Yaml_number _ -> "number"
  | Yaml_date _ | Yaml_string _ -> "string"
  | Yaml_list _ -> "list"
  | Yaml_object _ -> "object"

let yaml_string_value = function
  | Ast.Yaml_date value | Yaml_string value -> Some value
  | _ -> None

let yaml_number_value = function
  | Ast.Yaml_number value -> float_of_string_opt value
  | _ -> None

let yaml_bool_value = function
  | Ast.Yaml_bool value -> Some value
  | _ -> None

let escape_for_id text =
  String.concat ""
    (List.map
       (function
         | '\\' -> "\\\\"
         | '.' -> "\\."
         | '[' -> "\\["
         | ']' -> "\\]"
         | ch -> String.make 1 ch)
       (List.init (String.length text) (fun i -> text.[i])))

let note_field_row ~note_id ~key ~path ~id_path ~ordinal value =
  {
    Indexer_note_writer.id = note_id ^ "$" ^ id_path;
    key;
    path;
    ordinal = Int64.of_int ordinal;
    value_type = yaml_value_type value;
    string_value = yaml_string_value value;
    number_value = yaml_number_value value;
    bool_value = yaml_bool_value value;
    json_value = Json_view.yaml value |> json_for_db;
  }

let build_note_fields ~note_id ~kind_config fields =
  let declared_fields = List.map fst kind_config.Config.fields in
  let is_projected_elsewhere key =
    List.exists (String.equal key) universal_frontmatter_keys
    || List.exists (String.equal key) declared_fields
  in
  let rec flatten acc ~key ~path ~id_path ~ordinal value =
    match value with
    | Ast.Yaml_list [] | Yaml_object [] ->
        note_field_row ~note_id ~key ~path ~id_path ~ordinal value :: acc
    | Yaml_list values ->
        values
        |> List.mapi (fun index value -> (index, value))
        |> List.fold_left
             (fun acc (index, value) ->
               flatten acc ~key
                 ~path:(Printf.sprintf "%s[%d]" path index)
                 ~id_path:(Printf.sprintf "%s[%d]" id_path index)
                 ~ordinal:index value)
             acc
    | Yaml_object fields ->
        fields
        |> List.fold_left
             (fun acc (child_key, value) ->
               flatten acc ~key
                 ~path:(path ^ "." ^ child_key)
                 ~id_path:(id_path ^ "." ^ escape_for_id child_key)
                 ~ordinal value)
             acc
    | Yaml_null | Yaml_bool _ | Yaml_number _ | Yaml_date _ | Yaml_string _ ->
        note_field_row ~note_id ~key ~path ~id_path ~ordinal value :: acc
  in
  fields
  |> List.fold_left
       (fun acc (key, value) ->
         if is_projected_elsewhere key then acc
         else
           flatten acc ~key ~path:key ~id_path:(escape_for_id key) ~ordinal:0
             value)
       []
  |> List.rev

let scalar_null = function
  | Config.Field_string | Config.Field_enum _ ->
      Indexer_note_writer.Scalar_string None
  | Config.Field_number -> Indexer_note_writer.Scalar_number None
  | Config.Field_bool -> Indexer_note_writer.Scalar_bool None
  | Config.Field_link | Config.Field_link_list ->
      invalid_arg "link fields are not scalar columns"

let scalar_value field_name field_type value =
  match field_type with
  | Config.Field_string -> (
      match value with
      | Ast.Yaml_string text | Yaml_date text ->
          Ok (Indexer_note_writer.Scalar_string (Some text))
      | _ -> Error (field_name ^ " must be a string"))
  | Config.Field_enum _ -> (
      match frontmatter_scalar_text value with
      | Some text -> Ok (Indexer_note_writer.Scalar_string (Some text))
      | None -> Error (field_name ^ " must be a scalar enum value"))
  | Config.Field_number -> (
      match value with
      | Ast.Yaml_number text -> (
          match float_of_string_opt text with
          | Some number -> Ok (Indexer_note_writer.Scalar_number (Some number))
          | None -> Error (field_name ^ " must be a number"))
      | _ -> Error (field_name ^ " must be a number"))
  | Config.Field_bool -> (
      match value with
      | Ast.Yaml_bool value -> Ok (Indexer_note_writer.Scalar_bool (Some value))
      | _ -> Error (field_name ^ " must be a bool"))
  | Config.Field_link | Config.Field_link_list ->
      invalid_arg "link fields are not scalar columns"

let build_note_scalars ~config ~kind_config fields =
  let kind_field name = List.assoc_opt name kind_config.Config.fields in
  Config.declared_scalar_fields config
  |> List.fold_left
       (fun result (column, global_type) ->
         Result.bind result (fun acc ->
             match kind_field column with
             | Some rule -> (
                 match List.assoc_opt column fields with
                 | None ->
                     Ok
                       ({
                          Indexer_note_writer.column;
                          value = scalar_null rule.field_type;
                        }
                       :: acc)
                 | Some value ->
                     scalar_value column rule.field_type value
                     |> Result.map (fun value ->
                            { Indexer_note_writer.column; value } :: acc))
             | None ->
                 Ok
                   ({
                      Indexer_note_writer.column;
                      value = scalar_null global_type;
                    }
                   :: acc)))
       (Ok [])
  |> Result.map List.rev

let exec operation ?params conn statement =
  Db.Connection.exec ?params conn statement |> db operation

let rec ensure_dir path =
  if Sys.file_exists path then
    if Sys.is_directory path then Ok ()
    else Error (File_error (path ^ " exists and is not a directory"))
  else
    try
      Result.bind (ensure_dir (Filename.dirname path)) (fun () ->
          Unix.mkdir path 0o755;
          Ok ())
    with
    | Unix.Unix_error (_, _, message) | Sys_error message ->
        Error (File_error message)

let read_lock_holder path =
  try
    match String.trim (In_channel.with_open_bin path In_channel.input_all) with
    | "" -> "unknown"
    | pid -> pid
  with Sys_error _ -> "unknown"

let lock_held_error path =
  Error
    (File_error
       (Printf.sprintf "vault is locked by another nema process: %s (pid %s)"
          path (read_lock_holder path)))

let write_lock_holder fd =
  let pid = string_of_int (Unix.getpid ()) in
  Unix.ftruncate fd 0;
  ignore (Unix.write_substring fd pid 0 (String.length pid))

let with_workspace_lock_sync ~workspace_root f =
  let lock_path = Filename.concat (Vault.marker_dir workspace_root) "lock" in
  try
    match ensure_dir (Vault.marker_dir workspace_root) with
    | Error _ as error -> error
    | Ok () ->
    let fd = Unix.openfile lock_path [ Unix.O_RDWR; Unix.O_CREAT ] 0o644 in
    Fun.protect
      ~finally:(fun () ->
        (try Unix.lockf fd Unix.F_ULOCK 0 with _ -> ());
        Unix.close fd)
      (fun () ->
        (match Unix.lockf fd Unix.F_TLOCK 0 with
        | exception Unix.Unix_error (Unix.EACCES, _, _)
        | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
            lock_held_error lock_path
        | exception Unix.Unix_error (_, _, message) -> Error (File_error message)
        | () ->
            write_lock_holder fd;
            f ()))
  with
  | Unix.Unix_error (_, _, message) -> Error (File_error message)
  | Sys_error message -> Error (File_error message)

let acquire_workspace_lock_sync ~workspace_root =
  let lock_path = Filename.concat (Vault.marker_dir workspace_root) "lock" in
  try
    match ensure_dir (Vault.marker_dir workspace_root) with
    | Error _ as error -> error
    | Ok () ->
    let fd = Unix.openfile lock_path [ Unix.O_RDWR; Unix.O_CREAT ] 0o644 in
    (match Unix.lockf fd Unix.F_TLOCK 0 with
    | exception Unix.Unix_error (Unix.EACCES, _, _)
    | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
        Unix.close fd;
        lock_held_error lock_path
    | exception Unix.Unix_error (_, _, message) ->
        Unix.close fd;
        Error (File_error message)
    | () ->
        write_lock_holder fd;
        Ok fd)
  with
  | Unix.Unix_error (_, _, message) -> Error (File_error message)
  | Sys_error message -> Error (File_error message)

let release_vault_lock_sync fd =
  try
    Unix.lockf fd Unix.F_ULOCK 0;
    Unix.close fd;
    Ok ()
  with Unix.Unix_error (_, _, message) -> Error (File_error message)

let freshness_error = function
  | Indexer_freshness.File_error message -> File_error message

type note_metadata = {
  note_id : string;
  kind : string;
  relative_path : string;
  filename : string;
  display_title : string;
  h1_title : string;
  aliases : string list;
  created : string option;
  frontmatter_tags : string list;
}

let first_h1_title blocks =
  List.find_map
    (fun (block : Ast.block) ->
      match block.value with
      | Heading { level = 1; content } -> Some (Indexer_ast_collect.inline_text content)
      | _ -> None)
    blocks

(* Canonical Note.id for a workspace-relative path: the path without `.md`, then
   with any leading Zettelkasten timestamp (`YYYYMMDDHHMM-`, see Slug.clean_stem)
   stripped from the filename stem. Identity is the logical name, not the
   filesystem ordering prefix. *)
let clean_relative_id relative_path =
  let dir = Filename.dirname relative_path in
  let stem =
    Filename.basename relative_path
    |> drop_markdown_extension
    |> Slug.clean_stem
  in
  if String.equal dir "." then stem else Filename.concat dir stem

let extract_note_metadata ~relative_path ~filename (document : Document.t) =
  let note_id =
    match document.frontmatter with
    | Some frontmatter -> (
        match yaml_string "id" frontmatter.fields with
        | Some id -> id
        | None -> clean_relative_id relative_path)
    | None -> clean_relative_id relative_path
  in
  let kind =
    match document.frontmatter with
    | Some frontmatter -> Option.value (yaml_string "kind" frontmatter.fields) ~default:""
    | None -> ""
  in
  let h1_title = Option.value (first_h1_title document.blocks) ~default:"" in
  let display_title =
    match document.frontmatter with
    | Some frontmatter -> (
        match yaml_string "title" frontmatter.fields with
        | Some title -> title
        | None ->
            if String.equal h1_title "" then
              Filename.basename (drop_markdown_extension relative_path)
            else h1_title)
    | None ->
        if String.equal h1_title "" then
          Filename.basename (drop_markdown_extension relative_path)
        else h1_title
  in
  let aliases =
    match document.frontmatter with
    | None -> []
    | Some frontmatter -> yaml_string_list "aliases" frontmatter.fields
  in
  let created =
    match document.frontmatter with
    | None -> None
    | Some frontmatter -> yaml_string "created" frontmatter.fields
  in
  let frontmatter_tags =
    match document.frontmatter with
    | None -> []
    | Some frontmatter -> frontmatter_tags frontmatter.fields
  in
  {
    note_id;
    kind;
    relative_path;
    filename;
    display_title;
    h1_title;
    aliases;
    created;
    frontmatter_tags;
  }

(* Per-run parse cache keyed by file path. A single short-lived index run holds
   the vault lock (inv-iaem) and the file bytes cannot change under it, so a
   file parsed in the candidate pass is reused verbatim by later passes. *)
type parsed_file = { source : string; mtime_ms : int64; document : Document.t }

let read_parse_cached cache path =
  match Hashtbl.find_opt cache path with
  | Some result -> result
  | None ->
      let result =
        match
          Indexer_freshness.read_snapshot path |> Result.map_error freshness_error
        with
        | Error _ as error -> error
        | Ok { source; mtime_ms } -> (
            match Parser.parse source with
            | Error error -> Error (Parse_error error)
            | Ok document -> Ok { source; mtime_ms; document })
      in
      Hashtbl.replace cache path result;
      result

let note_candidate_of_file ~cache ~config ~workspace_root path =
  match read_parse_cached cache path with
  | Error error ->
      Output.Stderr.error
        (Format.asprintf "candidate load failed for %s: %a" path pp_error error);
      None
  | Ok { document; _ } -> (
        let relative = relative_path ~root:workspace_root path in
        match validate_frontmatter ~path ~config document.frontmatter with
        | Error error ->
            Output.Stderr.error
              (Format.asprintf "candidate validation failed for %s: %a" path
                 pp_error error);
            None
        | Ok _ ->
            let metadata =
              extract_note_metadata ~relative_path:relative
                ~filename:(Filename.basename path) document
            in
            Some
              {
                Indexer_link_resolver.id = metadata.note_id;
                relative_path = metadata.relative_path;
                filename = metadata.filename;
                title = metadata.h1_title;
                aliases = metadata.aliases;
              })

let merge_note_candidates existing planned =
  let table = Hashtbl.create (List.length existing + List.length planned) in
  List.iter (fun candidate -> Hashtbl.replace table candidate.Indexer_link_resolver.id candidate) existing;
  List.iter (fun candidate -> Hashtbl.replace table candidate.Indexer_link_resolver.id candidate) planned;
  Hashtbl.fold (fun _ candidate acc -> candidate :: acc) table []

let string_list_value = function
  | Db.Value.List values ->
      values
      |> List.filter_map (function Db.Value.String value -> Some value | _ -> None)
  | _ -> []

let h1_titles conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (n:Note)-[:HasSection]->(s:Section) WHERE s.level = 1 RETURN n.id, s.heading ORDER BY s.byte_start"
      ~decode:Db.Decode.(tuple2 (string "n.id") (string "s.heading"))
      ()
  in
  Db.Connection.query conn query |> db "resolve Note H1 titles"
  |> Result.map (fun rows ->
         let table = Hashtbl.create (List.length rows) in
         List.iter
           (fun (id, heading) ->
             if not (Hashtbl.mem table id) then Hashtbl.add table id heading)
           rows;
         table)

let query_note_candidates conn ~workspace_root =
  let query =
    Db.Query.raw
      ~cypher:"MATCH (n:Note) RETURN n.id, n.path, n.filename, n.title, n.aliases"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple3 (string "n.id") (string "n.path") (string "n.filename"))
            (string "n.title") (value "n.aliases"))
      ()
  in
  match
    ( Db.Connection.query conn query |> db "resolve Note target",
      h1_titles conn )
  with
  | Error _ as error, _ -> error
  | _, (Error _ as error) -> error
  | Ok rows, Ok h1_titles ->
      Ok
        (List.map
           (fun (((id, path, filename), _display_title, aliases)) ->
             let relative_path =
               if path = "" then "" else relative_path ~root:workspace_root path
             in
             {
               Indexer_link_resolver.id;
               relative_path;
               filename;
               title = Option.value (Hashtbl.find_opt h1_titles id) ~default:"";
               aliases = string_list_value aliases;
             })
           rows)

let warn_unsafe_wikilink ~note_id target =
  Output.Stderr.warn
    (Printf.sprintf
       "wikilink target rejected outside vault: note_id=%s target=%s action=fix-or-remove-link"
       note_id target)

let warn_unsafe_markdown_link ~note_id target =
  Output.Stderr.warn
    (Printf.sprintf
       "markdown link target rejected outside vault: note_id=%s target=%s action=fix-or-remove-link"
       note_id target)

let normalize_relative_segments path =
  let rec loop acc = function
    | [] -> Ok (String.concat "/" (List.rev acc))
    | ("" | ".") :: rest -> loop acc rest
    | ".." :: rest -> (
        match acc with
        | [] -> Error path
        | _ :: acc -> loop acc rest)
    | part :: rest -> loop (part :: acc) rest
  in
  path |> String.map (function '\\' -> '/' | char -> char)
  |> String.split_on_char '/' |> loop []

let normalize_markdown_link_target ~source_relative target =
  if target = "" then Ok target
  else if (not (Filename.is_relative target)) || windows_absolute_target target
  then Error target
  else
    let source_dir =
      source_relative |> String.map (function '\\' -> '/' | char -> char)
      |> Filename.dirname
    in
    let path =
      if source_dir = "." || source_dir = "" then target
      else source_dir ^ "/" ^ target
    in
    normalize_relative_segments path

let normalize_markdown_link ~note_id ~source_relative link =
  match normalize_markdown_link_target ~source_relative link.Ast.target with
  | Ok target -> Some { link with Ast.target = target }
  | Error target ->
      warn_unsafe_markdown_link ~note_id target;
      None

let resolve_one_link_target ~note_id ~candidates link =
  let target = drop_markdown_extension link.Ast.target in
  if target = "" then Some note_id
  else if unsafe_wikilink_target target then (
    warn_unsafe_wikilink ~note_id target;
    None)
  else
    match Indexer_link_resolver.resolve candidates target with
    | Some _ as resolved -> resolved
    | None -> Some target

let relation_items field value =
  match value with
  | Ast.Yaml_list values ->
      values
      |> List.mapi (fun index value ->
             (Printf.sprintf "%s[%d]" field index, index, value))
  | value -> [ (field, 0, value) ]

let relation_link_target ~note_id ~candidates path value =
  match frontmatter_scalar_text value with
  | None -> Error (path ^ " must be a wikilink string")
  | Some text -> (
      match exact_wikilink text with
      | Error message -> Error (path ^ " " ^ message)
      | Ok link ->
          if link.Ast.heading <> None || link.block <> None then
            Error (path ^ " must target a note, not a section or block")
          else
            let target = drop_markdown_extension link.target in
            if target = "" then Ok note_id
            else if unsafe_wikilink_target target then
              Error (path ^ " target resolves outside the vault")
            else
              match Indexer_link_resolver.resolve candidates target with
              | Some resolved -> Ok resolved
              | None -> Ok target)

let build_note_relations ~note_id ~kind_config ~candidates fields =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (field, rule) :: rest -> (
        match (rule.Config.field_type, rule.relation, List.assoc_opt field fields) with
        | (Config.Field_link | Config.Field_link_list), Some relation, Some value ->
            let items = relation_items field value in
            let item_result =
              List.fold_left
                (fun result (path, ordinal, value) ->
                  Result.bind result (fun acc ->
                      relation_link_target ~note_id ~candidates path value
                      |> Result.map (fun target ->
                             {
                               Indexer_note_writer.field;
                               path;
                               relation;
                               field_id = note_id ^ "$" ^ path;
                               ordinal = Int64.of_int ordinal;
                               target;
                             }
                             :: acc)))
                (Ok []) items
            in
            (match item_result with
            | Error message -> Error message
            | Ok relations -> loop (List.rev_append relations acc) rest)
        | _ -> loop acc rest)
  in
  loop [] kind_config.Config.fields

let writer_error = function
  | Indexer_note_writer.Db_error { operation; cause } ->
      Db_error { operation; cause }
  | Indexer_note_writer.Duplicate_note_id { id; existing_path; new_path } ->
      Duplicate_note_id { id; existing_path; new_path }
  | Indexer_note_writer.Duplicate_block_id { note_id; block_id } ->
      Duplicate_block_id { note_id; block_id }

let missing_index_error error =
  let text = Format.asprintf "%a" pp_error error |> String.lowercase_ascii in
  List.exists
    (fun needle -> String_util.contains_substring ~needle text)
    [ "does not exist"; "not found"; "no such"; "unknown index"; "connection_query: unknown" ]

let ignore_missing_index_drop index_name = function
  | Ok () -> Ok ()
  | Error error when missing_index_error error ->
      Output.Stderr.warn
        (Format.asprintf
           "drop %s skipped because the index does not exist: %a" index_name
           pp_error error);
      Ok ()
  | Error _ as error -> error

let ladybug_missing_index_error cause =
  let text = Format.asprintf "%a" Eta_ladybug.pp_error cause |> String.lowercase_ascii in
  List.exists
    (fun needle -> String_util.contains_substring ~needle text)
    [ "does not exist"; "not found"; "no such"; "unknown index"; "connection_query: unknown" ]

let rebuild_fts_index conn =
  let drop =
    Db.Connection.exec conn "CALL DROP_FTS_INDEX('Section', 'fts_section_text')"
  in
  (match drop with
  | Error cause when ladybug_missing_index_error cause ->
      Output.Stderr.warn
        (Format.asprintf
           "drop Section FTS index skipped because the index does not exist: %a"
           Eta_ladybug.pp_error cause);
      Db.Connection.exec conn Schema.fts_index.create_call
  | Error _ as error -> error
  | Ok () -> Db.Connection.exec conn Schema.fts_index.create_call)
  |> db "rebuild Section FTS index"

let index_file_sync conn ~candidates ~candidate_index ~(vault : Vault.t)
    ?(workspace_root = vault.root) ?parsed path =
  let loaded =
    match parsed with
    | Some parsed -> Ok parsed
    | None -> (
        match
          Indexer_freshness.read_snapshot path |> Result.map_error freshness_error
        with
        | Error _ as error -> error
        | Ok { source; mtime_ms } -> (
            match Parser.parse source with
            | Error error -> Error (Parse_error error)
            | Ok document -> Ok { source; mtime_ms; document }))
  in
  match loaded with
  | Error _ as error -> error
  | Ok { source; mtime_ms; document } ->
      let relative = relative_path ~root:workspace_root path in
          let metadata =
            extract_note_metadata ~relative_path:relative
              ~filename:(Filename.basename path) document
          in
          let note_id = metadata.note_id in
          let title = metadata.display_title in
          let validation =
            validate_frontmatter ~path ~config:vault.config document.frontmatter
          in
          let frontmatter = frontmatter_fields document.frontmatter in
          let created = metadata.created in
          let aliases = metadata.aliases in
          let frontmatter_tags = metadata.frontmatter_tags in
          let collected = Indexer_ast_collect.blocks document.blocks in
          let inline_fields = inline_field_values collected.inline_fields in
          let sections =
            Indexer_sections.build ~body_start:document.body_start ~note_id ~source
              document.blocks
          in
          let relation_result =
            match (validation, document.frontmatter) with
            | Error _ as error, _ -> error
            | Ok (_kind, kind_config), Some frontmatter ->
                build_note_relations ~note_id ~kind_config
                  ~candidates:candidate_index frontmatter.fields
                |> Result.map_error (fun message ->
                       File_error
                         (Printf.sprintf
                            "frontmatter validation failed for %s: %s" path
                            message))
            | Ok _, None -> Ok []
          in
          let scalar_result =
            match (validation, document.frontmatter) with
            | Error _ as error, _ -> error
            | Ok (_kind, kind_config), Some frontmatter ->
                build_note_scalars ~config:vault.config ~kind_config
                  frontmatter.fields
                |> Result.map_error (fun message ->
                       File_error
                         (Printf.sprintf
                            "frontmatter validation failed for %s: %s" path
                            message))
            | Ok (_kind, kind_config), None ->
                build_note_scalars ~config:vault.config ~kind_config []
                |> Result.map_error (fun message ->
                       File_error
                         (Printf.sprintf
                            "frontmatter validation failed for %s: %s" path
                            message))
          in
          let resolve_pairs xs =
            List.filter_map (fun link ->
                Option.map (fun target -> (link, target))
                  (resolve_one_link_target ~note_id ~candidates:candidate_index link))
              xs
          in
          let markdown_links =
            List.filter_map
              (normalize_markdown_link ~note_id ~source_relative:relative)
              collected.markdown_links
          in
          let links_with_target =
            resolve_pairs (collected.links @ markdown_links)
          in
          let embeds_with_target = resolve_pairs collected.embeds in
          let link_targets = List.map snd links_with_target in
          let embed_targets = List.map snd embeds_with_target in
          match (validation, relation_result, scalar_result) with
          | Error _ as error, _, _
          | _, (Error _ as error), _
          | _, _, (Error _ as error) ->
              error
          | Ok (kind, kind_config), Ok relations, Ok scalars ->
          let relation_targets = List.map (fun r -> r.Indexer_note_writer.target) relations in
          let all_targets = link_targets @ embed_targets @ relation_targets |> uniq in
          let canonical text =
            text |> Unicode_string.normalize |> Unicode_string.lowercase
          in
          let promotion_ghost_ids =
            let ids =
              [
                drop_markdown_extension relative;
                drop_markdown_extension (Filename.basename path);
                title;
                metadata.h1_title;
              ]
              @ aliases
              |> List.filter (fun id -> not (String.equal id ""))
              |> uniq
            in
            ids @ List.map canonical ids |> uniq
          in
          let candidate_table =
            let t = Hashtbl.create (List.length candidates) in
            List.iter (fun (c : Indexer_link_resolver.note_candidate) -> Hashtbl.add t c.Indexer_link_resolver.id ()) candidates;
            t
          in
          let ghost_ids =
            List.filter
              (fun id ->
                (not (String.equal id note_id))
                && not (Hashtbl.mem candidate_table id))
              all_targets
          in
          let write : Indexer_note_writer.t =
            {
              note =
                {
                  id = note_id;
                  kind;
                  title;
                  path;
                  filename = Filename.basename path;
                  content_hash = Digest.string source |> Digest.to_hex;
                  mtime_ms;
                  aliases;
                  created;
                  frontmatter;
                  inline_fields;
                };
              source;
              sections;
              fields =
                (match document.frontmatter with
                | None -> []
                | Some frontmatter ->
                    build_note_fields ~note_id ~kind_config frontmatter.fields);
              scalars;
              relations;
              relation_names = Config.relation_names vault.config;
              block_ids = collected.block_ids;
              inline_tags = collected.tags;
              frontmatter_tags;
              ghost_ids;
              promotion_ghost_ids;
              link_targets;
              embed_targets;
              links_with_target;
              embeds_with_target;
            }
          in
          Indexer_note_writer.persist conn write |> Result.map_error writer_error

let index_file conn ~(vault : Vault.t) ~path =
  Eta.Effect.sync (fun () ->
      with_workspace_lock_sync ~workspace_root:vault.root (fun () ->
      (* Canonicalise at the boundary so '..' segments and symlinks cannot index
         a file outside the vault (inv-f6fx). The canonical path is used
         downstream so the derived relative path is clean. *)
      match Vault.resolve_within vault path with
      | Error message -> Error (File_error message)
      | Ok path -> (
          let workspace_root =
            match Unix.realpath vault.root with
            | resolved -> resolved
            | exception Unix.Unix_error _ -> vault.root
          in
          match query_note_candidates conn ~workspace_root with
          | Error _ as error -> error
          | Ok candidates ->
              let candidate_index = Indexer_link_resolver.build candidates in
              index_file_sync conn ~candidates ~candidate_index ~vault
                ~workspace_root path)))
  |> Eta.Effect.flatten_result

let existing_file_state conn path =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "path" path ]
      ~cypher:"MATCH (n:Note {path: $path}) RETURN n.content_hash, n.mtime_ms"
      ~decode:Db.Decode.(tuple2 (string "n.content_hash") (int "n.mtime_ms"))
      ()
  in
  Db.Connection.query conn query |> db "read Note freshness state"

let fresh conn path =
  match
    ( Indexer_freshness.read_snapshot path |> Result.map_error freshness_error,
      existing_file_state conn path )
  with
  | Ok { source; mtime_ms }, Ok [ (stored_hash, stored_mtime_ms) ] ->
      let hash = Digest.string source |> Digest.to_hex in
      Ok (String.equal hash stored_hash && mtime_ms <= stored_mtime_ms)
  | Ok _, Ok [] -> Ok false
  | Ok _, Ok _ -> Ok false
  | Error _ as error, _ -> error
  | _, (Error _ as error) -> error

let drift_stale summary =
  summary.files_new > 0 || summary.files_changed > 0 || summary.files_deleted > 0
  || summary.files_failed > 0

let indexed_file_paths conn =
  let query =
    Db.Query.raw
      ~cypher:"MATCH (n:Note {state: 'indexed'}) RETURN n.path"
      ~decode:Db.Decode.(string "n.path")
      ()
  in
  Db.Connection.query conn query |> db "read indexed Note paths"

let path_table paths =
  let table = Hashtbl.create (List.length paths) in
  List.iter (fun path -> Hashtbl.replace table path ()) paths;
  table

let check_file_drift conn summary path =
  let summary = { summary with files_scanned = summary.files_scanned + 1 } in
  match
    ( Indexer_freshness.read_snapshot path |> Result.map_error freshness_error,
      existing_file_state conn path )
  with
  | Ok { source; mtime_ms }, Ok [ (stored_hash, stored_mtime_ms) ] ->
      let hash = Digest.string source |> Digest.to_hex in
      if String.equal hash stored_hash && mtime_ms <= stored_mtime_ms then
        Ok { summary with files_current = summary.files_current + 1 }
      else Ok { summary with files_changed = summary.files_changed + 1 }
  | Ok _, Ok [] -> Ok { summary with files_new = summary.files_new + 1 }
  | Ok _, Ok _ -> Ok { summary with files_changed = summary.files_changed + 1 }
  | Error error, _ ->
      Output.Stderr.error
        (Format.asprintf "sync check failed for %s: %a" path pp_error error);
      Ok { summary with files_failed = summary.files_failed + 1 }
  | _, (Error _ as error) -> error

let check_vault_sync conn ~(vault : Vault.t) =
  match (Vault.walk_files vault, indexed_file_paths conn) with
  | Error err, _ -> Error (File_error (Vault.show_error err))
  | _, (Error _ as error) -> error
  | Ok files, Ok indexed_paths ->
      let current = path_table files in
      let files_deleted =
        indexed_paths
        |> List.filter (fun path -> path <> "" && not (Hashtbl.mem current path))
        |> uniq |> List.length
      in
      List.fold_left
        (fun result path ->
          Result.bind result (fun summary -> check_file_drift conn summary path))
        (Ok
           {
             files_scanned = 0;
             files_current = 0;
             files_new = 0;
             files_changed = 0;
             files_deleted;
             files_failed = 0;
           })
        files

let check_vault conn ~vault =
  Eta.Effect.sync (fun () -> check_vault_sync conn ~vault)
  |> Eta.Effect.flatten_result

let index_vault_sync conn ~(vault : Vault.t) ~force =
  match Vault.walk_files vault with
  | Error err -> Error (File_error (Vault.show_error err))
  | Ok files ->
  let workspace_root =
    match Unix.realpath vault.root with
    | resolved -> resolved
    | exception Unix.Unix_error _ -> vault.root
  in
  let relation_names = Config.relation_names vault.config in
  let parse_cache = Hashtbl.create (List.length files) in
  let summary =
    match
      Indexer_note_writer.cleanup_deleted_files conn ~relation_names files
      |> Result.map_error writer_error
    with
    | Error error -> Error error
    | Ok deleted_files ->
        let planned_candidates =
          List.filter_map
            (note_candidate_of_file ~cache:parse_cache ~config:vault.config
               ~workspace_root)
            files
        in
        let existing_result = query_note_candidates conn ~workspace_root in
        let candidates_result =
          existing_result
          |> Result.map (fun existing -> merge_note_candidates existing planned_candidates)
        in
        let candidate_index_result =
          Result.map Indexer_link_resolver.build candidates_result
        in
        let indexed_files = ref [] in
        let initial_summary =
          {
            files_scanned = 0;
            files_indexed = 0;
            files_skipped = 0;
            files_deleted = deleted_files;
            files_failed = 0;
          }
        in
        let index_result =
        List.fold_left
          (fun result path ->
            let summary =
              match result with
              | Ok summary -> summary
              | Error _ -> initial_summary
            in
            let summary = { summary with files_scanned = summary.files_scanned + 1 } in
            let should_index =
              if force then Ok true
              else fresh conn path |> Result.map not
            in
            match should_index with
            | Error error ->
                Output.Stderr.error
                  (Format.asprintf "index failed for %s: %a" path pp_error error);
                Ok { summary with files_failed = summary.files_failed + 1 }
            | Ok false -> Ok { summary with files_skipped = summary.files_skipped + 1 }
            | Ok true -> (
                match (candidates_result, candidate_index_result) with
                | Error error, _ | _, Error error ->
                    Output.Stderr.error
                      (Format.asprintf "index failed for %s: %a" path pp_error error);
                    Ok { summary with files_failed = summary.files_failed + 1 }
                | Ok candidates, Ok candidate_index -> (
                    match
                      index_file_sync conn ~candidates ~candidate_index ~vault
                        ~workspace_root
                        ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                        path
                    with
                    | Ok () ->
                        indexed_files := path :: !indexed_files;
                        Ok { summary with files_indexed = summary.files_indexed + 1 }
                    | Error error ->
                        Output.Stderr.error
                          (Format.asprintf "index failed for %s: %a" path pp_error error);
                        Ok { summary with files_failed = summary.files_failed + 1 })))
          (Ok initial_summary)
          files
        in
        let dependent_result =
          Indexer_note_writer.dependent_source_paths conn
            ~relation_names
            ~target_paths:!indexed_files
          |> Result.map_error writer_error
        in
        let current_paths = Hashtbl.create (List.length files) in
        List.iter (fun path -> Hashtbl.replace current_paths path path) files;
        Result.bind dependent_result (fun dependent_source_paths ->
            let dependent_paths =
              List.filter_map
                (fun path -> Hashtbl.find_opt current_paths path)
                dependent_source_paths
            in
            let reconcile_paths = uniq (!indexed_files @ dependent_paths) in
            Result.bind index_result (fun summary ->
                match query_note_candidates conn ~workspace_root with
                | Error _ as error -> error
                | Ok final_candidates ->
                    let final_candidate_index =
                      Indexer_link_resolver.build final_candidates
                    in
                    List.fold_left
                      (fun result path ->
                        Result.bind result (fun () ->
                            index_file_sync conn ~candidates:final_candidates
                              ~candidate_index:final_candidate_index
                              ~vault
                              ~workspace_root
                              ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                              path))
                      (Ok ()) reconcile_paths
                    |> Result.map (fun () -> summary)))
  in
  match summary with
  | Error _ as error -> error
  | Ok summary when summary.files_indexed = 0 && summary.files_deleted = 0 ->
      Ok summary
  | Ok summary -> (
      match rebuild_fts_index conn with
      | Ok () -> Ok summary
      | Error _ as error -> error)

let index_vault conn ~vault ~force =
  Eta.Effect.sync (fun () ->
      with_workspace_lock_sync ~workspace_root:vault.Vault.root (fun () ->
          index_vault_sync conn ~vault ~force))
  |> Eta.Effect.flatten_result

type section_meta = {
  meta_section_id : string;
  meta_note_id : string;
  meta_note_title : string;
  meta_content_hash : string;
  meta_level : int;
  meta_heading : string;
  meta_byte_start : int;
  meta_embedding_content_hash : Db.Value.t;
  meta_embedding_model_id : Db.Value.t;
  meta_embedding_config_hash : Db.Value.t;
}

let section_embedding_metadata conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (e:SectionEmbedding) RETURN e.id, e.content_hash, e.embedding_model_id, e.embedding_config_hash"
      ~decode:
        Db.Decode.(
          tuple2 (string "e.id")
            (tuple3 (value "e.content_hash") (value "e.embedding_model_id")
               (value "e.embedding_config_hash")))
      ()
  in
  Db.Connection.query conn query |> db "read SectionEmbedding metadata"

let section_embedding_map rows =
  let table = Hashtbl.create (List.length rows) in
  List.iter
    (fun (id, (content_hash, model_id, config_hash)) ->
      Hashtbl.replace table id (content_hash, model_id, config_hash))
    rows;
  table

let section_embedding_values embeddings id =
  Hashtbl.find_opt embeddings id
  |> Option.value ~default:(Db.Value.Null, Db.Value.Null, Db.Value.Null)

let section_meta_needs_embedding provider meta =
  match
    ( meta.meta_embedding_content_hash,
      meta.meta_embedding_model_id,
      meta.meta_embedding_config_hash )
  with
  | Db.Value.String content_hash, Db.Value.String model_id, Db.Value.String config_hash ->
      (not (String.equal content_hash meta.meta_content_hash))
      || (not (String.equal model_id provider.Indexer_embedding_queue.model_id))
      || not (String.equal config_hash provider.config_hash)
  | _ -> true

let section_metadata conn : (section_meta list, error) result =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (s:Section)<-[:HasSection]-(n:Note) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id, s.note_id, s.content_hash, s.level + 0 AS level, s.heading, s.byte_start, n.title"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple2 (string "s.id") (string "s.note_id"))
            (tuple2
               (tuple2 (string "s.content_hash") (int "level"))
               (string "s.heading"))
            (tuple2 (int "s.byte_start") (string "n.title")))
      ()
  in
  let ( let* ) = Result.bind in
  let* rows = Db.Connection.query conn query |> db "read Sections for embedding" in
  let* embeddings = section_embedding_metadata conn in
  let embeddings = section_embedding_map embeddings in
  Ok
    (rows
     |> List.map
          (fun ((section_id, note_id), ((content_hash, level), heading), (byte_start, note_title)) ->
            let ( embedding_content_hash,
                  embedding_model_id,
                  embedding_config_hash ) =
              section_embedding_values embeddings section_id
            in
            {
              meta_section_id = section_id;
              meta_note_id = note_id;
              meta_note_title = note_title;
              meta_content_hash = content_hash;
              meta_level = Int64.to_int level;
              meta_heading = heading;
              meta_byte_start = Int64.to_int byte_start;
              meta_embedding_content_hash = embedding_content_hash;
              meta_embedding_model_id = embedding_model_id;
              meta_embedding_config_hash = embedding_config_hash;
            }))

let sections_for_notes conn note_ids :
    (Indexer_embedding_queue.section list, error) result =
  match note_ids with
  | [] -> Ok []
  | _ ->
      let query =
        Db.Query.raw
          ~params:
            [
              Db.Param.list "note_ids"
                (List.map (fun id -> Db.Value.String id) note_ids);
            ]
          ~cypher:
            "MATCH (s:Section)<-[:HasSection]-(n:Note) WHERE n.id IN $note_ids AND NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id, s.note_id, s.text, s.content_hash, s.level + 0 AS level, s.heading, s.byte_start, n.title"
          ~decode:
            Db.Decode.(
              tuple3
                (tuple3 (string "s.id") (string "s.note_id") (string "s.text"))
                (tuple2
                   (tuple2 (string "s.content_hash") (int "level"))
                   (string "s.heading"))
                (tuple2 (int "s.byte_start") (string "n.title")))
          ()
      in
      let ( let* ) = Result.bind in
      let* rows =
        Db.Connection.query conn query |> db "read pending Sections for embedding"
      in
      let* embeddings = section_embedding_metadata conn in
      let embeddings = section_embedding_map embeddings in
      Ok
        (rows
         |> List.map
              (fun ((section_id, note_id, section_text), ((content_hash, level), heading), (byte_start, note_title)) ->
                let ( embedding_content_hash,
                      embedding_model_id,
                      embedding_config_hash ) =
                  section_embedding_values embeddings section_id
                in
                {
                  Indexer_embedding_queue.section_id;
                  note_id;
                  note_title;
                  section_text;
                  section_payload = section_text;
                  content_hash;
                  level = Int64.to_int level;
                  heading;
                  byte_start = Int64.to_int byte_start;
                  embedding_content_hash;
                  embedding_model_id;
                  embedding_config_hash;
                })
         |> Indexer_embedding_queue.attach_payloads)

let embedding_queue conn provider :
    (int * int * Indexer_embedding_queue.section list, error) result =
  let ( let* ) = Result.bind in
  let* metas = section_metadata conn in
  let pending_meta, skipped_meta =
    List.partition (section_meta_needs_embedding provider) metas
  in
  let note_ids =
    pending_meta
    |> List.map (fun meta -> meta.meta_note_id)
    |> List.sort_uniq String.compare
  in
  let* note_sections = sections_for_notes conn note_ids in
  let pending_sections =
    List.filter (Indexer_embedding_queue.needs_embedding provider) note_sections
  in
  if List.length pending_sections = List.length pending_meta then
    Ok (List.length metas, List.length skipped_meta, pending_sections)
  else
      Error
        (Embedding_error
         (Printf.sprintf
            "embedding queue metadata/payload mismatch: %d stale metadata row(s), %d payload row(s)"
            (List.length pending_meta) (List.length pending_sections)))

let query_string_list conn ~operation ~cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(string "id") ())
  |> db operation

let delete_section_embedding conn section_id =
  exec "delete SectionEmbedding"
    ~params:[ Db.Param.string "id" section_id ]
    conn "MATCH (e:SectionEmbedding {id: $id}) DELETE e"

let cleanup_orphan_section_embeddings conn =
  let ( let* ) = Result.bind in
  let* section_ids =
    query_string_list conn ~operation:"read Section ids"
      ~cypher:"MATCH (s:Section) RETURN s.id AS id"
  in
  let* embedding_ids =
    query_string_list conn ~operation:"read SectionEmbedding ids"
      ~cypher:"MATCH (e:SectionEmbedding) RETURN e.id AS id"
  in
  let sections = Hashtbl.create (List.length section_ids) in
  List.iter (fun id -> Hashtbl.replace sections id ()) section_ids;
  embedding_ids
  |> List.filter (fun id -> not (Hashtbl.mem sections id))
  |> List.fold_left
       (fun result id ->
         Result.bind result (fun () -> delete_section_embedding conn id))
       (Ok ())

let update_embedding conn provider (section : Indexer_embedding_queue.section) vector =
  if List.length vector <> provider.dimensions then
    Error
      (Embedding_error
         (Printf.sprintf
            "embedding dimension mismatch for %s: got %d, expected %d"
            section.section_id (List.length vector) provider.dimensions))
  else
    match Db.vector_literal vector with
    | Error message -> Error (Embedding_error message)
    | Ok embedding ->
        let ( let* ) = Result.bind in
        let* () = delete_section_embedding conn section.section_id in
        exec "create SectionEmbedding"
          ~params:
            [
              Db.Param.string "id" section.section_id;
              Db.Param.string "note_id" section.note_id;
              Db.Param.string "content_hash" section.content_hash;
              Db.Param.string "model_id" provider.model_id;
              Db.Param.string "config_hash" provider.config_hash;
            ]
          conn
          ("CREATE (:SectionEmbedding {id: $id, note_id: $note_id, content_hash: $content_hash, embedding: "
          ^ embedding
          ^ ", embedding_model_id: $model_id, embedding_config_hash: $config_hash})")

let apply_batch conn provider sections vectors =
  if List.length sections <> List.length vectors then
    Error (Embedding_error "embedding provider returned wrong vector count")
  else
  let rec loop summary sections vectors =
    match (sections, vectors) with
    | [], [] -> Ok summary
    | section :: sections, vector :: vectors -> (
        match
          update_embedding conn provider section vector
        with
        | Ok () ->
            loop
              { summary with sections_embedded = summary.sections_embedded + 1 }
              sections vectors
        | Error error ->
            Output.Stderr.error
              (Format.asprintf "embedding failed for %s: %a" section.section_id
                 pp_error error);
            loop { summary with sections_failed = summary.sections_failed + 1 }
              sections vectors)
    | _ -> Error (Embedding_error "embedding provider returned wrong vector count")
  in
  loop
    { sections_scanned = 0; sections_embedded = 0; sections_skipped = 0; sections_failed = 0 }
    sections vectors

let drop_vector_index conn =
  exec "drop SectionEmbedding vector index" conn
    "CALL DROP_VECTOR_INDEX('SectionEmbedding', 'hnsw_section_embedding')"
  |> ignore_missing_index_drop "SectionEmbedding vector index"

let create_vector_index conn =
  exec "create SectionEmbedding vector index" conn Schema.vector_index.create_call

let merge_embedding_summary left right =
  {
    sections_scanned = left.sections_scanned + right.sections_scanned;
    sections_embedded = left.sections_embedded + right.sections_embedded;
    sections_skipped = left.sections_skipped + right.sections_skipped;
    sections_failed = left.sections_failed + right.sections_failed;
  }

let default_embedding_concurrency = 4

let rec par_map f = function
  | [] -> Eta.Effect.pure []
  | x :: rest ->
      Eta.Effect.par (f x) (par_map f rest)
      |> Eta.Effect.map (fun (value, values) -> value :: values)

let result_sync f =
  Eta.Effect.sync f |> Eta.Effect.flatten_result

let require_embedding_success summary =
  if summary.sections_failed = 0 then Eta.Effect.pure summary
  else
    Eta.Effect.from_result
      (Error
         (Embedding_error
            (Printf.sprintf "embedding failed for %d section(s)"
               summary.sections_failed)))

let embedding_summary_attrs summary =
  [
    ("nema.embedding.sections.scanned", string_of_int summary.sections_scanned);
    ("nema.embedding.sections.embedded", string_of_int summary.sections_embedded);
    ("nema.embedding.sections.skipped", string_of_int summary.sections_skipped);
    ("nema.embedding.sections.failed", string_of_int summary.sections_failed);
  ]

let embedding_error_attrs error =
  [ ("nema.error", Format.asprintf "%a" pp_error error) ]

let embedding_batch_attrs sections =
  let first_section_id =
    match sections with
    | [] -> ""
    | section :: _ -> section.Indexer_embedding_queue.section_id
  in
  [
    ("nema.embedding.batch.sections", string_of_int (List.length sections));
    ("nema.embedding.batch.first_section_id", first_section_id);
  ]

let log_embedding_checkpoint message attrs =
  Eta.Effect.log ~level:Eta.Capabilities.Info ~attrs message

let embed_pending conn ~workspace_root provider ?(batch_size = 16)
    ?(concurrency = default_embedding_concurrency) () =
  let open Eta.Effect in
  let body =
    if batch_size <= 0 then
      from_result (Error (Embedding_error "batch_size must be positive"))
    else if concurrency <= 0 then
      from_result (Error (Embedding_error "concurrency must be positive"))
    else
      result_sync (fun () ->
          acquire_workspace_lock_sync ~workspace_root:workspace_root)
      |> bind (fun lock_fd ->
             let queue_provider =
               {
                 Indexer_embedding_queue.model_id = provider.model_id;
                 config_hash = provider.config_hash;
               }
             in
             let work =
               from_result (embedding_queue conn queue_provider)
               |> bind (fun (sections_total, sections_skipped, pending) ->
                      let initial =
                        {
                          sections_scanned = sections_total;
                          sections_embedded = 0;
                          sections_skipped;
                          sections_failed = 0;
                        }
                      in
                      let fetch (batch : Indexer_embedding_queue.section list) =
                        let attrs = embedding_batch_attrs batch in
                        let payloads =
                          List.map
                            (fun (section : Indexer_embedding_queue.section) ->
                              Indexer_embedding_queue.truncate_payload
                                ~section_id:section.section_id
                                section.section_payload)
                            batch
                        in
                        log_embedding_checkpoint
                          "nema.embedding.fetch_batch.start" attrs
                        |> bind (fun () ->
                               provider.embed payloads
                               |> bind (fun vectors ->
                                      log_embedding_checkpoint
                                        "nema.embedding.fetch_batch.done"
                                        (attrs
                                        @ [
                                            ( "nema.embedding.batch.vectors",
                                              string_of_int
                                                (List.length vectors) );
                                          ])
                                      |> map (fun () -> (batch, vectors))))
                        |> annotate_all attrs
                        |> named_kind ~kind:Eta.Capabilities.Client
                             "nema.embedding.fetch_batch"
                      in
                      let apply_window fetched =
                        let rec loop summary = function
                          | [] -> pure summary
                          | (batch, vectors) :: rest ->
                              let attrs =
                                embedding_batch_attrs batch
                                @ [
                                    ( "nema.embedding.batch.vectors",
                                      string_of_int (List.length vectors) );
                                  ]
                              in
                              log_embedding_checkpoint
                                "nema.embedding.apply_batch.start" attrs
                              |> bind (fun () ->
                                     result_sync (fun () ->
                                         apply_batch conn provider batch vectors)
                                     |> with_result_attrs
                                          ~ok_attrs:embedding_summary_attrs
                                          ~err_attrs:embedding_error_attrs
                                     |> named "nema.embedding.apply_batch")
                              |> bind (fun batch_summary ->
                                     log_embedding_checkpoint
                                       "nema.embedding.apply_batch.done"
                                       (attrs
                                       @ embedding_summary_attrs batch_summary)
                                     |> bind (fun () ->
                                            loop
                                              (merge_embedding_summary summary
                                                 batch_summary)
                                              rest))
                        in
                        loop
                          {
                            sections_scanned = 0;
                            sections_embedded = 0;
                            sections_skipped = 0;
                            sections_failed = 0;
                          }
                          fetched
                      in
                      let rec run summary batches =
                        match Indexer_embedding_queue.take concurrency batches with
                        | [], [] -> pure summary
                        | window, rest ->
                            par_map fetch window
                            |> bind apply_window
                            |> bind (fun window_summary ->
                                   run
                                     (merge_embedding_summary summary
                                        window_summary)
                                     rest)
                      in
                      let batches =
                        Indexer_embedding_queue.batches batch_size pending
                      in
                      log_embedding_checkpoint "nema.embedding.queue.ready"
                        [
                          ( "nema.embedding.sections.total",
                            string_of_int sections_total );
                          ( "nema.embedding.sections.pending",
                            string_of_int (List.length pending) );
                          ( "nema.embedding.sections.skipped",
                            string_of_int sections_skipped );
                          ( "nema.embedding.batches",
                            string_of_int (List.length batches) );
                        ]
                      |> bind (fun () ->
                             log_embedding_checkpoint
                               "nema.embedding.vector_index.drop.start" []
                             |> bind (fun () ->
                                    result_sync (fun () ->
                                        drop_vector_index conn)
                                    |> named
                                         "nema.embedding.drop_vector_index")
                             |> bind (fun () ->
                                    log_embedding_checkpoint
                                      "nema.embedding.cleanup_orphans.start" []
                                    |> bind (fun () ->
                                           result_sync (fun () ->
                                               cleanup_orphan_section_embeddings
                                                 conn)
                                           |> named
                                                "nema.embedding.cleanup_orphans"))
                             |> bind (fun () -> run initial batches)
                             |> finally
                                  (log_embedding_checkpoint
                                     "nema.embedding.vector_index.create.start"
                                     []
                                  |> bind (fun () ->
                                         result_sync (fun () ->
                                             create_vector_index conn)
                                         |> named
                                              "nema.embedding.create_vector_index"))
                             |> bind require_embedding_success))
             in
             work
             |> finally
                  (result_sync (fun () -> release_vault_lock_sync lock_fd)))
  in
  body
  |> annotate_all
       [
         ("nema.embedding.model_id", provider.model_id);
         ("nema.embedding.dimensions", string_of_int provider.dimensions);
         ("nema.embedding.batch_size", string_of_int batch_size);
         ("nema.embedding.concurrency", string_of_int concurrency);
       ]
  |> with_result_attrs ~ok_attrs:embedding_summary_attrs
       ~err_attrs:embedding_error_attrs
  |> named "nema.embedding.embed_pending"

let vectors_of_response (response : Eta_ai.Embedding.response) =
  let vectors =
    response.embeddings
    |> List.map (fun embedding ->
           match (embedding : Eta_ai.Embedding.item).embedding with
           | Eta_ai.Embedding.Float vector -> Ok vector
           | Eta_ai.Embedding.Base64 _ ->
               Error (Embedding_error "embedding provider returned base64 vectors"))
  in
  List.fold_right
    (fun result acc ->
      match (result, acc) with
      | Ok value, Ok values -> Ok (value :: values)
      | Error _ as error, _ -> error
      | _, (Error _ as error) -> error)
    vectors (Ok [])

let openrouter_embedding_provider client ~api_key ~model_id ~dimensions =
  let embedding_config = Embedding_config.openrouter ~model:model_id ~dimensions in
  {
    model_id;
    dimensions;
    config_hash = embedding_config.hash;
    embed =
      (fun payloads ->
        let attrs =
          [
            ("nema.embedding.provider", "openrouter");
            ("nema.embedding.model_id", model_id);
            ("nema.embedding.dimensions", string_of_int dimensions);
            ("nema.embedding.input.count", string_of_int (List.length payloads));
          ]
        in
        let request =
          Embedding.request ~model:model_id ~dimensions
            ~input:(Eta_ai.Embedding.Texts payloads)
        in
        Eta.Effect.log ~level:Eta.Capabilities.Info ~attrs
          "nema.embedding.provider.request.start"
        |> Eta.Effect.bind (fun () ->
               Eta_ai_openrouter.Embeddings.run_with_routing client ~api_key
                 ~input_type:embedding_config.document_input_type request
               |> Eta.Effect.map_error (fun error ->
                      Embedding_error (Embedding.error_to_string error))
               |> Eta.Effect.timeout_as (Eta.Duration.seconds 120)
                    ~on_timeout:
                      (Embedding_error
                         "embedding provider timed out after 120 seconds")
               |> Eta.Effect.bind (fun response ->
                      let response_attrs =
                        ( "nema.embedding.response.count",
                          string_of_int
                            (List.length response.Eta_ai.Embedding.embeddings)
                        )
                        :: attrs
                      in
                      Eta.Effect.log ~level:Eta.Capabilities.Info
                        ~attrs:response_attrs
                        "nema.embedding.provider.response.received"
                      |> Eta.Effect.bind (fun () ->
                             Eta.Effect.from_result
                               (vectors_of_response response)
                             |> Eta.Effect.bind (fun vectors ->
                                    let vector_attrs =
                                      ( "nema.embedding.vector.count",
                                        string_of_int (List.length vectors) )
                                      :: response_attrs
                                    in
                                    Eta.Effect.log
                                      ~level:Eta.Capabilities.Info
                                      ~attrs:vector_attrs
                                      "nema.embedding.provider.vectors.decoded"
                                    |> Eta.Effect.map (fun () -> vectors))))));
  }
