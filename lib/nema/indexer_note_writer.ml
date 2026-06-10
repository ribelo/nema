type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Duplicate_note_id of {
      id : string;
      existing_relative : string;
      new_relative : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

type note = {
  id : string;
  kind : string;
  title : string;
  relative_path : string;
  filename : string;
  content_hash : string;
  mtime_ms : int64;
  aliases : string list;
  created : string option;
  frontmatter : string;
  inline_fields : string;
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
  relations : note_relation list;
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
  | Duplicate_note_id { id; existing_relative; new_relative } ->
      Eta_ladybug.Invalid_value
        (Printf.sprintf
           "duplicate note id %S: already used by %S, cannot index %S; fix frontmatter id or delete/recreate the vault"
           id existing_relative new_relative)
  | Duplicate_block_id { note_id; block_id } ->
      Eta_ladybug.Invalid_value
        (Printf.sprintf
           "duplicate block id %S in note %S; make block ids unique before indexing"
           block_id note_id)

let existing_note_relative conn id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "id" id ]
      ~cypher:"MATCH (n:Note {id: $id}) RETURN n.relative_path"
      ~decode:Db.Decode.(string "n.relative_path")
      ()
  in
  Db.Connection.query conn query |> db "check duplicate Note id"

let create_note conn (note : note) ~state =
  match existing_note_relative conn note.id with
  | Error _ as error -> error
  | Ok (existing :: _) when existing <> "" && not (String.equal existing note.relative_path) ->
      Error
        (Duplicate_note_id
           { id = note.id; existing_relative = existing; new_relative = note.relative_path })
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
            Db.Param.string "relative_path" note.relative_path;
            Db.Param.string "filename" note.filename;
            Db.Param.string "zk_id" note.id;
            Db.Param.string "content_hash" note.content_hash;
            Db.Param.int "mtime_ms" note.mtime_ms;
            Db.Param.string "modified" (timestamp_of_mtime_ms note.mtime_ms);
            Db.Param.string "state" state;
          ]
          @ alias_params)
        conn
        ("MERGE (n:Note {id: $id}) SET n.kind = $kind, n.title = $title, n.relative_path = $relative_path, n.filename = $filename, n.zk_id = $zk_id, n.content_hash = $content_hash, n.mtime_ms = $mtime_ms, n.modified = CAST($modified, \"TIMESTAMP\"), "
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
          exec "create NoteRelation"
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "target" relation.target;
                Db.Param.string "field" relation.field;
                Db.Param.string "path" relation.path;
                Db.Param.string "relation" relation.relation;
                Db.Param.string "field_id" relation.field_id;
                Db.Param.int "ordinal" relation.ordinal;
              ]
            conn
            "MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE (n)-[r:NoteRelation {source: 'frontmatter', field: $field, path: $path, relation: $relation, field_id: $field_id, ordinal: $ordinal}]->(t)"))
    (Ok ()) relations

let create_sections conn ~note_id sections =
  let rows =
    List.map (fun s ->
      [
        ("id", Db.Value.String s.Indexer_sections.section_id);
        ("note_id", Db.Value.String note_id);
        ("level", Db.Value.Int (Int64.of_int s.level));
        ("heading", Db.Value.String s.heading);
        ("heading_fold", Db.Value.String (Unicode_string.lowercase s.heading));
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
          Db.Param.string "heading_fold" (Unicode_string.lowercase heading);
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
   occupies [relative]. Keyed on relative_path (not note id) so that when a
   file's canonical id changes, the edges pointing at the old id are recovered
   and can be redirected to the new id after it is recreated. Sources at the
   same relative_path are excluded: a file's own self-links belong to the
   outgoing path, not this incoming redirect. *)
let incoming_note_links conn ~relative ~label =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "relative" relative ]
      ~cypher:
        (Printf.sprintf
           "MATCH (source:Note {state: 'indexed'})-[:%s]->(t:Note \
            {relative_path: $relative, state: 'indexed'}) WHERE \
            source.relative_path <> $relative RETURN source.id"
           label)
      ~decode:Db.Decode.(string "source.id")
      ()
  in
  Db.Connection.query conn query |> db "read incoming Note links for relative path"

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

let create_ghost_notes conn targets =
  let rows = List.map (fun target -> [ ("id", Db.Value.String target) ]) targets in
  if rows = [] then Ok ()
  else
    exec "bulk create ghost Notes"
      ~params:[ Db.Param.rows "rows" rows ]
      conn
      "UNWIND $rows AS r MERGE (n:Note {id: r.id}) SET n.kind = '', n.title = r.id, n.relative_path = '', n.filename = '', n.content_hash = '', n.state = 'unresolved'"

let create_links conn ~note_id ~label target_ids =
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
      ("cleanup Note HasField", "MATCH (n:Note {id: $note_id})-[r:HasField]->(:NoteField) DELETE r");
      ("cleanup NoteRelation outgoing", "MATCH (n:Note {id: $note_id})-[r:NoteRelation]->(:Note) DELETE r");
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
                conn "MATCH (n:Note {id: $note_id}) DETACH DELETE n"))
        (Ok ()) ids

let delete_indexed_note conn ~note_id =
  let ( let* ) = Result.bind in
  let* () = cleanup_note conn ~note_id in
  exec "delete stale Note"
    ~params:[ Db.Param.string "note_id" note_id ]
    conn "MATCH (n:Note {id: $note_id}) DETACH DELETE n"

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

let persist conn input =
  Db.Connection.transaction conn (fun conn ->
      let result =
        let ( let* ) = Result.bind in
        let note = input.note in
        let* incoming_sections = incoming_section_links conn ~target_note:note.id in
        let* incoming_blocks = incoming_block_links conn ~target_note:note.id in
        let* incoming_links =
          incoming_note_links conn ~relative:note.relative_path ~label:"LinksTo"
        in
        let* incoming_embeds =
          incoming_note_links conn ~relative:note.relative_path ~label:"Embeds"
        in
        let* () =
          delete_indexed_notes_for_relative_except conn
            ~relative:note.relative_path ~note_id:note.id
        in
        let* () = cleanup_note conn ~note_id:note.id in
        let* () = create_note conn note ~state:"indexed" in
        let* () =
          promote_ghost_notes conn ~note_id:note.id input.promotion_ghost_ids
        in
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
        let* () = create_tags conn ~note_id:note.id ~source:"inline" (uniq input.inline_tags) in
        let* () =
          create_tags conn ~note_id:note.id ~source:"frontmatter"
            (uniq input.frontmatter_tags)
        in
        let* () = create_ghost_notes conn input.ghost_ids in
        let* () = create_relations conn ~note_id:note.id input.relations in
        let* () = create_links conn ~note_id:note.id ~label:"LinksTo" input.link_targets in
        let* () = create_links conn ~note_id:note.id ~label:"Embeds" input.embed_targets in
        let* () = create_section_and_block_links conn ~note_id:note.id input.links_with_target in
        let* () = create_section_and_block_links conn ~note_id:note.id input.embeds_with_target in
        Ok ()
      in
      Result.map_error to_ladybug_error result)
  |> db "index file transaction"
