type error =
  | File_error of string
  | Parse_error of Parse_error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Embedding_error of string

let pp_error ppf = function
  | File_error message -> Format.pp_print_string ppf message
  | Parse_error error -> Parse_error.pp ppf error
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Embedding_error message -> Format.pp_print_string ppf message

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
  block_ids : (string * Ast.block) list;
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
  | Some id -> { acc with block_ids = (id, block) :: acc.block_ids }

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

let inline_field_values fields =
  fields
  |> List.rev
  |> List.map (fun (key, value) -> (key, Output.Json.String value))
  |> fun fields -> Output.Json.to_string (Object fields)

let cypher_string text =
  "'" ^ String.concat "\\'" (String.split_on_char '\'' text) ^ "'"

let cypher_string_list values =
  "[" ^ String.concat ", " (List.map cypher_string values) ^ "]"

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
  let first_heading_start =
    match seeds with [] -> String.length source | seed :: _ -> seed.byte_start
  in
  let synthetic =
    if first_heading_start = 0 then None
    else
      Some
        {
          section_id = note_id ^ "#0";
          level = 0;
          heading = "";
          heading_id = "";
          byte_start = 0;
          byte_end = first_heading_start;
          text = substring source 0 first_heading_start;
          parent_id = None;
        }
  in
  let rec loop index (stack : indexed_section list) acc = function
    | [] -> (match synthetic with None -> List.rev acc | Some section -> List.rev (section :: acc))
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
          | [] -> Option.map (fun section -> section.section_id) synthetic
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

let create_note conn ~id ~title ~relative ~filename ~hash ~mtime_ms ~aliases ~state =
  exec "create Note"
    ~params:
      [
        Db.Param.string "id" id;
        Db.Param.string "title" title;
        Db.Param.string "relative_path" relative;
        Db.Param.string "filename" filename;
        Db.Param.string "content_hash" hash;
        Db.Param.int "mtime_ms" mtime_ms;
        Db.Param.string "state" state;
      ]
    conn
    ("MERGE (n:Note {id: $id}) SET n.title = $title, n.relative_path = $relative_path, n.filename = $filename, n.content_hash = $content_hash, n.mtime_ms = $mtime_ms, n.aliases = "
    ^ cypher_string_list aliases
    ^ ", n.state = $state")

let update_note_created conn ~id ~created =
  match created with
  | None -> Ok ()
  | Some created ->
      exec "set Note created"
        ~params:[ Db.Param.string "id" id; Db.Param.string "created" created ]
        conn
        "MATCH (n:Note {id: $id}) SET n.created = CAST($created, \"TIMESTAMP\")"

let update_note_json conn ~id ~frontmatter ~inline_fields =
  exec "set Note JSON"
    ~params:
      [
        Db.Param.string "id" id;
        Db.Param.string "frontmatter" frontmatter;
        Db.Param.string "inline_fields" inline_fields;
      ]
    conn
    "MATCH (n:Note {id: $id}) SET n.frontmatter = CAST($frontmatter, \"JSON\"), n.inline_fields = CAST($inline_fields, \"JSON\")"

let existing_section_hash conn section_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "id" section_id ]
      ~cypher:"MATCH (s:Section {id: $id}) RETURN s.content_hash"
      ~decode:Db.Decode.(string "s.content_hash")
      ()
  in
  Db.Connection.query conn query |> db "read Section content_hash"
  |> Result.map (function [ hash ] -> Some hash | [] -> None | _ -> None)

let create_section conn ~note_id section =
  let content_hash = Digest.string section.text |> Digest.to_hex in
  let embedding_reset =
    match existing_section_hash conn section.section_id with
    | Error _ as error -> error
    | Ok (Some previous) when String.equal previous content_hash -> Ok ""
    | Ok _ -> Ok ", s.embedding_model_id = '', s.embedding_config_hash = ''"
  in
  match embedding_reset with
  | Error _ as error -> error
  | Ok embedding_reset ->
      exec "create Section"
        ~params:
          [
            Db.Param.string "id" section.section_id;
            Db.Param.string "note_id" note_id;
            Db.Param.int "level" (Int64.of_int section.level);
            Db.Param.string "heading" section.heading;
            Db.Param.string "heading_id" section.heading_id;
            Db.Param.int "byte_start" (Int64.of_int section.byte_start);
            Db.Param.int "byte_end" (Int64.of_int section.byte_end);
            Db.Param.string "content_hash" content_hash;
            Db.Param.string "text" section.text;
          ]
        conn
        ("MERGE (s:Section {id: $id}) SET s.note_id = $note_id, s.level = $level, s.heading = $heading, s.heading_id = $heading_id, s.byte_start = $byte_start, s.byte_end = $byte_end, s.content_hash = $content_hash, s.text = $text"
        ^ embedding_reset)

let create_has_section conn ~note_id ~section_id =
  exec "create HasSection"
    ~params:[ Db.Param.string "note_id" note_id; Db.Param.string "section_id" section_id ]
    conn
    "MATCH (n:Note {id: $note_id}), (s:Section {id: $section_id}) MERGE (n)-[:HasSection]->(s)"

let create_parent_section conn ~child_id ~parent_id =
  exec "create ParentSection"
    ~params:[ Db.Param.string "child_id" child_id; Db.Param.string "parent_id" parent_id ]
    conn
    "MATCH (child:Section {id: $child_id}), (parent:Section {id: $parent_id}) MERGE (child)-[:ParentSection]->(parent)"

let create_block conn ~note_id ~source ((block_id, block) : string * Ast.block) =
  let id = note_id ^ "^" ^ block_id in
  let byte_start = Position.start_offset block.position in
  let byte_end = Position.end_offset block.position in
  exec "create Block"
    ~params:
      [
        Db.Param.string "id" id;
        Db.Param.string "note_id" note_id;
        Db.Param.string "block_id" block_id;
        Db.Param.int "byte_start" (Int64.of_int byte_start);
        Db.Param.int "byte_end" (Int64.of_int byte_end);
        Db.Param.string "text" (substring source byte_start byte_end);
      ]
    conn
    "MERGE (b:Block {id: $id}) SET b.note_id = $note_id, b.block_id = $block_id, b.byte_start = $byte_start, b.byte_end = $byte_end, b.text = $text"

let create_has_block conn ~note_id ~block_id =
  exec "create HasBlock"
    ~params:[ Db.Param.string "note_id" note_id; Db.Param.string "block_id" block_id ]
    conn
    "MATCH (n:Note {id: $note_id}), (b:Block {id: $block_id}) MERGE (n)-[:HasBlock]->(b)"

let create_tag conn ~note_id tag =
  exec "merge Tag"
    ~params:[ Db.Param.string "name" tag; Db.Param.string "note_id" note_id; Db.Param.string "source" "inline" ]
    conn
    "MERGE (t:Tag {name: $name}) WITH t MATCH (n:Note {id: $note_id}) MERGE (n)-[:Tagged {source: $source}]->(t)"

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

let resolve_from_candidates candidates target =
  let basename = Filename.basename target in
  let target_key = lowercase basename in
  let scoped =
    match path_prefix target with
    | None -> candidates
    | Some prefix -> List.filter (under_prefix prefix) candidates
  in
  let filename_matches =
    scoped
    |> List.filter (fun candidate ->
           String.equal (lowercase (filename_stem candidate.filename)) target_key)
  in
  match choose_candidate filename_matches with
  | Some _ as id -> id
  | None -> (
      let alias_matches =
        scoped
        |> List.filter (fun candidate ->
               List.exists
                 (fun alias -> String.equal (lowercase alias) (lowercase target))
                 candidate.aliases)
      in
      match choose_candidate alias_matches with
      | Some _ as id -> id
      | None ->
          scoped
          |> List.filter (fun candidate ->
                 String.equal (lowercase candidate.title) (lowercase target))
          |> choose_candidate)

let resolve_note_target conn raw_target =
  let target = drop_markdown_extension raw_target in
  if unsafe_wikilink_target target then (
    Output.Stderr.warn
      ("wikilink target resolves outside vault and was skipped: " ^ raw_target);
    Ok None)
  else
    match query_note_candidates conn with
  | Error _ as error -> error
  | Ok candidates -> (
      match resolve_from_candidates candidates target with
      | None -> Ok (Some target)
      | Some id -> Ok (Some id))

let note_exists conn note_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "id" note_id ]
      ~cypher:"MATCH (n:Note {id: $id}) RETURN count(n) AS count"
      ~decode:Db.Decode.(int "count")
      ()
  in
  Db.Connection.query conn query |> db "read Note existence"
  |> Result.map (function [ count ] -> count > 0L | _ -> false)

let ensure_note_target conn target =
  match note_exists conn target with
  | Error _ as error -> error
  | Ok true -> Ok ()
  | Ok false ->
      exec "create ghost Note"
        ~params:[ Db.Param.string "target" target ]
        conn
        "CREATE (:Note {id: $target, title: $target, relative_path: '', filename: '', content_hash: '', state: 'unresolved'})"

let create_link conn ~note_id ~label link =
  match resolve_note_target conn link.Ast.target with
  | Error _ as error -> error
  | Ok None -> Ok ()
  | Ok (Some target) -> (
      match ensure_note_target conn target with
  | Error _ as error -> error
  | Ok () ->
      let operation = "create " ^ label in
      exec operation
        ~params:[ Db.Param.string "source" note_id; Db.Param.string "target" target ]
        conn
        ("MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE (n)-[:"
        ^ label ^ "]->(t)"))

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

let create_section_link conn ~note_id link =
  match link.Ast.heading with
  | None -> Ok ()
  | Some heading -> (
	      match resolve_note_target conn link.target with
	      | Error _ as error -> error
	      | Ok None -> Ok ()
	      | Ok (Some target_note) -> (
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
	                "MATCH (n:Note {id: $source}), (s:Section {id: $section_id}) MERGE (n)-[:LinksToSection]->(s)"))

let create_block_link conn ~note_id link =
  match link.Ast.block with
  | None -> Ok ()
  | Some block_id -> (
	      match resolve_note_target conn link.target with
	      | Error _ as error -> error
	      | Ok None -> Ok ()
	      | Ok (Some target_note) ->
	      exec "create LinksToBlock"
        ~params:
          [
            Db.Param.string "source" note_id;
            Db.Param.string "target_note" target_note;
            Db.Param.string "block_id" block_id;
          ]
        conn
        "MATCH (n:Note {id: $source}), (b:Block {note_id: $target_note, block_id: $block_id}) MERGE (n)-[:LinksToBlock]->(b)")

let cleanup_note conn ~note_id =
  let statements =
    [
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

let index_file_sync conn ~vault_root ~path =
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
		          let collected = List.fold_left collect_block empty_collected document.blocks in
		          let inline_fields = inline_field_values collected.inline_fields in
		          let sections = build_sections ~note_id ~source document.blocks in
	          Db.Connection.transaction conn (fun conn ->
	                  let hash = Digest.string source |> Digest.to_hex in
	                  let mtime_ms = file_mtime_ms path in
	                  let steps =
	                    match mtime_ms with
	                    | Error error -> [ (fun () -> Error error) ]
	                    | Ok mtime_ms ->
		                [
		                  (fun () -> cleanup_note conn ~note_id);
		                  (fun () ->
		                    create_note conn ~id:note_id ~title ~relative
		                      ~filename:(Filename.basename path) ~hash ~mtime_ms
		                      ~aliases ~state:"indexed");
		                  (fun () -> update_note_created conn ~id:note_id ~created);
		                  (fun () ->
		                    update_note_json conn ~id:note_id ~frontmatter
		                      ~inline_fields);
		                ]
	                  in
	                  let run_result =
                    List.fold_left
                      (fun result step ->
                        match result with Error _ as error -> error | Ok () -> step ())
	                      (Ok ()) steps
	                  in
	                  let run_result =
	                    List.fold_left
	                      (fun result section ->
	                        match result with
	                        | Error _ as error -> error
	                        | Ok () -> create_section conn ~note_id section)
	                      run_result sections
	                  in
	                  let run_result =
	                    List.fold_left
	                      (fun result section ->
	                        match result with
	                        | Error _ as error -> error
	                        | Ok () -> create_has_section conn ~note_id ~section_id:section.section_id)
	                      run_result sections
	                  in
	                  let run_result =
	                    List.fold_left
	                      (fun result section ->
	                        match (result, section.parent_id) with
	                        | Error _ as error, _ -> error
	                        | Ok (), None -> Ok ()
	                        | Ok (), Some parent_id ->
	                            create_parent_section conn ~child_id:section.section_id
	                              ~parent_id)
	                      run_result sections
	                  in
	                  let run_result =
	                    List.fold_left
	                      (fun result block ->
	                        match result with
	                        | Error _ as error -> error
	                        | Ok () -> create_block conn ~note_id ~source block)
	                      run_result collected.block_ids
	                  in
	                  let run_result =
	                    List.fold_left
	                      (fun result (block_id, _) ->
	                        match result with
	                        | Error _ as error -> error
	                        | Ok () ->
	                            create_has_block conn ~note_id
	                              ~block_id:(note_id ^ "^" ^ block_id))
	                      run_result collected.block_ids
	                  in
	                  let run_result =
	                    List.fold_left
	                      (fun result tag ->
                        match result with
                        | Error _ as error -> error
                        | Ok () -> create_tag conn ~note_id tag)
                      run_result (uniq collected.tags)
                  in
                  let run_result =
                    List.fold_left
	                      (fun result link ->
	                        match result with
	                        | Error _ as error -> error
	                        | Ok () -> (
	                            match create_link conn ~note_id ~label:"LinksTo" link with
	                            | Error _ as error -> error
	                            | Ok () -> (
	                                match create_section_link conn ~note_id link with
	                                | Error _ as error -> error
	                                | Ok () -> create_block_link conn ~note_id link))
)
	                      run_result collected.links
	                  in
	                  let run_result =
                    List.fold_left
                      (fun result link ->
                        match result with
                        | Error _ as error -> error
                        | Ok () -> create_link conn ~note_id ~label:"Embeds" link)
                      run_result collected.embeds
                  in
	                  match run_result with
	                  | Ok () -> Ok ()
	                  | Error (Db_error { operation; cause }) ->
	                      Error
	                        (Eta_ladybug.Invalid_value
	                           (Format.asprintf "%s: %a" operation Eta_ladybug.pp_error
	                              cause))
	                  | Error error ->
	                      Error
	                        (Eta_ladybug.Invalid_value
	                           (Format.asprintf "index file: %a" pp_error error)))
          |> db "index file transaction")

let index_file conn ~vault_root ~path =
  Eta.Effect.sync (fun () -> index_file_sync conn ~vault_root ~path)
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
  let summary =
    List.fold_left
    (fun result path ->
      let summary =
        match result with
        | Ok summary -> summary
        | Error _ -> { files_scanned = 0; files_indexed = 0; files_skipped = 0; files_failed = 0 }
      in
      let summary = { summary with files_scanned = summary.files_scanned + 1 } in
      let should_index =
        if force then Ok true else fresh conn ~vault_root:vault.root path |> Result.map not
      in
      match should_index with
      | Error error ->
          Output.Stderr.error
            (Format.asprintf "index failed for %s: %a" path pp_error error);
          Ok { summary with files_failed = summary.files_failed + 1 }
      | Ok false -> Ok { summary with files_skipped = summary.files_skipped + 1 }
      | Ok true -> (
          match index_file_sync conn ~vault_root:vault.root ~path with
          | Ok () -> Ok { summary with files_indexed = summary.files_indexed + 1 }
          | Error error ->
              Output.Stderr.error
                (Format.asprintf "index failed for %s: %a" path pp_error error);
              Ok { summary with files_failed = summary.files_failed + 1 }))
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
        "MATCH (s:Section)<-[:HasSection]-(n:Note) RETURN s.id, s.note_id, s.text, s.embedding_model_id, s.embedding_config_hash, s.level + 0 AS level, s.heading, s.byte_start, n.title"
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

let batches size items =
  if size <= 0 then invalid_arg "Indexer.embed_pending: batch_size must be positive";
  let rec take n acc = function
    | [] -> (List.rev acc, [])
    | rest when n = 0 -> (List.rev acc, rest)
    | item :: rest -> take (n - 1) (item :: acc) rest
  in
  let rec loop acc = function
    | [] -> List.rev acc
    | items ->
        let batch, rest = take size [] items in
        loop (batch :: acc) rest
  in
  loop [] items

let vector_literal vector =
  let item value =
    if Float.is_finite value then
      let text = Printf.sprintf "%.17g" value in
      if
        String.contains text '.' || String.contains text 'e'
        || String.contains text 'E'
      then Ok text
      else Ok (text ^ ".0")
    else Error (Embedding_error "embedding vector contains non-finite float")
  in
  let rec loop acc = function
    | [] -> Ok ("[" ^ String.concat ", " (List.rev acc) ^ "]")
    | value :: rest -> (
        match item value with
        | Ok value -> loop (value :: acc) rest
        | Error _ as error -> error)
  in
  loop [] vector

let update_embedding conn provider section vector =
  if List.length vector <> provider.dimensions then
    Error
      (Embedding_error
         (Printf.sprintf
            "embedding dimension mismatch for %s: got %d, expected %d"
            section.section_id (List.length vector) provider.dimensions))
  else
    match vector_literal vector with
    | Error _ as error -> error
    | Ok embedding ->
	    exec "update Section embedding"
	      ~params:
	        [
	          Db.Param.string "id" section.section_id;
	          Db.Param.string "model_id" provider.model_id;
	          Db.Param.string "config_hash" provider.config_hash;
	        ]
	      conn
	      ("MATCH (s:Section {id: $id}) SET s.embedding = " ^ embedding
	     ^ ", s.embedding_model_id = $model_id, s.embedding_config_hash = $config_hash")

let apply_embeddings conn provider sections vectors =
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
		           ignore
		             (exec "drop Section vector index" conn
		                "CALL DROP_VECTOR_INDEX('Section', 'hnsw_section_embedding')");
		           loop
		             {
      sections_scanned = 0;
      sections_embedded = 0;
      sections_skipped = 0;
      sections_failed = 0;
    }
    sections vectors

let drop_vector_index conn =
  exec "drop Section vector index" conn
    "CALL DROP_VECTOR_INDEX('Section', 'hnsw_section_embedding')"

let create_vector_index conn =
  exec "create Section vector index" conn Schema.vector_index.create_call

let merge_embedding_summary left right =
  {
    sections_scanned = left.sections_scanned + right.sections_scanned;
    sections_embedded = left.sections_embedded + right.sections_embedded;
    sections_skipped = left.sections_skipped + right.sections_skipped;
    sections_failed = left.sections_failed + right.sections_failed;
  }

let embedding_concurrency = 4

let rec take n acc = function
  | [] -> (List.rev acc, [])
  | rest when n = 0 -> (List.rev acc, rest)
  | item :: rest -> take (n - 1) (item :: acc) rest

let rec par_all = function
  | [] -> Eta.Effect.pure []
  | effect :: rest ->
      Eta.Effect.par effect (par_all rest)
      |> Eta.Effect.map (fun (value, values) -> value :: values)

let result_sync f =
  Eta.Effect.sync f |> Eta.Effect.bind Eta.Effect.from_result

let embed_pending conn provider ?(batch_size = 16) () =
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
	         let fetch batch =
	           let payloads =
	             List.map
	               (fun section -> truncate_payload section.section_id section.section_payload)
	               batch
	           in
	           provider.embed payloads |> map (fun vectors -> (batch, vectors))
	         in
	         let apply fetched =
	           let rec loop summary = function
	             | [] -> pure summary
	             | (batch, vectors) :: rest ->
	                 result_sync (fun () ->
	                     apply_embeddings conn provider batch vectors)
	                 |> bind (fun batch_summary ->
	                        loop (merge_embedding_summary summary batch_summary)
	                          rest)
	           in
	           loop
	             {
	               sections_scanned = 0;
	               sections_embedded = 0;
	               sections_skipped = 0;
	               sections_failed = 0;
	             }
	             fetched
	           |> finally (result_sync (fun () -> create_vector_index conn))
	         in
	         let rec run summary batches =
	           match take embedding_concurrency [] batches with
	           | [], [] -> pure summary
	           | window, rest ->
	               par_all (List.map fetch window)
	               |> bind apply
	               |> bind (fun window_summary ->
	                      run (merge_embedding_summary summary window_summary) rest)
	         in
	         match pending with
	         | [] -> pure initial
	         | _ -> run initial (batches batch_size pending))

let ai_error_to_string = function
  | Eta_ai.Eta_http_error _ -> "http error"
  | Provider_error { provider; status; code; message; _ } ->
      Printf.sprintf "%s provider error%s%s: %s" provider
        (match status with None -> "" | Some status -> " status " ^ string_of_int status)
        (match code with None -> "" | Some code -> " code " ^ code)
        message
  | Decode_error { provider; message; _ } ->
      Printf.sprintf "%s decode error: %s" provider message
  | Invalid_tool { name; message } ->
      Printf.sprintf "invalid tool %s: %s" name message
  | Unsupported { provider; feature } ->
      Printf.sprintf "%s does not support %s" provider feature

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
          {
            Eta_ai.embedding_model = model_id;
            embedding_input = Embedding_texts payloads;
            encoding_format = Some "float";
            dimensions = Some dimensions;
            user = None;
          }
        in
        Eta_ai_openrouter.Embeddings.run_with_routing client ~api_key
          ~input_type:"search_document" request
        |> Eta.Effect.map_error (fun error ->
               Embedding_error (ai_error_to_string error))
        |> Eta.Effect.timeout_as (Eta.Duration.seconds 120)
             ~on_timeout:
               (Embedding_error
                  "embedding provider timed out after 120 seconds")
        |> Eta.Effect.bind (fun response ->
               Eta.Effect.from_result (vectors_of_response response)));
  }
