type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Duplicate_note_id of {
      id : string;
      existing_path : string;
      new_path : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

type note = {
  id : string;
  kind : string;
  title : string;
  path : string;
  filename : string;
  content_hash : string;
  mtime_ms : int64;
  aliases : string list;
  created : string option;
  frontmatter : string;
  inline_fields : string;
}

type note_scalar_value =
  | Scalar_string of string option
  | Scalar_number of float option
  | Scalar_bool of bool option

type note_scalar = {
  column : string;
  value : note_scalar_value;
}

type note_field = {
  id : string;
  key : string;
  path : string;
  ordinal : int64;
  value_type : string;
  string_value : string option;
  number_value : float option;
  bool_value : bool option;
  json_value : string;
}

type note_relation = {
  field : string;
  path : string;
  relation : string;
  field_id : string;
  ordinal : int64;
  target : string;
}

type t = {
  note : note;
  source : string;
  sections : Indexer_sections.indexed_section list;
  fields : note_field list;
  scalars : note_scalar list;
  relations : note_relation list;
  relation_names : string list;
  block_ids : (string * Position.t) list;
  inline_tags : string list;
  frontmatter_tags : string list;
  ghost_ids : string list;
  promotion_ghost_ids : string list;
  link_targets : string list;
  embed_targets : string list;
  links_with_target : (Ast.wikilink * string) list;
  embeds_with_target : (Ast.wikilink * string) list;
}

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let exec operation ?params conn statement =
  Db.Connection.exec ?params conn statement |> db operation

let substring source start stop = String.sub source start (max 0 (stop - start))

let canonical text = text |> Unicode_string.normalize |> Unicode_string.lowercase

let uniq strings =
  List.fold_left
    (fun acc value -> if List.exists (String.equal value) acc then acc else value :: acc)
    [] strings
  |> List.rev

let timestamp_of_mtime_ms = Indexer_freshness.timestamp_of_mtime_ms

let to_ladybug_error = function
  | Db_error { operation; cause } ->
      Eta_ladybug.Invalid_value
        (Format.asprintf "%s: %a" operation Eta_ladybug.pp_error cause)
  | Duplicate_note_id { id; existing_path; new_path } ->
      Eta_ladybug.Invalid_value
        (Printf.sprintf
           "duplicate note id %S: already used by %S, cannot index %S; fix frontmatter id or delete/recreate the workspace"
           id existing_path new_path)
  | Duplicate_block_id { note_id; block_id } ->
      Eta_ladybug.Invalid_value
        (Printf.sprintf
           "duplicate block id %S in note %S; make block ids unique before indexing"
           block_id note_id)

let existing_note_path conn id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "id" id ]
      ~cypher:"MATCH (n:Note {id: $id}) RETURN n.path"
      ~decode:Db.Decode.(string "n.path")
      ()
  in
  Db.Connection.query conn query |> db "check duplicate Note id"

let create_note conn (note : note) ~state =
  match existing_note_path conn note.id with
  | Error _ as error -> error
  | Ok (existing :: _) when existing <> "" && not (String.equal existing note.path) ->
      Error
        (Duplicate_note_id
           { id = note.id; existing_path = existing; new_path = note.path })
  | Ok _ ->
      let alias_params, alias_set =
        match note.aliases with
        | [] -> ([], "n.aliases = NULL")
        | aliases ->
            ( [ Db.Param.list "aliases" (List.map (fun a -> Db.Value.String a) aliases) ],
              "n.aliases = $aliases" )
      in
      exec "create Note"
        ~params:
          ([
            Db.Param.string "id" note.id;
            Db.Param.string "kind" note.kind;
            Db.Param.string "title" note.title;
            Db.Param.string "path" note.path;
            Db.Param.string "filename" note.filename;
            Db.Param.string "zk_id" note.id;
            Db.Param.string "content_hash" note.content_hash;
            Db.Param.int "mtime_ms" note.mtime_ms;
            Db.Param.string "modified" (timestamp_of_mtime_ms note.mtime_ms);
            Db.Param.string "state" state;
          ]
          @ alias_params)
        conn
        ("MERGE (n:Note {id: $id}) SET n.kind = $kind, n.title = $title, n.path = $path, n.filename = $filename, n.zk_id = $zk_id, n.content_hash = $content_hash, n.mtime_ms = $mtime_ms, n.modified = CAST($modified, \"TIMESTAMP\"), "
        ^ alias_set ^ ", n.state = $state")

let update_note_created conn (note : note) =
  match note.created with
  | None ->
      exec "clear Note created"
        ~params:[ Db.Param.string "id" note.id ]
        conn "MATCH (n:Note {id: $id}) SET n.created = NULL"
  | Some created ->
      exec "set Note created"
        ~params:[ Db.Param.string "id" note.id; Db.Param.string "created" created ]
        conn
        "MATCH (n:Note {id: $id}) SET n.created = CAST($created, \"TIMESTAMP\")"

let update_note_json conn (note : note) =
  (* LadybugDB has no JSON Param variant, so frontmatter and inline_fields are
     serialised once with Output.Json and CAST at this Cypher boundary. *)
  exec "set Note JSON"
    ~params:
      [
        Db.Param.string "id" note.id;
        Db.Param.string "frontmatter" note.frontmatter;
        Db.Param.string "inline_fields" note.inline_fields;
      ]
    conn
    "MATCH (n:Note {id: $id}) SET n.frontmatter = CAST($frontmatter, \"JSON\"), n.inline_fields = CAST($inline_fields, \"JSON\")"

let nullable_string = function
  | None -> Db.Value.Null
  | Some value -> Db.Value.String value

let nullable_float = function
  | None -> Db.Value.Null
  | Some value -> Db.Value.Float value

let nullable_bool = function
  | None -> Db.Value.Null
  | Some value -> Db.Value.Bool value

let nullable_string_param name = function
  | None -> Db.Param.null name
  | Some value -> Db.Param.string name value

let nullable_float_param name = function
  | None -> Db.Param.null name
  | Some value -> Db.Param.float name value

let nullable_bool_param name = function
  | None -> Db.Param.null name
  | Some value -> Db.Param.bool name value

let update_note_scalars conn ~note_id scalars =
  match scalars with
  | [] -> Ok ()
  | _ ->
      let assignments, params =
        scalars
        |> List.mapi (fun index scalar ->
               let param = Printf.sprintf "scalar_%d" index in
               let param_value =
                 match scalar.value with
                 | Scalar_string value -> nullable_string_param param value
                 | Scalar_number value -> nullable_float_param param value
                 | Scalar_bool value -> nullable_bool_param param value
               in
               ("n." ^ scalar.column ^ " = $" ^ param, param_value))
        |> List.split
      in
      exec "set Note scalar fields"
        ~params:(Db.Param.string "id" note_id :: params)
        conn
        ("MATCH (n:Note {id: $id}) SET " ^ String.concat ", " assignments)

let create_fields conn ~note_id fields =
  List.fold_left
    (fun result field ->
      Result.bind result (fun () ->
          exec "create NoteField"
            ~params:
              [
                Db.Param.string "id" field.id;
                Db.Param.string "note_id" note_id;
                Db.Param.string "key" field.key;
                Db.Param.string "path" field.path;
                Db.Param.int "ordinal" field.ordinal;
                Db.Param.string "value_type" field.value_type;
                nullable_string_param "string_value" field.string_value;
                nullable_float_param "number_value" field.number_value;
                nullable_bool_param "bool_value" field.bool_value;
                Db.Param.string "json_value" field.json_value;
              ]
            conn
            "MERGE (f:NoteField {id: $id}) SET f.note_id = $note_id, f.key = $key, f.path = $path, f.ordinal = $ordinal, f.value_type = $value_type, f.string_value = $string_value, f.number_value = $number_value, f.bool_value = $bool_value, f.json_value = CAST($json_value, \"JSON\")"))
    (Ok ()) fields

let create_has_fields conn ~note_id fields =
  List.fold_left
    (fun result field ->
      Result.bind result (fun () ->
          exec "create HasField"
            ~params:
              [
                Db.Param.string "note_id" note_id;
                Db.Param.string "field_id" field.id;
              ]
            conn
            "MATCH (n:Note {id: $note_id}), (f:NoteField {id: $field_id}) MERGE (n)-[:HasField]->(f)"))
    (Ok ()) fields

let create_relations conn ~note_id relations =
  List.fold_left
    (fun result relation ->
      Result.bind result (fun () ->
          exec ("create " ^ relation.relation ^ " relation")
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "target" relation.target;
                Db.Param.string "field" relation.field;
                Db.Param.string "path" relation.path;
                Db.Param.string "field_id" relation.field_id;
                Db.Param.int "ordinal" relation.ordinal;
              ]
            conn
            ("MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE (n)-[r:"
            ^ relation.relation
            ^ " {source: 'frontmatter', field: $field, path: $path, field_id: $field_id, ordinal: $ordinal}]->(t)")))
    (Ok ()) relations

let create_sections conn ~note_id sections =
  let rows =
    List.map (fun s ->
      [
        ("id", Db.Value.String s.Indexer_sections.section_id);
        ("note_id", Db.Value.String note_id);
        ("level", Db.Value.Int (Int64.of_int s.level));
        ("heading", Db.Value.String s.heading);
        ("heading_fold", Db.Value.String (canonical s.heading));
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
    "UNWIND $rows AS r MERGE (s:Section {id: r.id}) SET s.note_id = r.note_id, s.level = r.level, s.heading = r.heading, s.heading_fold = r.heading_fold, s.heading_id = r.heading_id, s.byte_start = r.byte_start, s.byte_end = r.byte_end, s.content_hash = r.content_hash, s.text = r.text"

let create_has_sections conn ~note_id sections =
  List.fold_left
    (fun result s ->
      Result.bind result (fun () ->
          exec "create HasSection"
            ~params:
              [
                Db.Param.string "note_id" note_id;
                Db.Param.string "section_id" s.Indexer_sections.section_id;
              ]
            conn
            "MATCH (n:Note {id: $note_id}), (s:Section {id: $section_id}) MERGE (n)-[:HasSection]->(s)"))
    (Ok ()) sections

let create_parent_sections conn sections =
  List.fold_left
    (fun result s ->
      Result.bind result (fun () ->
          match s.Indexer_sections.parent_id with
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

let create_blocks conn ~note_id ~source block_ids =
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

let create_has_blocks conn ~note_id block_ids =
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

let create_tags conn ~note_id ~source tags =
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

let first_section_id conn ~target_note ~heading =
  let query =
    Db.Query.raw
      ~params:
        [
          Db.Param.string "target_note" target_note;
          Db.Param.string "heading_fold" (canonical heading);
        ]
      ~cypher:
        "MATCH (s:Section {note_id: $target_note, heading_fold: $heading_fold}) RETURN s.id ORDER BY s.byte_start LIMIT 1"
      ~decode:Db.Decode.(string "s.id")
      ()
  in
  Db.Connection.query conn query |> db "resolve Section target"
  |> Result.map (function [ id ] -> Some id | [] -> None | _ -> None)

let incoming_section_links conn ~target_note =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "target_note" target_note ]
      ~cypher:
        "MATCH (source:Note)-[:LinksToSection]->(s:Section {note_id: $target_note}) RETURN source.id, s.heading ORDER BY source.id, s.byte_start"
      ~decode:Db.Decode.(tuple2 (string "source.id") (string "s.heading"))
      ()
  in
  Db.Connection.query conn query |> db "read incoming Section fragment links"

let incoming_block_links conn ~target_note =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "target_note" target_note ]
      ~cypher:
        "MATCH (source:Note)-[:LinksToBlock]->(b:Block {note_id: $target_note}) RETURN source.id, b.block_id ORDER BY source.id, b.byte_start"
      ~decode:Db.Decode.(tuple2 (string "source.id") (string "b.block_id"))
      ()
  in
  Db.Connection.query conn query |> db "read incoming Block fragment links"

(* Capture note-level incoming links/embeds targeting whatever note currently
   occupies [path]. Keyed on the absolute source path (not note id) so that when
   a file's canonical id changes, the edges pointing at the old id are recovered
   and can be redirected to the new id after it is recreated. Sources at the
   same path are excluded: a file's own self-links belong to the outgoing path,
   not this incoming redirect. *)
let old_note_id conn ~path ~note_id =
  let query =
    Db.Query.raw
      ~params:
        [ Db.Param.string "path" path; Db.Param.string "note_id" note_id ]
      ~cypher:
        "MATCH (n:Note {path: $path, state: 'indexed'}) WHERE n.id <> $note_id RETURN n.id LIMIT 1"
      ~decode:Db.Decode.(string "n.id")
      ()
  in
  Db.Connection.query conn query
  |> db "read old Note id for source path"
  |> Result.map (function [ id ] -> Some id | _ -> None)

let incoming_note_links conn ~path ~label =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "path" path ]
      ~cypher:
        (Printf.sprintf
           "MATCH (source:Note {state: 'indexed'})-[:%s]->(t:Note \
            {path: $path, state: 'indexed'}) WHERE source.path <> $path \
            RETURN source.id"
           label)
      ~decode:Db.Decode.(string "source.id")
      ()
  in
  Db.Connection.query conn query |> db "read incoming Note links for source path"

let recreate_incoming_section_links conn ~target_note links =
  List.fold_left
    (fun result (source, heading) ->
      Result.bind result (fun () ->
          match first_section_id conn ~target_note ~heading with
          | Error _ as error -> error
          | Ok None -> Ok ()
          | Ok (Some section_id) ->
              exec "recreate incoming LinksToSection"
                ~params:
                  [
                    Db.Param.string "source" source;
                    Db.Param.string "section_id" section_id;
                  ]
                conn
                "MATCH (n:Note {id: $source}), (s:Section {id: $section_id}) MERGE (n)-[:LinksToSection]->(s)"))
    (Ok ()) links

let recreate_incoming_block_links conn ~target_note links =
  List.fold_left
    (fun result (source, block_id) ->
      Result.bind result (fun () ->
          exec "recreate incoming LinksToBlock"
            ~params:
              [
                Db.Param.string "source" source;
                Db.Param.string "target_note" target_note;
                Db.Param.string "block_id" block_id;
              ]
            conn
            "MATCH (n:Note {id: $source}), (b:Block {note_id: $target_note, block_id: $block_id}) MERGE (n)-[:LinksToBlock]->(b)"))
    (Ok ()) links

let recreate_incoming_note_links conn ~note_id ~label sources =
  List.fold_left
    (fun result source ->
      Result.bind result (fun () ->
          exec (Printf.sprintf "recreate incoming %s" label)
            ~params:
              [
                Db.Param.string "source" source;
                Db.Param.string "target" note_id;
              ]
            conn
            (Printf.sprintf
               "MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE \
                (n)-[:%s]->(t)"
               label)))
    (Ok ()) sources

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

let resolve_incoming_fragment_links conn ~note_id =
  let query_incoming label =
    Db.Query.raw
      ~params:[ Db.Param.string "note_id" note_id ]
      ~cypher:
        (Printf.sprintf
           "MATCH (source:Note)-[r:%s]->(t:Note {id: $note_id}) WHERE r.heading IS NOT NULL AND r.heading <> '' RETURN source.id, r.heading ORDER BY source.id"
           label)
      ~decode:Db.Decode.(tuple2 (string "source.id") (string "r.heading"))
      ()
  in
  let query_incoming_blocks label =
    Db.Query.raw
      ~params:[ Db.Param.string "note_id" note_id ]
      ~cypher:
        (Printf.sprintf
           "MATCH (source:Note)-[r:%s]->(t:Note {id: $note_id}) WHERE r.block_id IS NOT NULL AND r.block_id <> '' RETURN source.id, r.block_id ORDER BY source.id"
           label)
      ~decode:Db.Decode.(tuple2 (string "source.id") (string "r.block_id"))
      ()
  in
  let ( let* ) = Result.bind in
  let resolve_sections label =
    let* links =
      Db.Connection.query conn (query_incoming label)
      |> db ("read incoming " ^ label ^ " section fragments")
    in
    List.fold_left
      (fun result (source, headings) ->
        Result.bind result (fun () ->
            let headings =
              if headings = "" then [] else String.split_on_char '\x1f' headings
            in
            List.fold_left
              (fun result heading ->
                Result.bind result (fun () ->
                    match first_section_id conn ~target_note:note_id ~heading with
                    | Error _ as error -> error
                    | Ok None -> Ok ()
                    | Ok (Some section_id) ->
                        exec ("create " ^ label ^ " section fragment")
                          ~params:
                            [
                              Db.Param.string "source" source;
                              Db.Param.string "section_id" section_id;
                            ]
                          conn
                          "MATCH (n:Note {id: $source}), (s:Section {id: $section_id}) MERGE (n)-[:LinksToSection]->(s)"))
              (Ok ()) headings))
      (Ok ()) links
  in
  let resolve_blocks label =
    let* links =
      Db.Connection.query conn (query_incoming_blocks label)
      |> db ("read incoming " ^ label ^ " block fragments")
    in
    List.fold_left
      (fun result (source, block_ids) ->
        Result.bind result (fun () ->
            let block_ids =
              if block_ids = "" then [] else String.split_on_char '\x1f' block_ids
            in
            List.fold_left
              (fun result block_id ->
                Result.bind result (fun () ->
                    exec ("create " ^ label ^ " block fragment")
                      ~params:
                        [
                          Db.Param.string "source" source;
                          Db.Param.string "target_note" note_id;
                          Db.Param.string "block_id" block_id;
                        ]
                      conn
                      "MATCH (n:Note {id: $source}), (b:Block {note_id: $target_note, block_id: $block_id}) MERGE (n)-[:LinksToBlock]->(b)"))
              (Ok ()) block_ids))
      (Ok ()) links
  in
  let* () = resolve_sections "LinksTo" in
  let* () = resolve_blocks "LinksTo" in
  let* () = resolve_sections "Embeds" in
  let* () = resolve_blocks "Embeds" in
  Ok ()

let create_ghost_notes conn targets =
  let targets = targets |> List.filter (fun id -> id <> "") |> uniq in
  if targets = [] then Ok ()
  else
    let ids_param =
      Db.Param.list "ids" (List.map (fun id -> Db.Value.String id) targets)
    in
    let existing =
      Db.Connection.query conn
        (Db.Query.raw
           ~params:[ ids_param ]
           ~cypher:"MATCH (n:Note) WHERE list_contains($ids, n.id) RETURN n.id"
           ~decode:Db.Decode.(string "n.id")
           ())
      |> db "read existing ghost Note ids"
    in
    match existing with
    | Error _ as error -> error
    | Ok existing ->
        let missing =
          List.filter
            (fun target -> not (List.exists (String.equal target) existing))
            targets
        in
        let rows =
          List.map (fun target -> [ ("id", Db.Value.String target) ]) missing
        in
        if rows = [] then Ok ()
        else
          exec "bulk create ghost Notes"
            ~params:[ Db.Param.rows "rows" rows ]
            conn
            "UNWIND $rows AS r CREATE (n:Note {id: r.id}) SET n.kind = '', n.title = r.id, n.path = '', n.filename = '', n.content_hash = '', n.state = 'unresolved'"

(* Multiple fragment links to the same target (e.g. [[t#A]] [[t#B]]) must not
   overwrite each other. We encode the collected heading and block_id values
   for a source-target pair as NUL-delimited strings on the single note-level
   LinksTo/Embeds relationship; resolve_incoming_fragment_links splits them. *)
let group_links_for_note_level pairs =
  let tbl = Hashtbl.create (List.length pairs) in
  List.iter
    (fun (link, target) ->
      let headings, block_ids =
        Hashtbl.find_opt tbl target |> Option.value ~default:([], [])
      in
      let headings =
        match link.Ast.heading with Some h -> h :: headings | None -> headings
      in
      let block_ids =
        match link.Ast.block with Some b -> b :: block_ids | None -> block_ids
      in
      Hashtbl.replace tbl target (headings, block_ids))
    pairs;
  Hashtbl.to_seq tbl
  |> List.of_seq
  |> List.map (fun (target, (headings, block_ids)) ->
         let encode items =
           match List.rev items with [] -> "" | items -> String.concat "\x1f" items
         in
         let heading = encode headings in
         let block_id = encode block_ids in
         ( {
             Ast.target;
             Ast.heading = (if heading = "" then None else Some heading);
             Ast.block = (if block_id = "" then None else Some block_id);
             Ast.alias = None;
           },
           target ))

let create_links conn ~note_id ~label pairs =
  List.fold_left
    (fun result (link, target) ->
      Result.bind result (fun () ->
          let heading = Option.value link.Ast.heading ~default:"" in
          let block_id = Option.value link.Ast.block ~default:"" in
          exec ("create " ^ label)
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "target" target;
                Db.Param.string "heading" heading;
                Db.Param.string "block_id" block_id;
              ]
            conn
            ("MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE (n)-[r:" ^ label
           ^ "]->(t) SET r.heading = $heading, r.block_id = $block_id")))
    (Ok ()) pairs

let promote_ghost_relation conn ~params relation =
  exec ("promote ghost " ^ relation)
    ~params conn
    ("MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:"
    ^ relation
    ^ "]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[new_r:"
    ^ relation
    ^ "]->(target) SET new_r.source = r.source, new_r.field = r.field, new_r.path = r.path, new_r.field_id = r.field_id, new_r.ordinal = r.ordinal DELETE r")

let promote_ghost_notes conn ~relation_names ~note_id ghost_ids =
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
        "MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:LinksTo]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[new_r:LinksTo]->(target) SET new_r.heading = r.heading, new_r.block_id = r.block_id DELETE r"
    in
    let* () =
      exec "promote ghost Embeds"
        ~params conn
        "MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:Embeds]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[new_r:Embeds]->(target) SET new_r.heading = r.heading, new_r.block_id = r.block_id DELETE r"
    in
    let* () =
      List.fold_left
        (fun result relation ->
          Result.bind result (fun () ->
              promote_ghost_relation conn ~params relation))
        (Ok ()) relation_names
    in
    exec "delete promoted ghost Notes"
      ~params conn
      "MATCH (ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) DETACH DELETE ghost"

let cleanup_note conn ~relation_names ~note_id =
  let relation_statements =
    List.map
      (fun relation ->
        ( "cleanup " ^ relation ^ " outgoing",
          "MATCH (n:Note {id: $note_id})-[r:" ^ relation ^ "]->(:Note) DELETE r"
        ))
      relation_names
  in
  let statements =
    [
      ("cleanup Note Tagged", "MATCH (n:Note {id: $note_id})-[r:Tagged]->(:Tag) DELETE r");
      ("cleanup Note HasField", "MATCH (n:Note {id: $note_id})-[r:HasField]->(:NoteField) DELETE r");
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
      ("cleanup NoteFields", "MATCH (f:NoteField {note_id: $note_id}) DELETE f");
    ]
    @ relation_statements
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

let delete_indexed_notes_for_path_except conn ~relation_names ~path ~note_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "path" path; Db.Param.string "note_id" note_id ]
      ~cypher:
        "MATCH (n:Note {path: $path, state: 'indexed'}) WHERE n.id <> $note_id RETURN n.id"
      ~decode:Db.Decode.(string "n.id")
      ()
  in
  match Db.Connection.query conn query |> db "read stale Note ids for source path" with
  | Error _ as error -> error
  | Ok ids ->
      List.fold_left
        (fun result id ->
          Result.bind result (fun () ->
              let ( let* ) = Result.bind in
              let* () = cleanup_note conn ~relation_names ~note_id:id in
              exec "delete stale Note for source path"
                ~params:[ Db.Param.string "note_id" id ]
                conn "MATCH (n:Note {id: $note_id}) DETACH DELETE n"))
        (Ok ()) ids

let delete_indexed_note conn ~relation_names ~note_id =
  let ( let* ) = Result.bind in
  let* () = cleanup_note conn ~relation_names ~note_id in
  exec "delete stale Note"
    ~params:[ Db.Param.string "note_id" note_id ]
    conn "MATCH (n:Note {id: $note_id}) DETACH DELETE n"

let indexed_note_paths conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (n:Note {state: 'indexed'}) RETURN n.id, n.path"
      ~decode:Db.Decode.(tuple2 (string "n.id") (string "n.path"))
      ()
  in
  Db.Connection.query conn query |> db "read indexed Note paths"

let cleanup_deleted_files conn ~relation_names current_paths =
  let current = Hashtbl.create (List.length current_paths) in
  List.iter (fun path -> Hashtbl.replace current path ()) current_paths;
  match indexed_note_paths conn with
  | Error _ as error -> error
  | Ok rows ->
      List.fold_left
        (fun result (id, path) ->
          Result.bind result (fun deleted ->
              if path <> "" && not (Hashtbl.mem current path) then
                delete_indexed_note conn ~relation_names ~note_id:id
                |> Result.map (fun () -> deleted + 1)
              else Ok deleted))
        (Ok 0) rows

let dependent_source_paths conn ~relation_names ~target_paths =
  if target_paths = [] then Ok []
  else
    let params =
      [
        Db.Param.list "target_paths"
          (List.map (fun p -> Db.Value.String p) target_paths);
      ]
    in
    let note_rel_query label =
      Db.Query.raw
        ~params
        ~cypher:
          (Printf.sprintf
             "MATCH (source:Note {state: 'indexed'})-[:%s]->(target:Note {state: 'indexed'}) WHERE target.path IN $target_paths RETURN source.path"
             label)
        ~decode:Db.Decode.(string "source.path")
        ()
    in
    let section_query rel_kind =
      Db.Query.raw
        ~params
        ~cypher:
          (Printf.sprintf
             "MATCH (source:Note {state: 'indexed'})-[:%s]->(s:Section)<-[:HasSection]-(target:Note {state: 'indexed'}) WHERE target.path IN $target_paths RETURN source.path"
             rel_kind)
        ~decode:Db.Decode.(string "source.path")
        ()
    in
    let block_query rel_kind =
      Db.Query.raw
        ~params
        ~cypher:
          (Printf.sprintf
             "MATCH (source:Note {state: 'indexed'})-[:%s]->(b:Block)<-[:HasBlock]-(target:Note {state: 'indexed'}) WHERE target.path IN $target_paths RETURN source.path"
             rel_kind)
        ~decode:Db.Decode.(string "source.path")
        ()
    in
    let ( let* ) = Result.bind in
    let* links_to =
      Db.Connection.query conn (note_rel_query "LinksTo")
      |> db "read dependent LinksTo sources"
    in
    let* embeds =
      Db.Connection.query conn (note_rel_query "Embeds")
      |> db "read dependent Embeds sources"
    in
    let* note_relations =
      List.fold_left
        (fun result relation ->
          Result.bind result (fun acc ->
              Db.Connection.query conn (note_rel_query relation)
              |> db ("read dependent " ^ relation ^ " sources")
              |> Result.map (fun rows -> List.rev_append rows acc)))
        (Ok []) relation_names
    in
    let* section_links =
      Db.Connection.query conn (section_query "LinksToSection")
      |> db "read dependent LinksToSection sources"
    in
    let* block_links =
      Db.Connection.query conn (block_query "LinksToBlock")
      |> db "read dependent LinksToBlock sources"
    in
    Ok (uniq (links_to @ embeds @ note_relations @ section_links @ block_links))

let persist conn input =
  Db.Connection.transaction conn (fun conn ->
      let result =
        let ( let* ) = Result.bind in
        let note = input.note in
        let* incoming_sections = incoming_section_links conn ~target_note:note.id in
        let* incoming_blocks = incoming_block_links conn ~target_note:note.id in
        let* incoming_old_id =
          old_note_id conn ~path:note.path ~note_id:note.id
        in
        let* incoming_sections =
          match incoming_old_id with
          | None -> Ok incoming_sections
          | Some old_id ->
              Result.map
                (fun old_links -> incoming_sections @ old_links)
                (incoming_section_links conn ~target_note:old_id)
        in
        let* incoming_blocks =
          match incoming_old_id with
          | None -> Ok incoming_blocks
          | Some old_id ->
              Result.map
                (fun old_links -> incoming_blocks @ old_links)
                (incoming_block_links conn ~target_note:old_id)
        in
        let* incoming_links =
          incoming_note_links conn ~path:note.path ~label:"LinksTo"
        in
        let* incoming_embeds =
          incoming_note_links conn ~path:note.path ~label:"Embeds"
        in
        let* () =
          delete_indexed_notes_for_path_except conn
            ~relation_names:input.relation_names ~path:note.path ~note_id:note.id
        in
        let* () =
          cleanup_note conn ~relation_names:input.relation_names ~note_id:note.id
        in
        let* () = create_note conn note ~state:"indexed" in
        let* () =
          promote_ghost_notes conn ~relation_names:input.relation_names
            ~note_id:note.id input.promotion_ghost_ids
        in
        let* () = update_note_scalars conn ~note_id:note.id input.scalars in
        let* () = update_note_created conn note in
        let* () = update_note_json conn note in
        let* () = create_fields conn ~note_id:note.id input.fields in
        let* () = create_has_fields conn ~note_id:note.id input.fields in
        let* () = create_sections conn ~note_id:note.id input.sections in
        let* () = create_has_sections conn ~note_id:note.id input.sections in
        let* () = create_parent_sections conn input.sections in
        let* () = create_blocks conn ~note_id:note.id ~source:input.source input.block_ids in
        let* () = create_has_blocks conn ~note_id:note.id input.block_ids in
        let* () =
          recreate_incoming_section_links conn ~target_note:note.id
            incoming_sections
        in
        let* () =
          recreate_incoming_block_links conn ~target_note:note.id incoming_blocks
        in
        let* () =
          recreate_incoming_note_links conn ~note_id:note.id ~label:"LinksTo"
            incoming_links
        in
        let* () =
          recreate_incoming_note_links conn ~note_id:note.id ~label:"Embeds"
            incoming_embeds
        in
        let* () = resolve_incoming_fragment_links conn ~note_id:note.id in
        let* () = create_tags conn ~note_id:note.id ~source:"inline" (uniq input.inline_tags) in
        let* () =
          create_tags conn ~note_id:note.id ~source:"frontmatter"
            (uniq input.frontmatter_tags)
        in
        let* () = create_ghost_notes conn input.ghost_ids in
        let* () = create_relations conn ~note_id:note.id input.relations in
        let* () =
          create_links conn ~note_id:note.id ~label:"LinksTo"
            (group_links_for_note_level input.links_with_target)
        in
        let* () =
          create_links conn ~note_id:note.id ~label:"Embeds"
            (group_links_for_note_level input.embeds_with_target)
        in
        let* () = create_section_and_block_links conn ~note_id:note.id input.links_with_target in
        let* () = create_section_and_block_links conn ~note_id:note.id input.embeds_with_target in
        Ok ()
      in
      Result.map_error to_ladybug_error result)
  |> db "index file transaction"
