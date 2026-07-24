type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | File_error of string
  | Corrupt_state of string
  | Parse_error of {
      path : string;
      cause : Parse_error.t;
    }

type structural_summary = {
  documents_added : int;
  documents_updated : int;
  documents_deleted : int;
  documents_failed : int;
  documents_indexed : int;
  sections_indexed : int;
  search_chunks_indexed : int;
  generation : int64;
  failures : (string * string) list;
}

type structural_change =
  | Upsert of Project.t
  | Mark_stale of string
  | Delete of string

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | File_error message -> Format.pp_print_string ppf message
  | Corrupt_state message -> Format.pp_print_string ppf message
  | Parse_error { path; cause } ->
      Format.fprintf ppf "%s: %a" path Parse_error.pp cause

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let exec conn ~operation ?params cypher =
  Db.Connection.exec ?params conn cypher |> db operation

let query conn ~operation query =
  Db.Connection.query conn query |> db operation

let json_literal json = Output.Json.to_string json

let timestamp_literal t =
  (* Ladybug TIMESTAMP literals via epoch millis string kept simple. *)
  Printf.sprintf "timestamp('%s')" (Time_util.to_rfc3339 t)

let timestamp_micros ~field = function
  | Db.Value.Int micros -> Ok micros
  | _ -> Error (File_error (field ^ " must be a TIMESTAMP"))

let micros_to_unix micros = Int64.to_float micros /. 1_000_000.

let delete_document conn ~path =
  let params = [ Db.Param.string "path" path ] in
  let statements =
    [
      "MATCH (d:Document {path: $path})-[:HasSection]->(:Section)-[:HasSearchChunk]->(c:SearchChunk) DETACH DELETE c";
      "MATCH (d:Document {path: $path})-[:HasSection]->(s:Section) DETACH DELETE s";
      "MATCH (d:Document {path: $path})-[:HasBlock]->(b:Block) DETACH DELETE b";
      "MATCH (d:Document {path: $path})-[:HasProperty]->(p:Property) DETACH DELETE p";
      "MATCH (d:Document {path: $path})-[:HasReference]->(r:Reference) DETACH DELETE r";
      "MATCH (d:Document {path: $path})-[:HasOpaqueContent]->(o:OpaqueContent) DETACH DELETE o";
      "MATCH (d:Document {path: $path}) DETACH DELETE d";
    ]
  in
  let rec loop = function
    | [] -> Ok ()
    | statement :: rest -> (
        match exec conn ~operation:("delete document " ^ path) ~params statement
        with
        | Error _ as error -> error
        | Ok () -> loop rest)
  in
  loop statements

let mark_stale conn ~path =
  exec conn ~operation:("mark stale " ^ path)
    ~params:[ Db.Param.string "path" path ]
    "MATCH (d:Document {path: $path}) SET d.state = 'stale'"

let ensure_tag conn ~(tag : Project.tag) =
  exec conn ~operation:("ensure tag " ^ tag.key)
    ~params:
      [
        Db.Param.string "key" tag.key;
        Db.Param.string "display" tag.display;
      ]
    "MERGE (t:Tag {key: $key}) ON CREATE SET t.display = $display"

let ensure_tag_parents conn ~(tag : Project.tag) =
  let parts = String.split_on_char '/' tag.display in
  let rec go prefix = function
    | [] -> Ok ()
    | part :: rest ->
        let child =
          match prefix with None -> part | Some parent -> parent ^ "/" ^ part
        in
        (match prefix with
        | None -> go (Some child) rest
        | Some parent ->
            let child_key = Unicode_string.casefold child in
            let parent_key = Unicode_string.casefold parent in
            match
              exec conn ~operation:"parent tag"
                ~params:
                  [
                    Db.Param.string "child" child_key;
                    Db.Param.string "parent" parent_key;
                  ]
                "MATCH (c:Tag {key: $child}), (p:Tag {key: $parent}) MERGE (c)-[:ParentTag]->(p)"
            with
            | Error _ as error -> error
            | Ok () -> go (Some child) rest)
  in
  go None parts

let lookup_cached_vector conn ~embedding_key =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (e:EmbeddingCache {key: $key}) RETURN e.vector AS vector"
      ~params:[ Db.Param.string "key" embedding_key ]
      ~decode:Db.Decode.(value "vector")
      ()
  in
  match query conn ~operation:"lookup embedding cache" q with
  | Error _ as error -> error
  | Ok [] -> Ok None
  | Ok [ value ] -> (
      match value with
      | Db.Value.List values ->
          let rec loop acc = function
            | [] -> Ok (Some (List.rev acc))
            | Db.Value.Float f :: rest -> loop (f :: acc) rest
            | Db.Value.Int i :: rest -> loop (Int64.to_float i :: acc) rest
            | _ ->
                Error
                  (Corrupt_state
                     (Printf.sprintf
                        "EmbeddingCache %s contains a non-numeric vector" embedding_key))
          in
          loop [] values
      | _ ->
          Error
            (Corrupt_state
               (Printf.sprintf "EmbeddingCache %s has a non-list vector"
                  embedding_key)))
  | Ok _ ->
      Error
        (Corrupt_state
           (Printf.sprintf "EmbeddingCache %s returned duplicate rows" embedding_key))

let create_search_chunk conn ~now ~previous_key ~previous_changed_at
    ~(chunk : Project.search_chunk) =
  match lookup_cached_vector conn ~embedding_key:chunk.embedding_key with
  | Error _ as error -> error
  | Ok cached ->
      let vector_clause =
        match cached with
        | None -> "NULL"
        | Some vector -> (
            match Db.vector_literal vector with
            | Error message -> failwith ("invalid cached vector: " ^ message)
            | Ok literal -> literal)
      in
      let changed_at_literal =
        match (previous_key, previous_changed_at) with
        | Some key, Some micros when String.equal key chunk.embedding_key ->
            Printf.sprintf "timestamp('%s')"
              (Time_util.to_rfc3339_micros micros)
        | Some _, _ | None, _ -> timestamp_literal now
      in
      let cypher =
        Printf.sprintf
          "MATCH (s:Section {id: $section_id}) CREATE (c:SearchChunk {id: $id, section_id: $section_id, byte_start: $byte_start, byte_end: $byte_end, text: $text, search_text: $search_text, embedding_key: $embedding_key, embedding_input_changed_at: %s, embedding: %s}) CREATE (s)-[:HasSearchChunk]->(c)"
          changed_at_literal vector_clause
      in
      exec conn ~operation:("create search chunk " ^ chunk.id)
        ~params:
          [
            Db.Param.string "id" chunk.id;
            Db.Param.string "section_id" chunk.section_id;
            Db.Param.int "byte_start" (Int64.of_int chunk.byte_start);
            Db.Param.int "byte_end" (Int64.of_int chunk.byte_end);
            Db.Param.string "text" chunk.text;
            Db.Param.string "search_text" chunk.search_text;
            Db.Param.string "embedding_key" chunk.embedding_key;
          ]
        cypher


let load_chunk_keys conn ~path =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document {path: $path})-[:HasSection]->(:Section)-[:HasSearchChunk]->(c:SearchChunk) RETURN c.id AS id, c.embedding_key AS embedding_key, c.embedding_input_changed_at AS changed_at"
      ~params:[ Db.Param.string "path" path ]
      ~decode:
        Db.Decode.(tuple3 (string "id") (string "embedding_key") (value "changed_at"))
      ()
  in
  match query conn ~operation:"load previous chunk keys" q with
  | Error _ as error -> error
  | Ok rows ->
      let by_key = Hashtbl.create (List.length rows) in
      List.fold_left
        (fun result (id, key, changed) ->
          let ( let* ) = Result.bind in
          let* () = result in
          let* timestamp =
            timestamp_micros ~field:"SearchChunk.embedding_input_changed_at" changed
          in
          Hashtbl.replace by_key id (key, timestamp);
          Ok ())
        (Ok ()) rows
      |> Result.map (fun () -> by_key)

let upsert_document conn ~embedding_config ~now (doc : Project.t) =
  ignore embedding_config;
  let ( let* ) = Result.bind in
  let* previous_keys = load_chunk_keys conn ~path:doc.path in
  let* () = delete_document conn ~path:doc.path in
  let* () =
    exec conn ~operation:("create document " ^ doc.path)
      ~params:
        [
          Db.Param.string "path" doc.path;
          Db.Param.string "title" doc.title;
          Db.Param.string "source" doc.source;
          Db.Param.string "frontmatter" (json_literal doc.frontmatter_json);
          Db.Param.string "content_hash" doc.content_hash;
        ]
      "CREATE (d:Document {path: $path, title: $title, source: $source, frontmatter: $frontmatter, content_hash: $content_hash, state: 'current'})"
  in
  let* () =
    List.fold_left
      (fun acc (section : Project.section) ->
        match acc with
        | Error _ as error -> error
        | Ok () ->
            let* () =
              exec conn ~operation:("create section " ^ section.id)
                ~params:
                  [
                    Db.Param.string "id" section.id;
                    Db.Param.string "document_path" doc.path;
                    Db.Param.int "level" (Int64.of_int section.level);
                    Db.Param.string "heading" section.heading;
                    Db.Param.string "heading_breadcrumb" section.heading_breadcrumb;
                    Db.Param.int "byte_start" (Int64.of_int section.byte_start);
                    Db.Param.int "byte_end" (Int64.of_int section.byte_end);
                    Db.Param.string "text" section.text;
                    Db.Param.string "content_hash" section.content_hash;
                  ]
                "MATCH (d:Document {path: $document_path}) CREATE (s:Section {id: $id, document_path: $document_path, level: $level, heading: $heading, heading_breadcrumb: $heading_breadcrumb, byte_start: $byte_start, byte_end: $byte_end, text: $text, content_hash: $content_hash}) CREATE (d)-[:HasSection]->(s)"
            in
            (match section.parent_id with
            | None -> Ok ()
            | Some parent_id ->
                exec conn ~operation:"parent section"
                  ~params:
                    [
                      Db.Param.string "id" section.id;
                      Db.Param.string "parent_id" parent_id;
                    ]
                  "MATCH (s:Section {id: $id}), (p:Section {id: $parent_id}) CREATE (s)-[:ParentSection]->(p)"))
      (Ok ()) doc.sections
  in
  let* () =
    List.fold_left
      (fun acc (block : Project.block) ->
        match acc with
        | Error _ as error -> error
        | Ok () ->
            exec conn ~operation:("create block " ^ block.id)
              ~params:
                [
                  Db.Param.string "id" block.id;
                  Db.Param.string "document_path" doc.path;
                  Db.Param.string "block_id" block.block_id;
                  Db.Param.int "byte_start" (Int64.of_int block.byte_start);
                  Db.Param.int "byte_end" (Int64.of_int block.byte_end);
                  Db.Param.string "text" block.text;
                ]
              "MATCH (d:Document {path: $document_path}) CREATE (b:Block {id: $id, document_path: $document_path, block_id: $block_id, byte_start: $byte_start, byte_end: $byte_end, text: $text}) CREATE (d)-[:HasBlock]->(b)")
      (Ok ()) doc.blocks
  in
  let* () =
    List.fold_left
      (fun acc (property : Property.t) ->
        match acc with
        | Error _ as error -> error
        | Ok () ->
            exec conn ~operation:("create property " ^ property.id)
              ~params:
                [
                  Db.Param.string "id" property.id;
                  Db.Param.string "document_path" doc.path;
                  Db.Param.string "origin" property.origin;
                  Db.Param.string "path" property.path;
                  Db.Param.int "ordinal" (Int64.of_int property.ordinal);
                  Db.Param.string "value_type"
                    (Property.value_type_to_string property.value_type);
                  Db.Param.string "value" (json_literal property.value);
                ]
              "MATCH (d:Document {path: $document_path}) CREATE (p:Property {id: $id, document_path: $document_path, origin: $origin, path: $path, ordinal: $ordinal, value_type: $value_type, value: $value}) CREATE (d)-[:HasProperty]->(p)")
      (Ok ()) doc.properties
  in
  let* () =
    List.fold_left
      (fun acc (reference : Project.reference) ->
        match acc with
        | Error _ as error -> error
        | Ok () ->
            exec conn ~operation:("create reference " ^ reference.id)
              ~params:
                [
                  Db.Param.string "id" reference.id;
                  Db.Param.string "document_path" doc.path;
                  Db.Param.int "byte_start" (Int64.of_int reference.byte_start);
                  Db.Param.int "byte_end" (Int64.of_int reference.byte_end);
                  Db.Param.string "origin" reference.origin;
                  Db.Param.string "property_path"
                    (Option.value reference.property_path ~default:"");
                  Db.Param.string "raw_target" reference.raw_target;
                  Db.Param.string "display_text"
                    (Option.value reference.display_text ~default:"");
                  Db.Param.string "kind" reference.kind;
                  Db.Param.string "fragment_kind" reference.fragment_kind;
                  Db.Param.string "fragment"
                    (Option.value reference.fragment ~default:"");
                ]
              "MATCH (d:Document {path: $document_path}) CREATE (r:Reference {id: $id, document_path: $document_path, byte_start: $byte_start, byte_end: $byte_end, origin: $origin, property_path: CASE WHEN $property_path = '' THEN NULL ELSE $property_path END, raw_target: $raw_target, display_text: CASE WHEN $display_text = '' THEN NULL ELSE $display_text END, kind: $kind, fragment_kind: $fragment_kind, fragment: CASE WHEN $fragment = '' THEN NULL ELSE $fragment END}) CREATE (d)-[:HasReference]->(r)")
      (Ok ()) doc.references
  in
  let* () =
    List.fold_left
      (fun acc (opaque : Project.opaque) ->
        match acc with
        | Error _ as error -> error
        | Ok () ->
            exec conn ~operation:("create opaque " ^ opaque.id)
              ~params:
                [
                  Db.Param.string "id" opaque.id;
                  Db.Param.string "document_path" doc.path;
                  Db.Param.int "byte_start" (Int64.of_int opaque.byte_start);
                  Db.Param.int "byte_end" (Int64.of_int opaque.byte_end);
                  Db.Param.string "syntax_hint" opaque.syntax_hint;
                  Db.Param.string "raw_source" opaque.raw_source;
                ]
              "MATCH (d:Document {path: $document_path}) CREATE (o:OpaqueContent {id: $id, document_path: $document_path, byte_start: $byte_start, byte_end: $byte_end, syntax_hint: $syntax_hint, raw_source: $raw_source}) CREATE (d)-[:HasOpaqueContent]->(o)")
      (Ok ()) doc.opaque
  in
  let* () =
    List.fold_left
      (fun acc (tag : Project.tag) ->
        match acc with
        | Error _ as error -> error
        | Ok () ->
            let* () = ensure_tag conn ~tag in
            let* () = ensure_tag_parents conn ~tag in
            exec conn ~operation:("tag document " ^ tag.key)
              ~params:
                [
                  Db.Param.string "path" doc.path;
                  Db.Param.string "key" tag.key;
                  Db.Param.string "origin" tag.origin;
                ]
              "MATCH (d:Document {path: $path}), (t:Tag {key: $key}) CREATE (d)-[:Tagged {origin: $origin}]->(t)")
      (Ok ()) doc.tags
  in
  List.fold_left
    (fun acc (chunk : Project.search_chunk) ->
      match acc with
      | Error _ as error -> error
      | Ok () ->
          let previous_key, previous_changed_at =
            match Hashtbl.find_opt previous_keys chunk.id with
            | Some (key, ts) -> (Some key, Some ts)
            | None -> (None, None)
          in
          create_search_chunk conn ~now ~previous_key ~previous_changed_at ~chunk)
    (Ok ()) doc.search_chunks

let read_document_hashes_now conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document) RETURN d.path AS path, d.content_hash AS content_hash, d.state AS state ORDER BY d.path"
      ~decode:
        Db.Decode.(
          tuple3 (string "path") (string "content_hash") (string "state"))
      ()
  in
  query conn ~operation:"read document hashes" q

let read_document_sources_now conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document) RETURN d.path AS path, d.source AS source ORDER BY path"
      ~decode:Db.Decode.(tuple2 (string "path") (string "source")) ()
  in
  query conn ~operation:"read document sources" q

let reconcile_tag_displays conn displays =
  List.fold_left
    (fun result (key, display) ->
      let ( let* ) = Result.bind in
      let* () = result in
      match display with
      | None ->
          exec conn ~operation:("delete unused tag " ^ key)
            ~params:[ Db.Param.string "key" key ]
            "MATCH (t:Tag {key: $key}) DETACH DELETE t"
      | Some display ->
          exec conn ~operation:("update tag display " ^ key)
            ~params:
              [ Db.Param.string "key" key; Db.Param.string "display" display ]
            "MATCH (t:Tag {key: $key}) SET t.display = $display")
    (Ok ()) displays

let aliases_from_property_value ~path = function
  | Db.Value.String text -> (
      match Output.Json.parse text with
      | Ok (Output.Json.String alias) -> Ok [ alias ]
      | Ok (Output.Json.List values) ->
          let rec strings acc = function
            | [] -> Ok (List.rev acc)
            | Output.Json.String alias :: rest -> strings (alias :: acc) rest
            | _ ->
                Error
                  (Corrupt_state
                     (Printf.sprintf
                        "Document %s contains a non-string aliases value" path))
          in
          strings [] values
      | Ok _ ->
          Error
            (Corrupt_state
               (Printf.sprintf "Document %s contains an invalid aliases value" path))
      | Error message ->
          Error
            (Corrupt_state
               (Printf.sprintf "Document %s contains malformed aliases JSON: %s"
                  path message)))
  | Db.Value.Null -> Ok []
  | _ ->
      Error
        (Corrupt_state
           (Printf.sprintf "Document %s contains a non-string aliases row" path))

let load_resolve_index_now conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document)\n\
OPTIONAL MATCH (d)-[:HasProperty]->(p:Property)\n\
WHERE p IS NULL\n\
   OR (p.origin = 'frontmatter'\n\
       AND p.value_type = 'string'\n\
       AND (p.path = '/aliases' OR p.path STARTS WITH '/aliases/'))\n\
RETURN d.path AS path, d.title AS title, collect(p.value) AS alias_values"
      ~decode:
        Db.Decode.(
          tuple3 (string "path") (string "title") (value "alias_values"))
      ()
  in
  match query conn ~operation:"load resolve index" q with
  | Error _ as error -> error
  | Ok rows ->
      let ( let* ) = Result.bind in
      let rec decode_aliases path acc = function
        | [] -> Ok (List.sort_uniq String.compare acc)
        | value :: rest ->
            let* aliases = aliases_from_property_value ~path value in
            decode_aliases path (List.rev_append aliases acc) rest
      in
      let rec decode_documents acc = function
        | [] -> Ok (Resolve.build (List.rev acc))
        | (path, title, alias_values) :: rest ->
            let values =
              match alias_values with Db.Value.List values -> values | value -> [ value ]
            in
            let* aliases = decode_aliases path [] values in
            decode_documents
              (({ path; title; aliases } : Resolve.document) :: acc)
              rest
      in
      decode_documents [] rows

let read_document_hashes conn =
  Eta.Effect.sync_result (fun () -> read_document_hashes_now conn)
  |> Eta.Effect.named "nema.corpus.read_document_hashes"

let read_document_sources conn =
  Eta.Effect.sync_result (fun () -> read_document_sources_now conn)
  |> Eta.Effect.named "nema.corpus.read_document_sources"

let load_resolve_index conn =
  Eta.Effect.sync_result (fun () -> load_resolve_index_now conn)
  |> Eta.Effect.named "nema.corpus.load_resolve_index"

let clear_resolutions conn =
  exec conn ~operation:"clear resolutions"
    "MATCH (r:Reference)-[rel:ResolvesToDocument|ResolvesToSection|ResolvesToBlock]->() DELETE rel"

let resolve_all_references conn =
  let ( let* ) = Result.bind in
  let* () = clear_resolutions conn in
  let* index = load_resolve_index_now conn in
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (r:Reference) RETURN r.id AS id, r.document_path AS source_path, r.origin AS origin, r.raw_target AS raw_target, r.fragment_kind AS fragment_kind, r.fragment AS fragment"
      ~decode:
        Db.Decode.(
          tuple2
            (tuple3 (string "id") (string "source_path") (string "origin"))
            (tuple3 (string "raw_target") (string "fragment_kind")
               (value "fragment")))
      ()
  in
  let* rows = query conn ~operation:"load references" q in
  List.fold_left
    (fun acc
         ((id, source_path, origin), (raw_target, fragment_kind, fragment_value)) ->
      match acc with
      | Error _ as error -> error
      | Ok () ->
          let fragment =
            match fragment_value with
            | Db.Value.String value -> Some value
            | _ -> None
          in
          let target =
            let suffix =
              match (fragment_kind, fragment) with
              | "heading", Some value -> Some ("#" ^ value)
              | "block", Some value -> Some ("#^" ^ value)
              | _ -> None
            in
            match suffix with
            | Some suffix when String.ends_with ~suffix raw_target ->
                String.sub raw_target 0
                  (String.length raw_target - String.length suffix)
            | _ -> raw_target
          in
          (match
             Resolve.resolve_document
               ~source_relative:(String.equal origin "markdown_link")
               index ~source_path target
           with
          | None -> Ok ()
          | Some document_path -> (
              match (fragment_kind, fragment) with
              | "heading", Some heading ->
                  exec conn ~operation:"resolve section"
                    ~params:
                      [
                        Db.Param.string "id" id;
                        Db.Param.string "path" document_path;
                        Db.Param.string "heading" heading;
                      ]
                    "MATCH (r:Reference {id: $id}), (s:Section {document_path: $path, heading: $heading}) WITH r, s ORDER BY s.byte_start LIMIT 1 CREATE (r)-[:ResolvesToSection]->(s)"
              | "block", Some block_id ->
                  exec conn ~operation:"resolve block"
                    ~params:
                      [
                        Db.Param.string "id" id;
                        Db.Param.string "path" document_path;
                        Db.Param.string "block_id" block_id;
                      ]
                    "MATCH (r:Reference {id: $id}), (b:Block {document_path: $path, block_id: $block_id}) CREATE (r)-[:ResolvesToBlock]->(b)"
              | _ ->
                  exec conn ~operation:"resolve document"
                    ~params:
                      [
                        Db.Param.string "id" id;
                        Db.Param.string "path" document_path;
                      ]
                    "MATCH (r:Reference {id: $id}), (d:Document {path: $path}) CREATE (r)-[:ResolvesToDocument]->(d)")))
    (Ok ()) rows

let generation_still_current ~generation_at_prepare ~generation_now =
  (* embd-l7v4: a prepared embedding set is only publishable for the same
     Corpus generation observed before the provider call. Missing either side
     means we cannot prove currency, so refuse to publish. *)
  match (generation_at_prepare, generation_now) with
  | Some expected, Some actual -> Int64.equal expected actual
  | _ -> false

let read_generation conn =
  let q =
    Db.Query.raw
      ~cypher:"MATCH (m:Meta {id: 'meta'}) RETURN m.corpus_generation AS g"
      ~decode:Db.Decode.(int "g")
      ()
  in
  match query conn ~operation:"read generation" q with
  | Error _ as error -> error
  | Ok [ g ] -> Ok g
  | Ok _ -> Error (File_error "invalid Meta generation")

let bump_generation conn ~from_generation =
  let next = Int64.add from_generation 1L in
  match
    exec conn ~operation:"bump generation"
      ~params:
        [
          Db.Param.int "from" from_generation;
          Db.Param.int "next" next;
        ]
      "MATCH (m:Meta {id: 'meta'}) WHERE m.corpus_generation = $from SET m.corpus_generation = $next, m.embedding_ready = false, m.embedding_generation = NULL"
  with
  | Error _ as error -> error
  | Ok () -> Ok next

type embedding_publication = Incomplete | Ready of int64

type meta = {
  corpus_generation : int64;
  embedding_config_hash : string;
  embedding : embedding_publication;
}

let publish_embedding_state_now conn publication =
  let operation, cypher, params =
    match publication with
    | Incomplete ->
        ( "clear embedding publication",
          "MATCH (m:Meta {id: 'meta'}) SET m.embedding_ready = false, m.embedding_generation = NULL",
          [] )
    | Ready generation ->
        ( "publish embedding generation",
          "MATCH (m:Meta {id: 'meta'}) SET m.embedding_ready = true, m.embedding_generation = $generation",
          [ Db.Param.int "generation" generation ] )
  in
  Db.with_checkpoint_on_commit conn ~operation (fun () ->
      Db.Connection.exec ~params conn cypher)
  |> db operation

let publish_embedding_state conn publication =
  Eta.Effect.sync_result (fun () -> publish_embedding_state_now conn publication)
  |> Eta.Effect.named "nema.corpus.publish_embedding_state"

let read_meta conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (m:Meta {id: 'meta'}) RETURN m.corpus_generation AS g, m.embedding_config_hash AS hash, m.embedding_generation AS eg, m.embedding_ready AS ready"
      ~decode:
        Db.Decode.(
          tuple2
            (tuple2 (int "g") (string "hash"))
            (tuple2 (value "eg") (bool "ready")))
      ()
  in
  match query conn ~operation:"read meta" q with
  | Error _ as error -> error
  | Ok [ ((corpus_generation, embedding_config_hash), (eg, ready)) ] ->
      (match (eg, ready) with
      | Db.Value.Null, false ->
          Ok { corpus_generation; embedding_config_hash; embedding = Incomplete }
      | Db.Value.Int generation, true ->
          Ok
            {
              corpus_generation;
              embedding_config_hash;
              embedding = Ready generation;
            }
      | Db.Value.Null, true ->
          Error
            (File_error
               "Meta is corrupt: embedding_ready=true requires embedding_generation")
      | Db.Value.Int _, false ->
          Error
            (File_error
               "Meta is corrupt: embedding_generation requires embedding_ready=true")
      | _ ->
          Error
            (File_error "Meta.embedding_generation must be an INT64 or null"))
  | Ok _ -> Error (File_error "invalid Meta row")

let embedding_coverage conn =
  let total_q =
    Db.Query.raw
      ~cypher:"MATCH (c:SearchChunk) RETURN count(c) AS total"
      ~decode:Db.Decode.(int "total")
      ()
  in
  let covered_q =
    Db.Query.raw
      ~cypher:
        "MATCH (c:SearchChunk) WHERE c.embedding IS NOT NULL RETURN count(c) AS covered"
      ~decode:Db.Decode.(int "covered")
      ()
  in
  match query conn ~operation:"embedding coverage total" total_q with
  | Error _ as error -> error
  | Ok [ total ] -> (
      match query conn ~operation:"embedding coverage covered" covered_q with
      | Error _ as error -> error
      | Ok [ covered ] -> Ok (Int64.to_int covered, Int64.to_int total)
      | Ok [] -> Error (File_error "missing embedding coverage row")
      | Ok _ -> Error (File_error "invalid covered row"))
  | Ok [] -> Error (File_error "missing embedding total row")
  | Ok _ -> Error (File_error "invalid total row")

let verify_embedding_ready_now conn ~expected_config_hash =
  let ( let* ) = Result.bind in
  let* meta = read_meta conn in
  if not (String.equal meta.embedding_config_hash expected_config_hash) then
    Error
      (File_error
         "embedding_config_hash does not match live configuration; rebuild required")
  else
    let* covered, total = embedding_coverage conn in
    if total < 0 || covered <> total then
      Error
        (File_error
           (Printf.sprintf "embedding coverage incomplete: %d/%d" covered total))
    else
      (* Prove every current SearchChunk is backed by its exact compatible cache row. *)
      let compatible_q =
        Db.Query.raw
          ~cypher:
            "MATCH (c:SearchChunk), (e:EmbeddingCache {key: c.embedding_key}) WHERE c.embedding IS NOT NULL AND c.embedding_key IS NOT NULL AND c.embedding_key <> '' AND e.embedding_config_hash = $expected_config_hash AND c.embedding = e.vector RETURN count(c) AS compatible"
          ~params:
            [ Db.Param.string "expected_config_hash" expected_config_hash ]
          ~decode:Db.Decode.(int "compatible")
          ()
      in
      match query conn ~operation:"verify embedding completeness" compatible_q with
      | Error _ as error -> error
      | Ok [ compatible ] when compatible = Int64.of_int total ->
          Ok meta.corpus_generation
      | Ok [ compatible ] ->
          Error
            (File_error
               (Printf.sprintf
                  "%Ld search chunks lack exact compatible embedding cache rows"
                  (Int64.sub (Int64.of_int total) compatible)))
      | Ok _ -> Error (File_error "invalid embedding verification row")

let missing_embedding_rows conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (c:SearchChunk) WHERE c.embedding IS NULL RETURN c.id AS id, c.embedding_key AS embedding_key, c.search_text AS search_text, c.embedding_input_changed_at AS changed_at ORDER BY c.id ASC"
      ~decode:
        Db.Decode.(
          tuple2
            (tuple3 (string "id") (string "embedding_key") (string "search_text"))
            (value "changed_at"))
      ()
  in
  query conn ~operation:"pending embeddings" q

let pending_embeddings_from_rows rows ~quiet_period_seconds ~bypass_quiet ~now =
  let quiet = float_of_int quiet_period_seconds in
  let seen = Hashtbl.create (List.length rows) in
  List.fold_left
    (fun result ((id, key, text), changed_at) ->
      let ( let* ) = Result.bind in
      let* pending = result in
      let* changed_at =
        timestamp_micros ~field:"SearchChunk.embedding_input_changed_at" changed_at
      in
      let changed = micros_to_unix changed_at in
      let eligible = bypass_quiet || now -. changed >= quiet in
      if eligible && not (Hashtbl.mem seen key) then (
        Hashtbl.add seen key ();
        Ok ((id, key, text) :: pending))
      else Ok pending)
    (Ok []) rows
  |> Result.map List.rev

let queued_demand_from_rows rows ~quiet_period_seconds ~now =
  let quiet = float_of_int quiet_period_seconds in
  List.fold_left
    (fun result (_row, changed_at) ->
      let ( let* ) = Result.bind in
      let* eligible, waiting, next_eligible_at = result in
      let* changed_at =
        timestamp_micros ~field:"SearchChunk.embedding_input_changed_at" changed_at
      in
      let changed = micros_to_unix changed_at in
      if now -. changed >= quiet then
        Ok (eligible + 1, waiting, next_eligible_at)
      else
        let eligible_at = changed +. quiet in
        let next_eligible_at =
          match next_eligible_at with
          | None -> Some eligible_at
          | Some current -> Some (min current eligible_at)
        in
        Ok (eligible, waiting + 1, next_eligible_at))
    (Ok (0, 0, None)) rows

let publish_with_transaction conn f =
  let body_completed = ref false in
  match
    Db.with_checkpoint_on_commit conn ~operation:"index publication" (fun () ->
        Db.Connection.transaction conn (fun conn ->
            match f conn with
            | Error _ as error -> error
            | Ok value ->
                body_completed := true;
                Ok value))
  with
  | Ok value -> Ok value
  | Error cause ->
      let operation =
        if !body_completed then "commit/checkpoint published transaction"
        else "publish transaction"
      in
      Error (Db_error { operation; cause })

let publish_structural_now conn ~embedding_config ~now ~changes ~tag_displays
    ~force_generation_bump =
  let as_ladybug_error = function
    | Db_error { cause; _ } -> cause
    | error -> Eta_ladybug.Invalid_value (show_error error)
  in
  publish_with_transaction conn (fun conn ->
      let rec apply = function
        | [] -> Ok ()
        | Upsert document :: rest -> (
            match upsert_document conn ~embedding_config ~now document with
            | Ok () -> apply rest
            | Error error -> Error (as_ladybug_error error))
        | Mark_stale path :: rest -> (
            match mark_stale conn ~path with
            | Ok () -> apply rest
            | Error error -> Error (as_ladybug_error error))
        | Delete path :: rest -> (
            match delete_document conn ~path with
            | Ok () -> apply rest
            | Error error -> Error (as_ladybug_error error))
      in
      match apply changes with
      | Error _ as error -> error
      | Ok () -> (
          match reconcile_tag_displays conn tag_displays with
          | Error error -> Error (as_ladybug_error error)
          | Ok () -> (
              match resolve_all_references conn with
              | Error error -> Error (as_ladybug_error error)
              | Ok () -> (
                  match read_generation conn with
                  | Error error -> Error (as_ladybug_error error)
                  | Ok generation ->
                      let generation =
                        match (changes, force_generation_bump) with
                        | [], false -> Ok generation
                        | _ -> bump_generation conn ~from_generation:generation
                      in
                      match generation with
                      | Error error -> Error (as_ladybug_error error)
                      | Ok generation -> (
                          match load_resolve_index_now conn with
                          | Error error -> Error (as_ladybug_error error)
                          | Ok index -> Ok (generation, index))))))

let publish_structural conn ~embedding_config ~now ~changes ~tag_displays
    ~force_generation_bump =
  Eta.Effect.sync_result (fun () ->
      publish_structural_now conn ~embedding_config ~now ~changes ~tag_displays
        ~force_generation_bump)
  |> Eta.Effect.named "nema.corpus.publish_structural"

let materialize_cached_embeddings_now conn =
  (* embd-tf34 / rcn-vec1: copy every compatible cache hit inside Ladybug so
     vectors never cross the Arrow boundary. [OPTIONAL MATCH] keeps corrupt
     parent ids visible; the count check rejects and rolls back the whole set. *)
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (m:Meta {id: 'meta'}), (c:SearchChunk), (e:EmbeddingCache {key: c.embedding_key}) WHERE c.embedding IS NULL AND e.embedding_config_hash = m.embedding_config_hash OPTIONAL MATCH (s:Section {id: c.section_id}) WITH s, c, e.vector AS vector, c.id AS id, c.section_id AS section_id, c.byte_start AS byte_start, c.byte_end AS byte_end, c.text AS text, c.search_text AS search_text, c.embedding_key AS embedding_key, c.embedding_input_changed_at AS changed_at DETACH DELETE c CREATE (replacement:SearchChunk {id: id, section_id: section_id, byte_start: byte_start, byte_end: byte_end, text: text, embedding_key: embedding_key, embedding_input_changed_at: changed_at, embedding: vector}) SET replacement.search_text = search_text CREATE (s)-[:HasSearchChunk]->(replacement) RETURN count(replacement) AS applied, count(s) AS parented"
      ~decode:Db.Decode.(tuple2 (int "applied") (int "parented")) ()
  in
  match
    publish_with_transaction conn (fun conn ->
        match Db.Connection.query conn q with
        | Error _ as error -> error
        | Ok [ (applied, parented) ] when applied = parented -> Ok applied
        | Ok [ (applied, parented) ] ->
            Error
              (Eta_ladybug.Invalid_value
                 (Printf.sprintf
                    "cached SearchChunk replacement integrity failure: applied=%Ld parented=%Ld"
                    applied parented))
        | Ok _ ->
            Error
              (Eta_ladybug.Invalid_value
                 "cached SearchChunk replacement returned invalid counts"))
  with
  | Ok applied -> Ok (Int64.to_int applied)
  | Error _ as error -> error

let materialize_cached_embeddings conn =
  Eta.Effect.sync_result (fun () -> materialize_cached_embeddings_now conn)
  |> Eta.Effect.named "nema.corpus.materialize_cached_embeddings"

let pending_embeddings_now conn ~quiet_period_seconds ~bypass_quiet ~now =
  let ( let* ) = Result.bind in
  let* rows = missing_embedding_rows conn in
  pending_embeddings_from_rows rows ~quiet_period_seconds ~bypass_quiet ~now

let queued_embedding_demand_now conn ~quiet_period_seconds ~now =
  let ( let* ) = Result.bind in
  let* rows = missing_embedding_rows conn in
  queued_demand_from_rows rows ~quiet_period_seconds ~now

let verify_embedding_ready conn ~expected_config_hash =
  Eta.Effect.sync_result (fun () ->
      verify_embedding_ready_now conn ~expected_config_hash)
  |> Eta.Effect.named "nema.corpus.verify_embedding_ready"

let pending_embeddings conn ~quiet_period_seconds ~bypass_quiet ~now =
  Eta.Effect.sync_result (fun () ->
      pending_embeddings_now conn ~quiet_period_seconds ~bypass_quiet ~now)
  |> Eta.Effect.named "nema.corpus.pending_embeddings"

let queued_embedding_demand conn ~quiet_period_seconds ~now =
  Eta.Effect.sync_result (fun () ->
      queued_embedding_demand_now conn ~quiet_period_seconds ~now)
  |> Eta.Effect.named "nema.corpus.queued_embedding_demand"

let publish_embeddings conn ~embedding_config ~items =
  let ( let* ) = Result.bind in
  let* rows, params =
    List.mapi
      (fun ordinal (id, embedding_key, vector) ->
        match Db.vector_literal vector with
        | Error message -> Error (File_error message)
        | Ok vector ->
            let id_param = Printf.sprintf "id_%d" ordinal in
            let key_param = Printf.sprintf "key_%d" ordinal in
            Ok
              ( Printf.sprintf
                  "{ordinal: %d, id: $%s, embedding_key: $%s, vector: %s}"
                  ordinal id_param key_param vector,
                [
                  Db.Param.string id_param id;
                  Db.Param.string key_param embedding_key;
                ] ))
      items
    |> List.fold_left
         (fun result item ->
           let* rows, params = result in
           let* row, row_params = item in
           Ok (row :: rows, List.rev_append row_params params))
         (Ok ([], []))
    |> Result.map (fun (rows, params) -> (List.rev rows, List.rev params))
  in
  match rows with
  | [] -> Ok ()
  | _ ->
      let cypher =
        Printf.sprintf
          "UNWIND [%s] AS item\n\
           MATCH (current:SearchChunk)\n\
           WHERE current.id = CAST(item.id AS STRING) AND current.embedding_key = CAST(item.embedding_key AS STRING)\n\
           WITH CAST(item.embedding_key AS STRING) AS embedding_key, CAST(item.vector AS FLOAT[%d]) AS vector, CAST(item.ordinal AS INT64) AS publication_order ORDER BY publication_order SKIP 0\n\
           MERGE (e:EmbeddingCache {key: embedding_key})\n\
           SET e.embedding_config_hash = $embedding_config_hash, e.vector = vector\n\
           WITH embedding_key, min(publication_order) AS publication_order\n\
           MATCH (c:SearchChunk), (e:EmbeddingCache)\n\
           WHERE c.embedding_key = embedding_key AND e.key = c.embedding_key\n\
           OPTIONAL MATCH (s:Section {id: c.section_id})\n\
           WITH s, c, e.vector AS vector, c.id AS id, c.section_id AS section_id, c.byte_start AS byte_start, c.byte_end AS byte_end, c.text AS text, c.search_text AS search_text, c.embedding_key AS embedding_key, c.embedding_input_changed_at AS changed_at, publication_order ORDER BY publication_order, id SKIP 0\n\
           DETACH DELETE c\n\
           CREATE (replacement:SearchChunk {id: id, section_id: section_id, byte_start: byte_start, byte_end: byte_end, text: text, embedding_key: embedding_key, embedding_input_changed_at: changed_at, embedding: vector})\n\
           SET replacement.search_text = search_text\n\
           CREATE (s)-[:HasSearchChunk]->(replacement)\n\
           RETURN count(replacement) AS applied, count(s) AS parented"
          (String.concat ", " rows) embedding_config.Embedding_config.dimensions
      in
      let q =
        Db.Query.raw ~cypher
          ~params:
            (Db.Param.string "embedding_config_hash"
               embedding_config.Embedding_config.hash
            :: params)
          ~decode:Db.Decode.(tuple2 (int "applied") (int "parented")) ()
      in
      (match query conn ~operation:"publish embedding batch" q with
      | Error _ as error -> error
      | Ok [] -> Ok ()
      | Ok [ (applied, parented) ] when applied = parented -> Ok ()
      | Ok [ (applied, parented) ] ->
          Error
            (File_error
               (Printf.sprintf
                  "embedding publication integrity failure: applied=%Ld parented=%Ld"
                  applied parented))
      | Ok _ ->
          Error (File_error "embedding publication returned invalid counts"))

type embedding_batch_publication = Published | Superseded

let publish_embedding_batch_now conn ~embedding_config ~generation_at_prepare ~items =
  let as_ladybug_error = function
    | Db_error { cause; _ } -> cause
    | error -> Eta_ladybug.Invalid_value (show_error error)
  in
  publish_with_transaction conn (fun conn ->
      match read_generation conn with
      | Error error -> Error (as_ladybug_error error)
      | Ok generation_now
        when not
               (generation_still_current
                  ~generation_at_prepare:(Some generation_at_prepare)
                  ~generation_now:(Some generation_now)) ->
          Ok Superseded
      | Ok _ -> (
          match publish_embeddings conn ~embedding_config ~items with
          | Ok () -> Ok Published
          | Error error -> Error (as_ladybug_error error)))

let publish_embedding_batch conn ~embedding_config ~generation_at_prepare ~items =
  Eta.Effect.sync_result (fun () ->
      publish_embedding_batch_now conn ~embedding_config ~generation_at_prepare
        ~items)
  |> Eta.Effect.named "nema.corpus.publish_embedding_batch"
