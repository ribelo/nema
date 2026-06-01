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
  path |> String.split_on_char '/'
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

let inline_text inlines =
  let buffer = Buffer.create 64 in
  let rec inline ({ Ast.value; _ } : Ast.inline) =
    match value with
    | Text text | Code_span text | Autolink text | Html_inline text | Math_span text ->
        Buffer.add_string buffer text
    | Emphasis children | Strong children | Highlight children -> List.iter inline children
    | Markdown_link { label; _ } | Image { alt = label; _ } -> List.iter inline label
    | Soft_break | Hard_break -> Buffer.add_char buffer '\n'
    | Wikilink link | Embed link -> Buffer.add_string buffer link.target
    | Tag tag -> Buffer.add_string buffer ("#" ^ tag)
    | Block_id id -> Buffer.add_string buffer ("^" ^ id)
    | Dataview_field { key; value } ->
        Buffer.add_string buffer key;
        Buffer.add_string buffer ":: ";
        List.iter inline value
    | Footnote_ref label -> Buffer.add_string buffer label
  in
  List.iter inline inlines;
  Buffer.contents buffer

type collected = {
  links : Ast.wikilink list;
  embeds : Ast.wikilink list;
  tags : string list;
  block_ids : (string * Position.t) list;
  inline_fields : (string * string) list;
}

let empty_collected =
  { links = []; embeds = []; tags = []; block_ids = []; inline_fields = [] }

let rec collect_inline acc ({ Ast.value; _ } : Ast.inline) =
  match value with
  | Wikilink link -> { acc with links = link :: acc.links }
  | Embed link -> { acc with embeds = link :: acc.embeds }
  | Tag tag -> { acc with tags = tag :: acc.tags }
  | Emphasis children | Strong children | Highlight children
  | Markdown_link { label = children; _ } | Image { alt = children; _ } ->
      List.fold_left collect_inline acc children
  | Dataview_field { key; value = children } ->
      let acc =
        { acc with inline_fields = (key, inline_text children) :: acc.inline_fields }
      in
        List.fold_left collect_inline acc children
  | _ -> acc

and collect_list_item acc (item : Ast.list_item) =
  let acc = List.fold_left collect_inline acc item.content in
  let acc =
    match item.block_id with
    | None -> acc
    | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }
  in
  List.fold_left collect_list_item acc item.children

and collect_block acc (block : Ast.block) =
  let acc =
    match block.value with
    | Heading { content; _ } | Paragraph content | Footnote_def { content; _ } ->
        List.fold_left collect_inline acc content
    | Callout { title; _ } -> List.fold_left collect_inline acc title
    | List items -> List.fold_left collect_list_item acc items
    | _ -> acc
  in
  match block.block_id with
  | None -> acc
  | Some id -> { acc with block_ids = (id, block.position) :: acc.block_ids }

let uniq strings =
  List.fold_left
    (fun acc value -> if List.exists (String.equal value) acc then acc else value :: acc)
    [] strings
  |> List.rev

let yaml_number_value text =
  match Int64.of_string_opt text with
  | Some value -> Db.Value.Int value
  | None -> (
      match Float.of_string_opt text with
      | Some value -> Db.Value.Float value
      | None -> Db.Value.String text)

let rec yaml_json = function
  | Ast.Yaml_null -> Output.Json.Null
  | Yaml_bool value -> Bool value
  | Yaml_number value -> (
      match int_of_string_opt value with
      | Some value -> Int value
      | None -> (
          match Float.of_string_opt value with
          | Some value -> Float value
          | None -> String value))
  | Yaml_date value | Yaml_string value -> String value
  | Yaml_list values -> List (List.map yaml_json values)
  | Yaml_object fields -> Object (List.map (fun (key, value) -> (key, yaml_json value)) fields)

let frontmatter_fields = function
  | None -> "{}"
  | Some (frontmatter : Ast.frontmatter) ->
      Output.Json.to_string
        (Output.Json.Object
           (List.map (fun (key, value) -> (key, yaml_json value)) frontmatter.fields))

(* Round-trips through JSON string serialization; see update_note_json comment. *)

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

(* Round-trips through JSON string serialization; see update_note_json comment. *)
let inline_field_values fields =
  fields
  |> List.rev
  |> List.map (fun (key, value) -> (key, Output.Json.String value))
  |> fun fields -> Output.Json.to_string (Object fields)

let substring source start stop =
  String.sub source start (max 0 (stop - start))

let slug text =
  let buffer = Buffer.create (String.length text) in
  let add_dash pending_dash =
    if Buffer.length buffer > 0 && not pending_dash then Buffer.add_char buffer '-';
    true
  in
  let pending_dash =
    String.fold_left
      (fun pending_dash char ->
        match char with
        | 'A' .. 'Z' ->
            Buffer.add_char buffer (Char.lowercase_ascii char);
            false
        | 'a' .. 'z' | '0' .. '9' ->
            Buffer.add_char buffer char;
            false
        | _ -> add_dash pending_dash)
      true text
  in
  let value = Buffer.contents buffer in
  if pending_dash && String.length value > 0 && value.[String.length value - 1] = '-' then
    String.sub value 0 (String.length value - 1)
  else value

type indexed_section = {
  section_id : string;
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  parent_id : string option;
}

type heading_seed = {
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
}

let section_seeds blocks =
  List.filter_map
    (fun (block : Ast.block) ->
      match block.value with
      | Heading { level; content } ->
          let heading = inline_text content in
          Some
            {
              level;
              heading;
              heading_id = slug heading;
              byte_start = Position.start_offset block.position;
            }
      | _ -> None)
    blocks

let build_sections ~note_id ~source blocks =
  let seeds = section_seeds blocks in
  let body_start =
    match blocks with
    | [] -> String.length source
    | block :: _ -> Position.start_offset block.position
  in
  let first_heading_start =
    match seeds with [] -> String.length source | seed :: _ -> seed.byte_start
  in
  let synthetic =
    {
      section_id = note_id ^ "#0";
      level = 0;
      heading = "";
      heading_id = "";
      byte_start = body_start;
      byte_end = first_heading_start;
      text = substring source body_start first_heading_start;
      parent_id = None;
    }
  in
  let rec loop index (stack : indexed_section list) acc = function
    | [] -> List.rev (synthetic :: acc)
    | seed :: rest ->
        let byte_end =
          match rest with [] -> String.length source | next :: _ -> next.byte_start
        in
        let stack =
          List.filter
            (fun (parent : indexed_section) -> parent.level < seed.level)
            stack
        in
        let parent_id =
          match stack with
          | parent :: _ -> Some parent.section_id
          | [] -> Some synthetic.section_id
        in
        let section =
          {
            section_id = note_id ^ "#" ^ string_of_int index;
            level = seed.level;
            heading = seed.heading;
            heading_id = seed.heading_id;
            byte_start = seed.byte_start;
            byte_end;
            text = substring source seed.byte_start byte_end;
            parent_id;
          }
        in
        loop (index + 1) (section :: stack) (section :: acc) rest
  in
  loop 1 [] [] seeds

let exec operation ?params conn statement =
  Db.Connection.exec ?params conn statement |> db operation

let file_mtime_ms path =
  try Ok (Int64.of_float ((Unix.stat path).st_mtime *. 1000.))
  with Unix.Unix_error (_, _, message) -> Error (File_error message)

let timestamp_of_mtime_ms mtime_ms =
  let time = Int64.to_float mtime_ms /. 1000. in
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d"
    (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday tm.tm_hour tm.tm_min tm.tm_sec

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
  | None -> Ok ()
  | Some created ->
      exec "set Note created"
        ~params:[ Db.Param.string "id" id; Db.Param.string "created" created ]
        conn
        "MATCH (n:Note {id: $id}) SET n.created = CAST($created, \"TIMESTAMP\")"

let update_note_json conn ~id ~frontmatter ~inline_fields =
  (* LadybugDB has no JSON Param variant, so frontmatter and inline_fields are
     serialised to JSON strings and CAST in Cypher.  The double-serialization
     (Output.Json.t -> string -> Param.string -> CAST AS JSON) is lossy for
     strings that contain JSON-escape-worthy characters.  If LadybugDB adds a
     Param.json variant or DuckDB accepts STRUCT/MAP as JSON, switch to
     Param.struct_ / Param.map. *)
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

let create_tags_bulk conn ~note_id ~source tags =
  List.fold_left
    (fun result tag ->
      Result.bind result (fun () ->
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
            ^ " WITH t MATCH (n:Note {id: $note_id}) MERGE (n)-[:Tagged {source: $source}]->(t)")))
    (Ok ()) tags

type note_candidate = {
  id : string;
  relative_path : string;
  filename : string;
  title : string;
  aliases : string list;
}

let string_list_value = function
  | Db.Value.List values ->
      values
      |> List.filter_map (function Db.Value.String value -> Some value | _ -> None)
  | _ -> []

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
  Db.Connection.query conn query |> db "resolve Note target"
  |> Result.map
       (List.map
          (fun (((id, relative_path, filename), title, aliases)) ->
            {
              id;
              relative_path;
              filename;
              title;
              aliases = string_list_value aliases;
            }))

let lowercase = String.lowercase_ascii

type note_candidate_index = {
  all : note_candidate list;
  by_filename : (string, note_candidate) Hashtbl.t;
  by_alias : (string, note_candidate) Hashtbl.t;
  by_title : (string, note_candidate) Hashtbl.t;
}

let path_without_extension path =
  drop_markdown_extension path

let starts_with ~prefix value =
  let prefix_length = String.length prefix in
  String.length value >= prefix_length
  && String.sub value 0 prefix_length = prefix

let path_prefix target =
  match List.rev (String.split_on_char '/' target) with
  | [] | [ _ ] -> None
  | _ :: reversed_prefix ->
      Some (String.concat "/" (List.rev reversed_prefix))

let candidate_path_key candidate =
  path_without_extension candidate.relative_path

let candidate_sort left right =
  let left_path = candidate_path_key left in
  let right_path = candidate_path_key right in
  match Int.compare (String.length left_path) (String.length right_path) with
  | 0 -> String.compare (lowercase left_path) (lowercase right_path)
  | value -> value

let choose_candidate candidates =
  match List.sort candidate_sort candidates with
  | [] -> None
  | candidate :: _ -> Some candidate.id

let under_prefix prefix candidate =
  starts_with ~prefix:(lowercase prefix ^ "/")
    (lowercase (candidate_path_key candidate))

let filename_stem filename =
  filename |> Filename.basename |> drop_markdown_extension

let add_candidate table key candidate =
  Hashtbl.add table (lowercase key) candidate

let build_candidate_index candidates =
  let size = max 16 (List.length candidates) in
  let by_filename = Hashtbl.create size in
  let by_alias = Hashtbl.create size in
  let by_title = Hashtbl.create size in
  List.iter
    (fun candidate ->
      add_candidate by_filename (filename_stem candidate.filename) candidate;
      add_candidate by_title candidate.title candidate;
      List.iter (fun alias -> add_candidate by_alias alias candidate) candidate.aliases)
    candidates;
  { all = candidates; by_filename; by_alias; by_title }

let resolve_from_candidates index target =
  let basename = Filename.basename target in
  let target_key = lowercase basename in
  let candidates table key = Hashtbl.find_all table (lowercase key) in
  let scoped, filename_matches, alias_matches, title_matches =
    match path_prefix target with
    | None ->
        ( index.all,
          candidates index.by_filename basename,
          candidates index.by_alias target,
          candidates index.by_title target )
    | Some prefix ->
        let scoped = List.filter (under_prefix prefix) index.all in
        ( scoped,
          List.filter
            (fun candidate ->
              String.equal (lowercase (filename_stem candidate.filename)) target_key)
            scoped,
          List.filter
            (fun candidate ->
              List.exists
                (fun alias -> String.equal (lowercase alias) target_key)
                candidate.aliases)
            scoped,
          List.filter
            (fun candidate -> String.equal (lowercase candidate.title) target_key)
            scoped )
  in
  ignore scoped;
  match choose_candidate filename_matches with
  | Some _ as id -> id
  | None -> (
      match choose_candidate alias_matches with
      | Some _ as id -> id
      | None -> choose_candidate title_matches)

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

let cleanup_note conn ~note_id =
  let statements =
    [
      "MATCH (:Note)-[r:LinksTo]->(n:Note {id: $note_id}) DELETE r";
      "MATCH (:Note)-[r:Embeds]->(n:Note {id: $note_id}) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:Tagged]->(:Tag) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:LinksTo]->(:Note) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:Embeds]->(:Note) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:LinksToSection]->(:Section) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:LinksToBlock]->(:Block) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:HasSection]->(:Section) DELETE r";
      "MATCH (n:Note {id: $note_id})-[r:HasBlock]->(:Block) DELETE r";
      "MATCH (s:Section {note_id: $note_id})-[r:ParentSection]->(:Section) DELETE r";
      "MATCH (:Section)-[r:ParentSection]->(s:Section {note_id: $note_id}) DELETE r";
      "MATCH (s:Section {note_id: $note_id}) DELETE s";
      "MATCH (b:Block {note_id: $note_id}) DELETE b";
    ]
  in
  List.fold_left
    (fun result statement ->
      match result with
      | Error _ as error -> error
      | Ok () ->
          exec "cleanup Note"
            ~params:[ Db.Param.string "note_id" note_id ]
            conn statement)
    (Ok ()) statements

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
          Result.bind result (fun () ->
              if relative <> "" && not (Hashtbl.mem current relative) then
                delete_indexed_note conn ~note_id:id
              else Ok ()))
        (Ok ()) rows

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
    match resolve_from_candidates candidates target with
    | Some _ as resolved -> resolved
    | None -> Some target

let to_ladybug_error = function
  | Db_error { operation; cause } ->
      Eta_ladybug.Invalid_value
        (Format.asprintf "%s: %a" operation Eta_ladybug.pp_error cause)
  | error ->
      Eta_ladybug.Invalid_value
        (Format.asprintf "index file: %a" pp_error error)

let index_file_sync conn ~candidates ~vault_root ~path =
  let source =
    try Ok (In_channel.with_open_bin path In_channel.input_all)
    with Sys_error message -> Error (File_error message)
  in
  match source with
  | Error _ as error -> error
  | Ok source -> (
      match Parser.parse source with
      | Error error -> Error (Parse_error error)
      | Ok document ->
          let relative = relative_path ~root:vault_root path in
          let note_id =
            match document.frontmatter with
            | Some frontmatter -> (
                match yaml_string "id" frontmatter.fields with
                | Some id -> id
                | None -> drop_markdown_extension relative)
            | None -> drop_markdown_extension relative
          in
          let h1_title =
            List.find_map
              (fun (block : Ast.block) ->
                match block.value with
                | Heading { level = 1; content } -> Some (inline_text content)
                | _ -> None)
              document.blocks
          in
          let title =
            match document.frontmatter with
            | Some frontmatter -> (
                match yaml_string "title" frontmatter.fields with
                | Some title -> title
                | None ->
                    Option.value h1_title
                      ~default:(Filename.basename (drop_markdown_extension relative)))
            | None ->
                Option.value h1_title
                  ~default:(Filename.basename (drop_markdown_extension relative))
          in
          let frontmatter = frontmatter_fields document.frontmatter in
          let created =
            match document.frontmatter with
            | None -> None
            | Some frontmatter -> yaml_string "created" frontmatter.fields
          in
          let aliases =
            match document.frontmatter with
            | None -> []
            | Some frontmatter -> yaml_string_list "aliases" frontmatter.fields
          in
          let frontmatter_tags =
            match document.frontmatter with
            | None -> []
            | Some frontmatter -> frontmatter_tags frontmatter.fields
          in
          let collected = List.fold_left collect_block empty_collected document.blocks in
          let inline_fields = inline_field_values collected.inline_fields in
          let sections = build_sections ~note_id ~source document.blocks in
          let candidate_index = build_candidate_index candidates in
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
                let* mtime_ms = file_mtime_ms path in
                let* () = cleanup_note conn ~note_id in
                let* () =
                  create_note conn ~id:note_id ~title ~relative
                    ~filename:(Filename.basename path) ~hash ~mtime_ms
                    ~aliases ~state:"indexed"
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
      match query_note_candidates conn with
      | Error _ as error -> error
      | Ok candidates -> index_file_sync conn ~candidates ~vault_root ~path)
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

let file_hash path =
  try
    let source = In_channel.with_open_bin path In_channel.input_all in
    Ok (Digest.string source |> Digest.to_hex)
  with Sys_error message -> Error (File_error message)

let fresh conn ~vault_root path =
  let relative = relative_path ~root:vault_root path in
  match (file_hash path, file_mtime_ms path, existing_file_state conn relative) with
  | Ok hash, Ok mtime_ms, Ok [ (stored_hash, stored_mtime_ms) ] ->
      Ok (String.equal hash stored_hash && mtime_ms <= stored_mtime_ms)
  | Ok _, Ok _, Ok [] -> Ok false
  | Ok _, Ok _, Ok _ -> Ok false
  | Error _ as error, _, _ -> error
  | _, (Error _ as error), _ -> error
  | _, _, (Error _ as error) -> error

let index_vault_sync conn ~(vault : Vault.t) ~force =
  let files = Vault.walk_files vault in
  let current_relatives =
    List.map (fun path -> relative_path ~root:vault.root path) files
  in
  let summary =
    match cleanup_deleted_files conn current_relatives with
    | Error error -> Error error
    | Ok () ->
        let candidates_result = query_note_candidates conn in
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
                    | Ok () -> Ok { summary with files_indexed = summary.files_indexed + 1 }
                    | Error error ->
                        Output.Stderr.error
                          (Format.asprintf "index failed for %s: %a" path pp_error error);
                        Ok { summary with files_failed = summary.files_failed + 1 })))
          (Ok { files_scanned = 0; files_indexed = 0; files_skipped = 0; files_failed = 0 })
          files
  in
  match summary with
  | Error _ as error -> error
  | Ok summary when summary.files_indexed = 0 -> Ok summary
  | Ok summary -> (
      ignore
        (exec "drop Section FTS index" conn
           "CALL DROP_FTS_INDEX('Section', 'fts_section_text')");
      match exec "create Section FTS index" conn Schema.fts_index.create_call with
      | Ok () -> Ok summary
      | Error _ as error -> error)

let index_vault conn ~vault ~force =
  Eta.Effect.sync (fun () -> index_vault_sync conn ~vault ~force)
  |> Eta.Effect.bind Eta.Effect.from_result

type section = {
  section_id : string;
  note_id : string;
  note_title : string;
  section_text : string;
  section_payload : string;
  level : int;
  heading : string;
  byte_start : int;
  embedding_model_id : Db.Value.t;
  embedding_config_hash : Db.Value.t;
}

let embedding_payload ~title ~breadcrumb ~text =
  if String.equal breadcrumb "" then title ^ "\n\n" ^ text
  else title ^ "\n" ^ breadcrumb ^ "\n\n" ^ text

let attach_embedding_payloads rows =
  let sorted =
    List.sort
      (fun left right ->
        match String.compare left.note_id right.note_id with
        | 0 -> Int.compare left.byte_start right.byte_start
        | value -> value)
      rows
  in
  let rec run current_note stack acc = function
    | [] -> List.rev acc
    | section :: rest ->
        let stack =
          if String.equal current_note section.note_id then stack else []
        in
        let stack =
          List.filter (fun parent -> parent.level < section.level) stack
        in
        let breadcrumb =
          if section.level = 0 || String.equal section.heading "" then ""
          else
            List.rev_map (fun parent -> parent.heading) stack
            @ [ section.heading ]
            |> String.concat " > "
        in
        let section =
          {
            section with
            section_payload =
              embedding_payload ~title:section.note_title ~breadcrumb
                ~text:section.section_text;
          }
        in
        let stack =
          if section.level = 0 then stack else section :: stack
        in
        run section.note_id stack (section :: acc) rest
  in
  run "" [] [] sorted

let sections conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (s:Section)<-[:HasSection]-(n:Note) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id, s.note_id, s.text, s.embedding_model_id, s.embedding_config_hash, s.level + 0 AS level, s.heading, s.byte_start, n.title"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple3 (string "s.id") (string "s.note_id") (string "s.text"))
            (tuple3
               (tuple2 (value "s.embedding_model_id")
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
              (fun ((section_id, note_id, section_text), ((embedding_model_id, embedding_config_hash), level, heading), (byte_start, note_title)) ->
                {
                  section_id;
                  note_id;
                  note_title;
                  section_text;
                  section_payload = section_text;
                  level = Int64.to_int level;
                  heading;
                  byte_start = Int64.to_int byte_start;
                  embedding_model_id;
                  embedding_config_hash;
                })
         |> attach_embedding_payloads)

let needs_embedding provider section =
  match (section.embedding_model_id, section.embedding_config_hash) with
  | Db.Value.String model_id, Db.Value.String config_hash ->
      (not (String.equal model_id provider.model_id))
      || not (String.equal config_hash provider.config_hash)
  | _ -> true

let truncate_payload section_id text =
  let max_bytes = 32 * 1024 in
  if String.length text <= max_bytes then text
  else (
    Output.Stderr.warn
      (Printf.sprintf "embedding payload truncated for %s by %d bytes" section_id
         (String.length text - max_bytes));
    String.sub text 0 max_bytes)

let rec take n acc = function
  | [] -> (List.rev acc, [])
  | rest when n = 0 -> (List.rev acc, rest)
  | item :: rest -> take (n - 1) (item :: acc) rest

let batches size items =
  if size <= 0 then invalid_arg "Indexer.embed_pending: batch_size must be positive";
  let rec loop acc = function
    | [] -> List.rev acc
    | items ->
        let batch, rest = take size [] items in
        loop (batch :: acc) rest
  in
  loop [] items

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

let apply_batch conn provider sections vectors =
  let rec loop summary sections vectors =
    match (sections, vectors) with
    | [], [] -> Ok summary
    | section :: sections, vector :: vectors -> (
        match update_embedding conn provider section vector with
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
  match
    exec "drop Section vector index" conn
      "CALL DROP_VECTOR_INDEX('Section', 'hnsw_section_embedding')"
  with
  | Ok () -> Ok ()
  | Error error ->
      Output.Stderr.warn
        (Format.asprintf "drop Section vector index failed before rebuild: %a"
           pp_error error);
      Ok ()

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

let embed_pending conn provider ?(batch_size = 16) () =
  let concurrency = default_embedding_concurrency in
  let open Eta.Effect in
  from_result (sections conn)
  |> bind (fun all_sections ->
         let pending, skipped =
           List.partition (needs_embedding provider) all_sections
         in
         let initial =
           {
             sections_scanned = List.length all_sections;
             sections_embedded = 0;
             sections_skipped = List.length skipped;
             sections_failed = 0;
           }
         in
         let fetch (batch : section list) =
           let payloads =
             List.map
               (fun section -> truncate_payload section.section_id section.section_payload)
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
           match take concurrency [] batches with
           | [], [] -> pure summary
           | window, rest ->
               par_map fetch window
               |> bind apply_window
               |> bind (fun window_summary ->
                      run (merge_embedding_summary summary window_summary) rest)
         in
         match pending with
         | [] -> pure initial
         | _ ->
             result_sync (fun () -> drop_vector_index conn)
             |> bind (fun () ->
                    run initial (batches batch_size pending))
             |> finally (result_sync (fun () -> create_vector_index conn)))

let vectors_of_response (response : Eta_ai.embedding_response) =
  let vectors =
    response.Eta_ai.embeddings
    |> List.map (fun embedding ->
           match embedding.Eta_ai.embedding with
           | Eta_ai.Embedding_float vector -> Ok vector
           | Embedding_base64 _ ->
               Error
                 (Embedding_error "embedding provider returned base64 vectors"))
  in
  List.fold_right
    (fun result acc ->
      match (result, acc) with
      | Ok value, Ok values -> Ok (value :: values)
      | Error _ as error, _ -> error
      | _, (Error _ as error) -> error)
    vectors (Ok [])

let openrouter_embedding_provider client ~api_key ~model_id ~dimensions =
  let config_hash =
    Embedding_config.(
      (of_config
         {
           Config.default with
           embedding_model = model_id;
           embedding_dimensions = dimensions;
         })
        .hash)
  in
  {
    model_id;
    dimensions;
    config_hash;
    embed =
      (fun payloads ->
        let request =
          Embedding.request ~model:model_id ~dimensions
            ~input:(Eta_ai.Embedding_texts payloads)
        in
        Eta_ai_openrouter.Embeddings.run_with_routing client ~api_key
          ~input_type:"search_document" request
        |> Eta.Effect.map_error (fun error ->
               Embedding_error (Embedding.error_to_string error))
        |> Eta.Effect.timeout_as (Eta.Duration.seconds 120)
             ~on_timeout:
               (Embedding_error
                  "embedding provider timed out after 120 seconds")
        |> Eta.Effect.bind (fun response ->
               Eta.Effect.from_result (vectors_of_response response)));
  }
