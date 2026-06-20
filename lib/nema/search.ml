type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Schema_error of string

type hit = {
  section_id : string;
  note_id : string;
  note_title : string;
  note_path : string;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  text : string;
  backlinks : (string * string) list;
}

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Invalid_value message | Schema_error message ->
      Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let vector_literal vector =
  match Db.vector_literal (Array.to_list vector) with
  | Ok value -> Ok value
  | Error message -> Error (Invalid_value message)

let embedding_meta conn =
  let query =
    Db.Query.raw
      ~cypher:"MATCH (m:Meta) RETURN m.embedding_dimensions, m.embedding_config_hash"
      ~decode:
        Db.Decode.(
          tuple2 (int "m.embedding_dimensions")
            (string "m.embedding_config_hash"))
      ()
  in
  match Db.Connection.query conn query |> db "read Meta embedding config" with
  | Error _ as error -> error
  | Ok [ (dimensions, config_hash) ] -> Ok (Int64.to_int dimensions, config_hash)
  | Ok [] -> Error (Schema_error "missing Meta row; delete .nema/ and re-init")
  | Ok _ -> Error (Schema_error "multiple Meta rows; delete .nema/ and re-init")

let current_sections conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (s:Section) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id AS id, s.content_hash AS content_hash"
      ~decode:Db.Decode.(tuple2 (string "id") (string "content_hash"))
      ()
  in
  Db.Connection.query conn query |> db "read current Sections"

let section_embedding_rows conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (e:SectionEmbedding) RETURN e.id, e.content_hash, e.embedding_config_hash, e.embedding"
      ~decode:
        Db.Decode.(
          tuple2 (string "e.id")
            (tuple3 (value "e.content_hash") (value "e.embedding_config_hash")
               (value "e.embedding")))
      ()
  in
  Db.Connection.query conn query |> db "read SectionEmbedding coverage"

let embedding_present = function Db.Value.Null -> false | _ -> true

let current_embedding_coverage conn ~(embedding_config : Embedding_config.t) =
  let ( let* ) = Result.bind in
  let* section_rows = current_sections conn in
  let* rows = section_embedding_rows conn in
  let sections = Hashtbl.create (List.length section_rows) in
  List.iter (fun (id, content_hash) -> Hashtbl.replace sections id content_hash) section_rows;
  let embeddings = Hashtbl.create (List.length rows) in
  List.iter
    (fun (id, (content_hash, config_hash, embedding)) ->
      Hashtbl.replace embeddings id (content_hash, config_hash, embedding))
    rows;
  let current =
    section_rows
    |> List.filter (fun (id, content_hash) ->
           match Hashtbl.find_opt embeddings id with
           | Some
               ( Db.Value.String embedding_content_hash,
                 Db.Value.String hash,
                 embedding ) ->
               String.equal embedding_content_hash content_hash
               && String.equal hash embedding_config.hash
               && embedding_present embedding
           | _ -> false)
    |> List.length
  in
  let orphaned =
    rows
    |> List.filter (fun (id, _) -> not (Hashtbl.mem sections id))
    |> List.length
  in
  Ok (List.length section_rows, current, orphaned)

let query_separator = function
  | ' ' | '\t' | '\n' | '\r' -> true
  | _ -> false

let bm25_query_text query =
  let query = String.trim query in
  if query = "" then Ok None
  else if
    String.exists
      (fun ch ->
         let code = Char.code ch in
         (code < 0x20 && not (query_separator ch)) || code = 0x7F)
      query
  then
    Error (Invalid_value "BM25 query must not contain control characters")
  else
    let quote_token token =
      let buffer = Buffer.create (String.length token + 2) in
      Buffer.add_char buffer '"';
      String.iter
        (function
          | '"' -> Buffer.add_string buffer "\\\""
          | '\\' -> Buffer.add_string buffer "\\\\"
          | char -> Buffer.add_char buffer char)
        token;
      Buffer.add_char buffer '"';
      Buffer.contents buffer
    in
    query
    |> String.split_on_char ' '
    |> List.concat_map (String.split_on_char '\t')
    |> List.concat_map (String.split_on_char '\n')
    |> List.concat_map (String.split_on_char '\r')
    |> List.map String.trim
    |> List.filter (( <> ) "")
    |> List.map quote_token
    |> String.concat " "
    |> fun query -> Ok (Some query)

let bm25 conn ~query ~top_k =
  if top_k <= 0 then Ok []
  else match bm25_query_text query with
  | Error _ as error -> error
  | Ok None -> Ok []
  | Ok (Some query) ->
    let cypher =
      "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', $query) RETURN node.id, score ORDER BY score DESC, node.id ASC LIMIT $top_k"
    in
    let params =
      [
        Db.Param.string "query" query;
        Db.Param.int "top_k" (Int64.of_int top_k);
      ]
    in
    let fts =
      Db.Connection.query conn
        (Db.Query.raw ~cypher ~params
           ~decode:Db.Decode.(tuple2 (string "node.id") (float "score"))
           ())
      |> db "query Section BM25 index"
    in
    match fts with
    | Error (Db_error { cause = Eta_ladybug.Driver_error { message; _ }; _ })
      when String_util.contains_substring ~needle:"fts_section_text" message ->
        Error (Schema_error "query Section BM25 index failed; expected indexes from inv-i7bj")
    | Error _ as error -> error
    | Ok rows -> Ok rows

let check_embedding_config conn ~(embedding_config : Embedding_config.t) =
  match embedding_meta conn with
  | Error _ as error -> error
  | Ok (_, stored_config_hash) ->
      if not (String.equal stored_config_hash embedding_config.hash) then
        Error
          (Schema_error
             "embedding config changed since this vault was indexed; run nema rebuild")
      else
        match current_embedding_coverage conn ~embedding_config with
        | Error _ as error -> error
        | Ok (total, current, 0) when total = current ->
            Ok ()
        | Ok _ ->
            Error
              (Schema_error
                "section embeddings are missing or stale; run nema rebuild")

let embedded_section_count conn ~(embedding_config : Embedding_config.t) =
  match current_embedding_coverage conn ~embedding_config with
  | Error _ as error -> error
  | Ok (_, current, _) -> Ok current

let vector conn ~(embedding_config : Embedding_config.t) ~query_vec ~top_k =
  if top_k <= 0 then Ok []
  else
    match embedding_meta conn with
    | Error _ as error -> error
    | Ok (dimensions, stored_config_hash) ->
        if Array.length query_vec <> dimensions then
          Error
            (Invalid_value
               (Printf.sprintf
                  "query vector dimension mismatch: got %d, expected %d"
                  (Array.length query_vec) dimensions))
        else
          match check_embedding_config conn ~embedding_config with
          | Error _ as error -> error
          | Ok () -> (
              match embedded_section_count conn ~embedding_config with
              | Error _ as error -> error
              | Ok 0 -> Ok []
              | Ok _ -> (
                  match vector_literal query_vec with
                  | Error _ as error -> error
                  | Ok literal ->
                  (* DuckDB's hnsw extension requires a literal vector argument in
                     CALL QUERY_VECTOR_INDEX; it does not support $param placeholders.
                     This is the one remaining string-concatenated Cypher in Nema.
                     If LadybugDB ever supports parameterized proc-call arguments,
                     switch to Db.Param.list here. *)
                  let cypher =
                    "CALL QUERY_VECTOR_INDEX('SectionEmbedding', 'hnsw_section_embedding', "
                    ^ literal
                    ^ ", $top_k) RETURN node.id, distance"
                  in
                  let vector_result =
                    Db.Connection.query conn
                      (Db.Query.raw ~cypher
                         ~params:[ Db.Param.int "top_k" (Int64.of_int top_k) ]
                         ~decode:
                           Db.Decode.(tuple2 (string "node.id") (float "distance"))
                         ())
                    |> db "query SectionEmbedding vector index"
                  in
                  match vector_result with
                  | Error (Db_error { cause = Eta_ladybug.Driver_error { message; _ }; _ })
                    when String_util.contains_substring
                           ~needle:"hnsw_section_embedding" message ->
                      Error (Schema_error "query SectionEmbedding vector index failed; expected indexes from inv-i7bj")
                  | Error _ as error -> error
                  | Ok rows ->
                      Ok
                        (List.sort
                           (fun (left_id, left) (right_id, right) ->
                             match Float.compare left right with
                             | 0 -> String.compare left_id right_id
                             | order -> order)
                           rows)))

let rrf ~bm25 ~vector ~top_k ?(k = 60) () =
  if k <= 0 || top_k <= 0 then []
  else
    let table = Hashtbl.create 32 in
    let add ranked =
      let seen = Hashtbl.create (List.length ranked) in
      let rec loop rank = function
        | [] -> ()
        | (section_id, _) :: rest ->
            if Hashtbl.mem seen section_id then loop rank rest
            else (
              Hashtbl.add seen section_id ();
          let previous = Option.value (Hashtbl.find_opt table section_id) ~default:0.0 in
              Hashtbl.replace table section_id
                (previous +. (1.0 /. float_of_int (k + rank)));
              loop (rank + 1) rest)
      in
      loop 1 ranked
    in
    add bm25;
    add vector;
    table |> Hashtbl.to_seq |> List.of_seq
    |> List.sort (fun (left_id, left_score) (right_id, right_score) ->
           match Float.compare right_score left_score with
           | 0 -> String.compare left_id right_id
           | value -> value)
    |> List.to_seq |> Seq.take top_k |> List.of_seq

let relation_union relation_names =
  "LinksTo" :: "Embeds" :: relation_names |> String.concat "|"

let backlinks conn ~relation_names ~note_id ~cap =
  if cap <= 0 then Ok []
  else
    let query operation cypher =
      Db.Connection.query conn
        (Db.Query.raw ~cypher
           ~params:[ Db.Param.string "note_id" note_id ]
           ~decode:Db.Decode.(tuple2 (string "src.id") (string "src.title"))
           ())
      |> db operation
    in
    let queries =
      [
        ( "hydrate search hit note backlinks",
          "MATCH (src:Note)-[r:"
          ^ relation_union relation_names
          ^ "]->(dst:Note {id: $note_id}) RETURN DISTINCT src.id, src.title" );
        ( "hydrate search hit section backlinks",
          "MATCH (src:Note)-[:LinksToSection]->(:Section {note_id: $note_id}) RETURN DISTINCT src.id, src.title" );
        ( "hydrate search hit block backlinks",
          "MATCH (src:Note)-[:LinksToBlock]->(:Block {note_id: $note_id}) RETURN DISTINCT src.id, src.title" );
      ]
    in
    let rec loop acc = function
      | [] -> Ok acc
      | (operation, cypher) :: rest ->
          Result.bind (query operation cypher) (fun rows ->
              loop (List.rev_append rows acc) rest)
    in
    loop [] queries
    |> Result.map (fun rows ->
           rows
           |> List.sort_uniq (fun (left_id, left_title) (right_id, right_title) ->
                  match String.compare left_id right_id with
                  | 0 -> String.compare left_title right_title
                  | order -> order)
           |> List.sort (fun (left_id, left_title) (right_id, right_title) ->
                  match String.compare left_title right_title with
                  | 0 -> String.compare left_id right_id
                  | order -> order)
           |> List.to_seq |> Seq.take cap |> List.of_seq)

let heading_breadcrumb ancestors heading =
  ancestors @ [ heading ]
  |> List.map String.trim
  |> List.filter (( <> ) "")
  |> String.concat " > "

let section_ancestor_headings conn ~section_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "section_id" section_id ]
      ~cypher:
        "MATCH (s:Section {id: $section_id})-[:ParentSection*]->(parent:Section) WHERE parent.heading <> '' RETURN parent.level + 0 AS level, parent.byte_start + 0 AS byte_start, parent.heading ORDER BY level ASC, byte_start ASC"
      ~decode:
        Db.Decode.(tuple3 (int "level") (int "byte_start") (string "parent.heading"))
      ()
  in
  Db.Connection.query conn query
  |> db "hydrate search hit heading breadcrumb"
  |> Result.map (fun rows ->
         rows
         |> List.filter_map (fun (_level, _byte_start, heading) ->
                let heading = String.trim heading in
                if heading = "" then None else Some heading))

let hydrate_hit conn ~relation_names ~backlinks_cap ~section_id =
  let cypher =
    "MATCH (s:Section {id: $section_id})<-[:HasSection]-(n:Note) RETURN s.id, n.id, n.title, n.path, s.heading, s.byte_start + 0 AS byte_start, s.byte_end + 0 AS byte_end, s.text"
  in
  Db.Connection.query conn
    (Db.Query.raw ~cypher
       ~params:[ Db.Param.string "section_id" section_id ]
       ~decode:
         Db.Decode.(
           tuple3
             (tuple3 (string "s.id") (string "n.id") (string "n.title"))
             (tuple3 (string "n.path") (string "s.heading") (int "byte_start"))
             (tuple2 (int "byte_end") (string "s.text")))
       ())
  |> db "hydrate search hit"
  |> function
  | Error _ as error -> error
  | Ok [] -> Ok None
  | Ok
      [
        ( (section_id, note_id, note_title),
          (note_path, heading, byte_start),
          (byte_end, text) );
      ] ->
      (match
         ( backlinks conn ~relation_names ~note_id ~cap:backlinks_cap,
           section_ancestor_headings conn ~section_id )
       with
      | Error _ as error, _ | _, (Error _ as error) -> error
      | Ok backlinks, Ok ancestors ->
          Ok
            (Some
               {
                 section_id;
                 note_id;
                 note_title;
                 note_path;
                 heading;
                 heading_breadcrumb = heading_breadcrumb ancestors heading;
                 byte_start = Int64.to_int byte_start;
                 byte_end = Int64.to_int byte_end;
                 text;
                 backlinks;
               }))
  | Ok _ -> Error (Schema_error ("duplicate Section id: " ^ section_id))
