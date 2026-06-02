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
      existing_relative : string;
      new_relative : string;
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
  | Duplicate_note_id { id; existing_relative; new_relative } ->
      Format.fprintf ppf
        "duplicate note id %S: already used by %S, cannot index %S; fix frontmatter id or delete/recreate the vault"
        id existing_relative new_relative
  | Duplicate_block_id { note_id; block_id } ->
      Format.fprintf ppf
        "duplicate block id %S in note %S; make block ids unique before indexing"
        block_id note_id

type summary = {
  files_scanned : int;
  files_indexed : int;
  files_skipped : int;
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

let unsafe_wikilink_target target =
  (not (Filename.is_relative target)) || contains_parent_segment target

let yaml_string key fields =
  List.find_map
    (fun (name, value) ->
      if String.equal name key then
        match value with Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some value | _ -> None
      else None)
    fields

let inline_text = Indexer_ast_collect.inline_text

let substring source start stop = String.sub source start (max 0 (stop - start))

let uniq strings =
  List.fold_left
    (fun acc value -> if List.exists (String.equal value) acc then acc else value :: acc)
    [] strings
  |> List.rev

let json_for_db value = Output.Json.to_string value

let frontmatter_fields = function
  | None -> "{}"
  | Some _ as frontmatter -> Indexer_frontmatter.json frontmatter |> json_for_db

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

let inline_field_values fields =
  fields
  |> List.rev
  |> List.map (fun (key, value) ->
         Output.Json.Object
           [ ("key", Output.Json.String key); ("value", Output.Json.String value) ])
  |> fun fields -> json_for_db (List fields)

type indexed_section = Indexer_sections.indexed_section = {
  section_id : string;
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  parent_id : string option;
}

let build_sections = Indexer_sections.build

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
       (Printf.sprintf "vault is locked by another indago process: %s (pid %s)"
          path (read_lock_holder path)))

let write_lock_holder fd =
  let pid = string_of_int (Unix.getpid ()) in
  Unix.ftruncate fd 0;
  ignore (Unix.write_substring fd pid 0 (String.length pid))

let with_vault_lock_sync ~vault_root f =
  let lock_path = Filename.concat (Vault.marker_dir vault_root) "lock" in
  try
    match ensure_dir (Vault.marker_dir vault_root) with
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

let acquire_vault_lock_sync ~vault_root =
  let lock_path = Filename.concat (Vault.marker_dir vault_root) "lock" in
  try
    match ensure_dir (Vault.marker_dir vault_root) with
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

let timestamp_of_mtime_ms = Indexer_freshness.timestamp_of_mtime_ms

let existing_note_relative conn id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "id" id ]
      ~cypher:"MATCH (n:Note {id: $id}) RETURN n.relative_path"
      ~decode:Db.Decode.(string "n.relative_path")
      ()
  in
  Db.Connection.query conn query |> db "check duplicate Note id"

let create_note conn ~id ~title ~relative ~filename ~hash ~mtime_ms ~aliases ~state =
  match existing_note_relative conn id with
  | Error _ as error -> error
  | Ok (existing :: _) when existing <> "" && not (String.equal existing relative) ->
      Error
        (Duplicate_note_id
           { id; existing_relative = existing; new_relative = relative })
  | Ok _ ->
      let alias_params, alias_set =
        match aliases with
        | [] -> ([], "n.aliases = NULL")
        | aliases ->
            ( [ Db.Param.list "aliases" (List.map (fun a -> Db.Value.String a) aliases) ],
              "n.aliases = $aliases" )
      in
      exec "create Note"
        ~params:
          ([
            Db.Param.string "id" id;
            Db.Param.string "title" title;
            Db.Param.string "relative_path" relative;
            Db.Param.string "filename" filename;
            Db.Param.string "zk_id" id;
            Db.Param.string "content_hash" hash;
            Db.Param.int "mtime_ms" mtime_ms;
            Db.Param.string "modified" (timestamp_of_mtime_ms mtime_ms);
            Db.Param.string "state" state;
          ]
          @ alias_params)
        conn
        ("MERGE (n:Note {id: $id}) SET n.title = $title, n.relative_path = $relative_path, n.filename = $filename, n.zk_id = $zk_id, n.content_hash = $content_hash, n.mtime_ms = $mtime_ms, n.modified = CAST($modified, \"TIMESTAMP\"), "
        ^ alias_set ^ ", n.state = $state")

let update_note_created conn ~id ~created =
  match created with
  | None ->
      exec "clear Note created"
        ~params:[ Db.Param.string "id" id ]
        conn "MATCH (n:Note {id: $id}) SET n.created = NULL"
  | Some created ->
      exec "set Note created"
        ~params:[ Db.Param.string "id" id; Db.Param.string "created" created ]
        conn
        "MATCH (n:Note {id: $id}) SET n.created = CAST($created, \"TIMESTAMP\")"

let update_note_json conn ~id ~frontmatter ~inline_fields =
  (* LadybugDB has no JSON Param variant, so frontmatter and inline_fields are
     serialised once with Output.Json and CAST at the Cypher boundary.  Keep
     JSON escaping centralized before this point. *)
  exec "set Note JSON"
    ~params:
      [
        Db.Param.string "id" id;
        Db.Param.string "frontmatter" frontmatter;
        Db.Param.string "inline_fields" inline_fields;
      ]
    conn
    "MATCH (n:Note {id: $id}) SET n.frontmatter = CAST($frontmatter, \"JSON\"), n.inline_fields = CAST($inline_fields, \"JSON\")"

let create_sections_bulk conn ~note_id sections =
  let rows =
    List.map (fun s ->
      [
        ("id", Db.Value.String s.section_id);
        ("note_id", Db.Value.String note_id);
        ("level", Db.Value.Int (Int64.of_int s.level));
        ("heading", Db.Value.String s.heading);
        ("heading_id", Db.Value.String s.heading_id);
        ("byte_start", Db.Value.Int (Int64.of_int s.byte_start));
        ("byte_end", Db.Value.Int (Int64.of_int s.byte_end));
        ("content_hash", Db.Value.String (Digest.string s.text |> Digest.to_hex));
        ("text", Db.Value.String s.text);
      ])
      sections
  in
  exec "bulk create Section"
    ~params:[ Db.Param.rows "rows" rows ]
    conn
    "UNWIND $rows AS r MERGE (s:Section {id: r.id}) SET s.note_id = r.note_id, s.level = r.level, s.heading = r.heading, s.heading_id = r.heading_id, s.byte_start = r.byte_start, s.byte_end = r.byte_end, s.content_hash = r.content_hash, s.text = r.text"

let create_has_sections_bulk conn ~note_id sections =
  List.fold_left
    (fun result s ->
      Result.bind result (fun () ->
          exec "create HasSection"
            ~params:
              [
                Db.Param.string "note_id" note_id;
                Db.Param.string "section_id" s.section_id;
              ]
            conn
            "MATCH (n:Note {id: $note_id}), (s:Section {id: $section_id}) MERGE (n)-[:HasSection]->(s)"))
    (Ok ()) sections

let create_parent_sections_bulk conn sections =
  List.fold_left
    (fun result s ->
      Result.bind result (fun () ->
          match s.parent_id with
          | None -> Ok ()
          | Some parent_id ->
              exec "create ParentSection"
                ~params:
                  [
                    Db.Param.string "child_id" s.section_id;
                    Db.Param.string "parent_id" parent_id;
                  ]
                conn
                "MATCH (child:Section {id: $child_id}), (parent:Section {id: $parent_id}) MERGE (child)-[:ParentSection]->(parent)"))
    (Ok ()) sections

let create_blocks_bulk conn ~note_id ~source block_ids =
  let seen = Hashtbl.create (List.length block_ids) in
  match
    List.find_opt
      (fun (block_id, _) ->
        if Hashtbl.mem seen block_id then true
        else (
          Hashtbl.add seen block_id ();
          false))
      block_ids
  with
  | Some (block_id, _) -> Error (Duplicate_block_id { note_id; block_id })
  | None ->
  let rows =
    List.map (fun (block_id, position) ->
      let id = note_id ^ "^" ^ block_id in
      let byte_start = Position.start_offset position in
      let byte_end = Position.end_offset position in
      [
        ("id", Db.Value.String id);
        ("note_id", Db.Value.String note_id);
        ("block_id", Db.Value.String block_id);
        ("byte_start", Db.Value.Int (Int64.of_int byte_start));
        ("byte_end", Db.Value.Int (Int64.of_int byte_end));
        ("text", Db.Value.String (substring source byte_start byte_end));
      ])
      block_ids
  in
    if rows = [] then Ok ()
    else
      exec "bulk create Block"
        ~params:[ Db.Param.rows "rows" rows ]
        conn
        "UNWIND $rows AS r MERGE (b:Block {id: r.id}) SET b.note_id = r.note_id, b.block_id = r.block_id, b.byte_start = r.byte_start, b.byte_end = r.byte_end, b.text = r.text"

let create_has_blocks_bulk conn ~note_id block_ids =
  List.fold_left
    (fun result (block_id, _) ->
      Result.bind result (fun () ->
          exec "create HasBlock"
            ~params:
              [
                Db.Param.string "note_id" note_id;
                Db.Param.string "block_id" (note_id ^ "^" ^ block_id);
              ]
            conn
            "MATCH (n:Note {id: $note_id}), (b:Block {id: $block_id}) MERGE (n)-[:HasBlock]->(b)"))
    (Ok ()) block_ids

let tag_parent tag =
  match List.rev (String.split_on_char '/' tag) with
  | [] | [ _ ] -> None
  | _ :: parent_parts -> Some (String.concat "/" (List.rev parent_parts))

let tag_ancestors tag =
  let parts = String.split_on_char '/' tag in
  let rec loop prefix acc = function
    | [] | [ _ ] -> List.rev acc
    | part :: rest ->
        let name =
          match prefix with
          | "" -> part
          | prefix -> prefix ^ "/" ^ part
        in
        loop name (name :: acc) rest
  in
  loop "" [] parts

let create_tags_bulk conn ~note_id ~source tags =
  List.fold_left
    (fun result tag ->
      Result.bind result (fun () ->
          let ancestors = tag_ancestors tag in
          let merge_ancestors =
            List.fold_left
              (fun result ancestor ->
                Result.bind result (fun () ->
                    let parent = tag_parent ancestor in
                    let parent_params, parent_cypher =
                      match parent with
                      | None -> ([], "SET t.parent = NULL")
                      | Some parent ->
                          ( [ Db.Param.string "parent" parent ],
                            "MERGE (:Tag {name: $parent}) SET t.parent = $parent" )
                    in
                    exec "merge parent Tag"
                      ~params:(Db.Param.string "name" ancestor :: parent_params)
                      conn ("MERGE (t:Tag {name: $name}) " ^ parent_cypher)))
              (Ok ()) ancestors
          in
          Result.bind merge_ancestors (fun () ->
          let parent = tag_parent tag in
          let parent_params, parent_cypher =
            match parent with
            | None -> ([], "SET t.parent = NULL")
            | Some parent ->
                ( [ Db.Param.string "parent" parent ],
                  "MERGE (:Tag {name: $parent}) SET t.parent = $parent" )
          in
          exec "merge Tag"
            ~params:
              ([
                 Db.Param.string "name" tag;
                 Db.Param.string "note_id" note_id;
                 Db.Param.string "source" source;
               ]
              @ parent_params)
            conn
            ("MERGE (t:Tag {name: $name}) "
            ^ parent_cypher
            ^ " WITH t MATCH (n:Note {id: $note_id}) MERGE (n)-[:Tagged {source: $source}]->(t)"))))
    (Ok ()) tags

type note_candidate = Indexer_link_resolver.note_candidate = {
  id : string;
  relative_path : string;
  filename : string;
  title : string;
  aliases : string list;
}

type note_metadata = {
  note_id : string;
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
      | Heading { level = 1; content } -> Some (inline_text content)
      | _ -> None)
    blocks

let extract_note_metadata ~relative_path ~filename (document : Document.t) =
  let note_id =
    match document.frontmatter with
    | Some frontmatter -> (
        match yaml_string "id" frontmatter.fields with
        | Some id -> id
        | None -> drop_markdown_extension relative_path)
    | None -> drop_markdown_extension relative_path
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
    relative_path;
    filename;
    display_title;
    h1_title;
    aliases;
    created;
    frontmatter_tags;
  }

let note_candidate_of_file ~vault_root path =
  try
    let source = In_channel.with_open_bin path In_channel.input_all in
    match Parser.parse source with
    | Error error ->
        Output.Stderr.error
          (Format.asprintf "candidate parse failed for %s: %a" path
             Parse_error.pp error);
        None
    | Ok document ->
        let relative = relative_path ~root:vault_root path in
        let metadata =
          extract_note_metadata ~relative_path:relative
            ~filename:(Filename.basename path) document
        in
        Some
          {
            id = metadata.note_id;
            relative_path = metadata.relative_path;
            filename = metadata.filename;
            title = metadata.h1_title;
            aliases = metadata.aliases;
          }
  with Sys_error message ->
    Output.Stderr.error
      (Printf.sprintf "candidate read failed for %s: %s" path message);
    None

let merge_note_candidates existing planned =
  let table = Hashtbl.create (List.length existing + List.length planned) in
  List.iter (fun candidate -> Hashtbl.replace table candidate.id candidate) existing;
  List.iter (fun candidate -> Hashtbl.replace table candidate.id candidate) planned;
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

let query_note_candidates conn =
  let query =
    Db.Query.raw
      ~cypher:"MATCH (n:Note) RETURN n.id, n.relative_path, n.filename, n.title, n.aliases"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple3 (string "n.id") (string "n.relative_path") (string "n.filename"))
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
           (fun (((id, relative_path, filename), _display_title, aliases)) ->
             {
               id;
               relative_path;
               filename;
               title = Option.value (Hashtbl.find_opt h1_titles id) ~default:"";
               aliases = string_list_value aliases;
             })
           rows)

let resolve_note_candidate candidates target =
  Indexer_link_resolver.resolve_candidate candidates target

let first_section_id conn ~target_note ~heading =
  let query =
    Db.Query.raw
      ~params:
        [
          Db.Param.string "target_note" target_note;
          Db.Param.string "heading" heading;
        ]
      ~cypher:
        "MATCH (s:Section {note_id: $target_note}) WHERE lower(s.heading) = lower($heading) RETURN s.id ORDER BY s.byte_start LIMIT 1"
      ~decode:Db.Decode.(string "s.id")
      ()
  in
  Db.Connection.query conn query |> db "resolve Section target"
  |> Result.map (function [ id ] -> Some id | [] -> None | _ -> None)

let create_section_link conn ~note_id ~target_note link =
  match link.Ast.heading with
  | None -> Ok ()
  | Some heading -> (
      match first_section_id conn ~target_note ~heading with
      | Error _ as error -> error
      | Ok None -> Ok ()
      | Ok (Some section_id) ->
          exec "create LinksToSection"
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "section_id" section_id;
              ]
            conn
            "MATCH (n:Note {id: $source}), (s:Section {id: $section_id}) MERGE (n)-[:LinksToSection]->(s)")

let create_section_and_block_links conn ~note_id pairs =
  List.fold_left
    (fun result (link, target_note) ->
      Result.bind result (fun () ->
          let block_result =
            match link.Ast.block with
            | None -> Ok ()
            | Some block_id ->
                exec "create LinksToBlock"
                  ~params:
                    [
                      Db.Param.string "source" note_id;
                      Db.Param.string "target_note" target_note;
                      Db.Param.string "block_id" block_id;
                    ]
                  conn
                  "MATCH (n:Note {id: $source}), (b:Block {note_id: $target_note, block_id: $block_id}) MERGE (n)-[:LinksToBlock]->(b)"
          in
          Result.bind block_result (fun () ->
              create_section_link conn ~note_id ~target_note link)))
    (Ok ()) pairs

let create_ghost_notes_bulk conn targets =
  let rows =
    List.map (fun target ->
      [ ("id", Db.Value.String target) ])
      targets
  in
  if rows = [] then Ok ()
  else
    exec "bulk create ghost Notes"
      ~params:[ Db.Param.rows "rows" rows ]
      conn
      "UNWIND $rows AS r MERGE (n:Note {id: r.id}) SET n.title = r.id, n.relative_path = '', n.filename = '', n.content_hash = '', n.state = 'unresolved'"

let create_planned_note_stubs conn candidates =
  candidates
  |> List.map (fun (candidate : note_candidate) -> candidate.id)
  |> uniq
  |> create_ghost_notes_bulk conn

let create_links_bulk conn ~note_id ~label target_ids =
  List.fold_left
    (fun result target ->
      Result.bind result (fun () ->
          exec ("create " ^ label)
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "target" target;
              ]
            conn
            ("MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE (n)-[:"
            ^ label ^ "]->(t)")))
    (Ok ()) target_ids

let promote_ghost_notes conn ~note_id ghost_ids =
  let ghost_ids =
    ghost_ids
    |> List.filter (fun id -> id <> "" && not (String.equal id note_id))
    |> uniq
  in
  if ghost_ids = [] then Ok ()
  else
    let params =
      [
        Db.Param.string "note_id" note_id;
        Db.Param.list "ghost_ids"
          (List.map (fun id -> Db.Value.String id) ghost_ids);
      ]
    in
    let ( let* ) = Result.bind in
    let* () =
      exec "promote ghost LinksTo"
        ~params conn
        "MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:LinksTo]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[:LinksTo]->(target) DELETE r"
    in
    let* () =
      exec "promote ghost Embeds"
        ~params conn
        "MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:Embeds]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[:Embeds]->(target) DELETE r"
    in
    exec "delete promoted ghost Notes"
      ~params conn
      "MATCH (ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) DETACH DELETE ghost"

let cleanup_note conn ~note_id =
  let statements =
    [
      ("cleanup Note Tagged", "MATCH (n:Note {id: $note_id})-[r:Tagged]->(:Tag) DELETE r");
      ("cleanup Note LinksTo", "MATCH (n:Note {id: $note_id})-[r:LinksTo]->(:Note) DELETE r");
      ("cleanup Note Embeds", "MATCH (n:Note {id: $note_id})-[r:Embeds]->(:Note) DELETE r");
      ("cleanup Note LinksToSection", "MATCH (n:Note {id: $note_id})-[r:LinksToSection]->(:Section) DELETE r");
      ("cleanup Note LinksToBlock", "MATCH (n:Note {id: $note_id})-[r:LinksToBlock]->(:Block) DELETE r");
      ("cleanup Note HasSection", "MATCH (n:Note {id: $note_id})-[r:HasSection]->(:Section) DELETE r");
      ("cleanup Note HasBlock", "MATCH (n:Note {id: $note_id})-[r:HasBlock]->(:Block) DELETE r");
      ("cleanup Section ParentSection outgoing", "MATCH (s:Section {note_id: $note_id})-[r:ParentSection]->(:Section) DELETE r");
      ("cleanup Section ParentSection incoming", "MATCH (:Section)-[r:ParentSection]->(s:Section {note_id: $note_id}) DELETE r");
      ("cleanup Section LinksToSection incoming", "MATCH (:Note)-[r:LinksToSection]->(s:Section {note_id: $note_id}) DELETE r");
      ("cleanup Sections", "MATCH (s:Section {note_id: $note_id}) DELETE s");
      ("cleanup Block LinksToBlock incoming", "MATCH (:Note)-[r:LinksToBlock]->(b:Block {note_id: $note_id}) DELETE r");
      ("cleanup Blocks", "MATCH (b:Block {note_id: $note_id}) DELETE b");
    ]
  in
  List.fold_left
    (fun result (operation, statement) ->
      match result with
      | Error _ as error -> error
      | Ok () ->
          exec operation
            ~params:[ Db.Param.string "note_id" note_id ]
            conn statement)
    (Ok ()) statements

let delete_indexed_notes_for_relative_except conn ~relative ~note_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "relative" relative; Db.Param.string "note_id" note_id ]
      ~cypher:
        "MATCH (n:Note {relative_path: $relative, state: 'indexed'}) WHERE n.id <> $note_id RETURN n.id"
      ~decode:Db.Decode.(string "n.id")
      ()
  in
  match Db.Connection.query conn query |> db "read stale Note ids for relative path" with
  | Error _ as error -> error
  | Ok ids ->
      List.fold_left
        (fun result id ->
          Result.bind result (fun () ->
              let ( let* ) = Result.bind in
              let* () = cleanup_note conn ~note_id:id in
              exec "delete stale Note for relative path"
                ~params:[ Db.Param.string "note_id" id ]
                conn "MATCH (n:Note {id: $note_id}) DELETE n"))
        (Ok ()) ids

let delete_indexed_note conn ~note_id =
  let ( let* ) = Result.bind in
  let* () = cleanup_note conn ~note_id in
  exec "delete stale Note"
    ~params:[ Db.Param.string "note_id" note_id ]
    conn "MATCH (n:Note {id: $note_id}) DELETE n"

let indexed_note_paths conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (n:Note {state: 'indexed'}) RETURN n.id, n.relative_path"
      ~decode:Db.Decode.(tuple2 (string "n.id") (string "n.relative_path"))
      ()
  in
  Db.Connection.query conn query |> db "read indexed Note paths"

let cleanup_deleted_files conn current_relatives =
  let current = Hashtbl.create (List.length current_relatives) in
  List.iter (fun relative -> Hashtbl.replace current relative ()) current_relatives;
  match indexed_note_paths conn with
  | Error _ as error -> error
  | Ok rows ->
      List.fold_left
        (fun result (id, relative) ->
          Result.bind result (fun deleted ->
              if relative <> "" && not (Hashtbl.mem current relative) then
                delete_indexed_note conn ~note_id:id |> Result.map (fun () -> true)
              else Ok deleted))
        (Ok false) rows

let warn_unsafe_wikilink ~note_id target =
  Output.Stderr.warn
    (Printf.sprintf
       "wikilink target rejected outside vault: note_id=%s target=%s action=fix-or-remove-link"
       note_id target)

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

let to_ladybug_error = function
  | Db_error { operation; cause } ->
      Eta_ladybug.Invalid_value
        (Format.asprintf "%s: %a" operation Eta_ladybug.pp_error cause)
  | error ->
      Eta_ladybug.Invalid_value
        (Format.asprintf "index file: %a" pp_error error)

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

let index_file_sync conn ~candidates ~vault_root ~path =
  match Indexer_freshness.read_snapshot path |> Result.map_error freshness_error with
  | Error _ as error -> error
  | Ok { source; mtime_ms } -> (
      match Parser.parse source with
      | Error error -> Error (Parse_error error)
      | Ok document ->
          let relative = relative_path ~root:vault_root path in
          let metadata =
            extract_note_metadata ~relative_path:relative
              ~filename:(Filename.basename path) document
          in
          let note_id = metadata.note_id in
          let title = metadata.display_title in
          let frontmatter = frontmatter_fields document.frontmatter in
          let created = metadata.created in
          let aliases = metadata.aliases in
          let frontmatter_tags = metadata.frontmatter_tags in
          let collected = Indexer_ast_collect.blocks document.blocks in
          let inline_fields = inline_field_values collected.inline_fields in
          let sections =
            build_sections ~body_start:document.body_start ~note_id ~source
              document.blocks
          in
          let candidate_index = Indexer_link_resolver.build candidates in
          let resolve_pairs xs =
            List.filter_map (fun link ->
                Option.map (fun target -> (link, target))
                  (resolve_one_link_target ~note_id ~candidates:candidate_index link))
              xs
          in
          let links_with_target = resolve_pairs collected.links in
          let embeds_with_target = resolve_pairs collected.embeds in
          let link_targets = List.map snd links_with_target in
          let embed_targets = List.map snd embeds_with_target in
          let all_targets = link_targets @ embed_targets |> uniq in
          let promotion_ghost_ids =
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
          let candidate_table =
            let t = Hashtbl.create (List.length candidates) in
            List.iter (fun (c : note_candidate) -> Hashtbl.add t c.id ()) candidates;
            t
          in
          let ghost_ids =
            List.filter (fun id -> not (Hashtbl.mem candidate_table id)) all_targets
          in
          Db.Connection.transaction conn (fun conn ->
              let result =
                let ( let* ) = Result.bind in
                let hash = Digest.string source |> Digest.to_hex in
                let* () =
                  delete_indexed_notes_for_relative_except conn ~relative ~note_id
                in
                let* () = cleanup_note conn ~note_id in
                let* () =
                  create_note conn ~id:note_id ~title ~relative
                    ~filename:(Filename.basename path) ~hash ~mtime_ms
                    ~aliases ~state:"indexed"
                in
                let* () =
                  promote_ghost_notes conn ~note_id promotion_ghost_ids
                in
                let* () = update_note_created conn ~id:note_id ~created in
                let* () = update_note_json conn ~id:note_id ~frontmatter ~inline_fields in
                let* () = create_sections_bulk conn ~note_id sections in
                let* () = create_has_sections_bulk conn ~note_id sections in
                let* () = create_parent_sections_bulk conn sections in
                let* () = create_blocks_bulk conn ~note_id ~source collected.block_ids in
                let* () = create_has_blocks_bulk conn ~note_id collected.block_ids in
                let* () = create_tags_bulk conn ~note_id ~source:"inline" (uniq collected.tags) in
                let* () =
                  create_tags_bulk conn ~note_id ~source:"frontmatter"
                    (uniq frontmatter_tags)
                in
                let* () = create_ghost_notes_bulk conn ghost_ids in
                let* () = create_links_bulk conn ~note_id ~label:"LinksTo" link_targets in
                let* () = create_links_bulk conn ~note_id ~label:"Embeds" embed_targets in
                let* () = create_section_and_block_links conn ~note_id links_with_target in
                let* () = create_section_and_block_links conn ~note_id embeds_with_target in
                Ok ()
              in
              Result.map_error to_ladybug_error result)
          |> db "index file transaction")

let index_file conn ~vault_root ~path =
  Eta.Effect.sync (fun () ->
      with_vault_lock_sync ~vault_root (fun () ->
      match query_note_candidates conn with
      | Error _ as error -> error
      | Ok candidates -> index_file_sync conn ~candidates ~vault_root ~path))
  |> Eta.Effect.bind Eta.Effect.from_result

let existing_file_state conn relative =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "relative_path" relative ]
      ~cypher:"MATCH (n:Note {relative_path: $relative_path}) RETURN n.content_hash, n.mtime_ms"
      ~decode:Db.Decode.(tuple2 (string "n.content_hash") (int "n.mtime_ms"))
      ()
  in
  Db.Connection.query conn query |> db "read Note freshness state"

let fresh conn ~vault_root path =
  let relative = relative_path ~root:vault_root path in
  match
    ( Indexer_freshness.read_snapshot path |> Result.map_error freshness_error,
      existing_file_state conn relative )
  with
  | Ok { source; mtime_ms }, Ok [ (stored_hash, stored_mtime_ms) ] ->
      let hash = Digest.string source |> Digest.to_hex in
      Ok (String.equal hash stored_hash && mtime_ms <= stored_mtime_ms)
  | Ok _, Ok [] -> Ok false
  | Ok _, Ok _ -> Ok false
  | Error _ as error, _ -> error
  | _, (Error _ as error) -> error

let index_vault_sync conn ~(vault : Vault.t) ~force =
  let files = Vault.walk_files vault in
  let current_relatives =
    List.map (fun path -> relative_path ~root:vault.root path) files
  in
  let summary =
    match
      Db.Connection.transaction conn (fun conn ->
          cleanup_deleted_files conn current_relatives
          |> Result.map_error to_ladybug_error)
      |> db "cleanup deleted files transaction"
    with
    | Error error -> Error error
    | Ok deleted_files ->
        let planned_candidates =
          List.filter_map (note_candidate_of_file ~vault_root:vault.root) files
        in
        let existing_result = query_note_candidates conn in
        let planned_stubs_result =
          match existing_result with
          | Error _ as error -> error
          | Ok existing ->
              let existing_ids = Hashtbl.create (List.length existing) in
              List.iter
                (fun (candidate : note_candidate) ->
                  Hashtbl.replace existing_ids candidate.id ())
                existing;
              planned_candidates
              |> List.filter (fun (candidate : note_candidate) ->
                     not (Hashtbl.mem existing_ids candidate.id))
              |> create_planned_note_stubs conn
        in
        let candidates_result =
          existing_result
          |> Result.map (fun existing -> merge_note_candidates existing planned_candidates)
        in
        let indexed_files = ref [] in
        let index_result =
        List.fold_left
          (fun result path ->
            let summary =
              match result with
              | Ok summary -> summary
              | Error _ ->
                  { files_scanned = 0; files_indexed = 0; files_skipped = 0; files_failed = 0 }
            in
            let summary = { summary with files_scanned = summary.files_scanned + 1 } in
            let should_index =
              if force then Ok true
              else fresh conn ~vault_root:vault.root path |> Result.map not
            in
            match should_index with
            | Error error ->
                Output.Stderr.error
                  (Format.asprintf "index failed for %s: %a" path pp_error error);
                Ok { summary with files_failed = summary.files_failed + 1 }
            | Ok false -> Ok { summary with files_skipped = summary.files_skipped + 1 }
            | Ok true -> (
                match candidates_result with
                | Error error ->
                    Output.Stderr.error
                      (Format.asprintf "index failed for %s: %a" path pp_error error);
                    Ok { summary with files_failed = summary.files_failed + 1 }
                | Ok candidates -> (
                    match index_file_sync conn ~candidates ~vault_root:vault.root ~path with
                    | Ok () ->
                        indexed_files := path :: !indexed_files;
                        Ok { summary with files_indexed = summary.files_indexed + 1 }
                    | Error error ->
                        Output.Stderr.error
                          (Format.asprintf "index failed for %s: %a" path pp_error error);
                        Ok { summary with files_failed = summary.files_failed + 1 })))
          (Ok { files_scanned = 0; files_indexed = 0; files_skipped = 0; files_failed = 0 })
          files
        in
        let reconcile_result summary =
          match query_note_candidates conn with
          | Error _ as error -> error
          | Ok final_candidates ->
              List.fold_left
                (fun result path ->
                  Result.bind result (fun () ->
                      index_file_sync conn ~candidates:final_candidates
                        ~vault_root:vault.root ~path))
                (Ok ()) !indexed_files
              |> Result.map (fun () -> summary)
        in
        (match planned_stubs_result with
        | Error _ as error -> error
        | Ok () -> Result.bind index_result reconcile_result)
        |> Result.map (fun summary -> (summary, deleted_files))
  in
  match summary with
  | Error _ as error -> error
  | Ok (summary, false) when summary.files_indexed = 0 -> Ok summary
  | Ok (summary, _) -> (
      match
        exec "drop Section FTS index" conn
          "CALL DROP_FTS_INDEX('Section', 'fts_section_text')"
        |> ignore_missing_index_drop "Section FTS index"
      with
      | Error _ as error -> error
      | Ok () -> (
          match exec "create Section FTS index" conn Schema.fts_index.create_call with
          | Ok () -> Ok summary
          | Error _ as error -> error))

let index_vault conn ~vault ~force =
  Eta.Effect.sync (fun () ->
      with_vault_lock_sync ~vault_root:vault.Vault.root (fun () ->
          index_vault_sync conn ~vault ~force))
  |> Eta.Effect.bind Eta.Effect.from_result

type section = Indexer_embedding_queue.section = {
  section_id : string;
  note_id : string;
  note_title : string;
  section_text : string;
  section_payload : string;
  content_hash : string;
  level : int;
  heading : string;
  byte_start : int;
  embedding_model_id : Db.Value.t;
  embedding_config_hash : Db.Value.t;
}

let sections conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (s:Section)<-[:HasSection]-(n:Note) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id, s.note_id, s.text, s.content_hash, s.embedding_model_id, s.embedding_config_hash, s.level + 0 AS level, s.heading, s.byte_start, n.title"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple3 (string "s.id") (string "s.note_id") (string "s.text"))
            (tuple3
               (tuple3 (string "s.content_hash") (value "s.embedding_model_id")
                  (value "s.embedding_config_hash"))
               (int "level") (string "s.heading"))
            (tuple2 (int "s.byte_start") (string "n.title")))
      ()
  in
  Db.Connection.query conn query |> db "read Sections for embedding"
  |> Result.map
       (fun rows ->
         rows
         |> List.map
              (fun ((section_id, note_id, section_text), ((content_hash, embedding_model_id, embedding_config_hash), level, heading), (byte_start, note_title)) ->
                {
                  section_id;
                  note_id;
                  note_title;
                  section_text;
                  section_payload = section_text;
                  content_hash;
                  level = Int64.to_int level;
                  heading;
                  byte_start = Int64.to_int byte_start;
                  embedding_model_id;
                  embedding_config_hash;
                })
         |> Indexer_embedding_queue.attach_payloads)

let update_embedding conn provider section vector =
  if List.length vector <> provider.dimensions then
    Error
      (Embedding_error
         (Printf.sprintf
            "embedding dimension mismatch for %s: got %d, expected %d"
            section.section_id (List.length vector) provider.dimensions))
  else
    exec "update Section embedding"
      ~params:
        [
          Db.Param.string "id" section.section_id;
          Db.Param.list "embedding" (List.map (fun v -> Db.Value.Float v) vector);
          Db.Param.string "model_id" provider.model_id;
          Db.Param.string "config_hash" provider.config_hash;
        ]
      conn
      "MATCH (s:Section {id: $id}) SET s.embedding = $embedding, s.embedding_model_id = $model_id, s.embedding_config_hash = $config_hash"

let cache_id ~content_hash ~config_hash = content_hash ^ ":" ^ config_hash

let vector_json vector =
  Output.Json.List (List.map (fun value -> Output.Json.Float value) vector)
  |> Output.Json.to_string

let vector_of_json text =
  match Output.Json.parse text with
  | Ok (Output.Json.List values) ->
      let rec loop acc = function
        | [] -> Some (List.rev acc)
        | Output.Json.Float value :: rest -> loop (value :: acc) rest
        | Output.Json.Int value :: rest -> loop (float_of_int value :: acc) rest
        | _ -> None
      in
      loop [] values
  | _ -> None

let vector_of_db_value = function
  | Db.Value.String text -> vector_of_json text
  | _ -> None

let cached_embedding conn provider section =
  let query =
    Db.Query.raw
      ~params:
        [
          Db.Param.string "id"
            (cache_id ~content_hash:section.content_hash
               ~config_hash:provider.config_hash);
        ]
      ~cypher:"MATCH (c:EmbeddingCache {id: $id}) RETURN c.embedding"
      ~decode:Db.Decode.(value "c.embedding")
      ()
  in
  match Db.Connection.query conn query |> db "read EmbeddingCache" with
  | Error _ as error -> error
  | Ok [] -> Ok None
  | Ok [ value ] -> (
      match vector_of_db_value value with
      | Some vector -> Ok (Some vector)
      | None ->
          Error
            (Embedding_error
               (Printf.sprintf "cached embedding has invalid vector value for %s: %s"
                  section.section_id
                  (Db.value_to_json value |> Output.Json.to_string))))
  | Ok _ ->
      Error
        (Embedding_error
           ("duplicate cached embedding for " ^ section.section_id))

let write_embedding_cache conn provider section vector =
  exec "write EmbeddingCache"
    ~params:
      [
        Db.Param.string "id"
          (cache_id ~content_hash:section.content_hash
             ~config_hash:provider.config_hash);
        Db.Param.string "content_hash" section.content_hash;
        Db.Param.string "config_hash" provider.config_hash;
        Db.Param.string "embedding" (vector_json vector);
      ]
    conn
    "MERGE (c:EmbeddingCache {id: $id}) SET c.content_hash = $content_hash, c.embedding_config_hash = $config_hash, c.embedding = $embedding"

let apply_batch conn provider sections vectors =
  let rec loop summary sections vectors =
    match (sections, vectors) with
    | [], [] -> Ok summary
    | section :: sections, vector :: vectors -> (
        match
          let ( let* ) = Result.bind in
          let* () = update_embedding conn provider section vector in
          write_embedding_cache conn provider section vector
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
  exec "drop Section vector index" conn
    "CALL DROP_VECTOR_INDEX('Section', 'hnsw_section_embedding')"
  |> ignore_missing_index_drop "Section vector index"

let create_vector_index conn =
  exec "create Section vector index" conn Schema.vector_index.create_call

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
  Eta.Effect.sync f |> Eta.Effect.bind Eta.Effect.from_result

let embed_pending conn ~vault_root provider ?(batch_size = 16) () =
  let concurrency = default_embedding_concurrency in
  let open Eta.Effect in
  result_sync (fun () -> acquire_vault_lock_sync ~vault_root)
  |> bind (fun lock_fd ->
  from_result (sections conn)
  |> bind (fun all_sections ->
         let queue_provider =
           {
             Indexer_embedding_queue.model_id = provider.model_id;
             config_hash = provider.config_hash;
           }
         in
         let needs_provider, skipped =
           List.partition
             (Indexer_embedding_queue.needs_embedding queue_provider)
             all_sections
         in
         let cached_result =
           List.fold_left
             (fun result section ->
               Result.bind result (fun (cached_count, pending) ->
                   match cached_embedding conn provider section with
                   | Error _ as error -> error
                   | Ok None -> Ok (cached_count, section :: pending)
                   | Ok (Some vector) ->
                       update_embedding conn provider section vector
                       |> Result.map (fun () -> (cached_count + 1, pending))))
             (Ok (0, [])) needs_provider
         in
         from_result cached_result |> bind (fun (cached_count, pending_rev) ->
         let pending = List.rev pending_rev in
         let initial =
           {
             sections_scanned = List.length all_sections;
             sections_embedded = cached_count;
             sections_skipped = List.length skipped;
             sections_failed = 0;
           }
         in
         let fetch (batch : section list) =
           let payloads =
             List.map
               (fun section ->
                 Indexer_embedding_queue.truncate_payload
                   ~section_id:section.section_id section.section_payload)
               batch
           in
           provider.embed payloads |> map (fun vectors -> (batch, vectors))
         in
         let apply_window fetched =
           let rec loop summary = function
             | [] -> pure summary
             | (batch, vectors) :: rest ->
                 result_sync (fun () -> apply_batch conn provider batch vectors)
                 |> bind (fun batch_summary ->
                        loop (merge_embedding_summary summary batch_summary)
                          rest)
           in
           loop
             { sections_scanned = 0; sections_embedded = 0; sections_skipped = 0; sections_failed = 0 }
             fetched
         in
         let rec run summary batches =
           match Indexer_embedding_queue.take concurrency batches with
           | [], [] -> pure summary
           | window, rest ->
               par_map fetch window
               |> bind apply_window
               |> bind (fun window_summary ->
                      run (merge_embedding_summary summary window_summary) rest)
         in
         match (cached_count, pending) with
         | 0, [] -> pure initial
         | _, [] ->
             result_sync (fun () -> drop_vector_index conn)
             |> bind (fun () -> pure initial)
             |> finally (result_sync (fun () -> create_vector_index conn))
         | _, _ ->
             result_sync (fun () -> drop_vector_index conn)
             |> bind (fun () ->
                    run initial (Indexer_embedding_queue.batches batch_size pending))
             |> finally (result_sync (fun () -> create_vector_index conn))))
  |> finally (result_sync (fun () -> release_vault_lock_sync lock_fd)))

let vectors_of_response (response : Eta_ai.embedding_response) =
  let vectors =
    response.Eta_ai.embeddings
    |> List.map (fun embedding ->
           match embedding.Eta_ai.embedding with
           | Eta_ai.Embedding_float vector -> Ok vector
           | Embedding_base64 _ ->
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
        let request =
          Embedding.request ~model:model_id ~dimensions
            ~input:(Eta_ai.Embedding_texts payloads)
        in
        Eta_ai_openrouter.Embeddings.run_with_routing client ~api_key
          ~input_type:embedding_config.document_input_type request
        |> Eta.Effect.map_error (fun error ->
               Embedding_error (Embedding.error_to_string error))
        |> Eta.Effect.timeout_as (Eta.Duration.seconds 120)
             ~on_timeout:
               (Embedding_error "embedding provider timed out after 120 seconds")
        |> Eta.Effect.bind (fun response ->
               Eta.Effect.from_result (vectors_of_response response)));
  }
