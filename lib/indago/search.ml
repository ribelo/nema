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
  backlinks : (string * string) list;
}

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Invalid_value message | Schema_error message ->
      Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let contains_substring haystack needle =
  let needle_len = String.length needle in
  let haystack_len = String.length haystack in
  let rec loop index =
    index + needle_len <= haystack_len
    && (String.sub haystack index needle_len = needle || loop (index + 1))
  in
  needle_len = 0 || loop 0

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
  | Ok [] -> Error (Schema_error "missing Meta row; delete .indago/ and re-init")
  | Ok _ -> Error (Schema_error "multiple Meta rows; delete .indago/ and re-init")

let bm25 conn ~query ~top_k =
  if String.trim query = "" || top_k <= 0 then Ok []
  else
    let cypher =
      "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', $query) RETURN node.id, score LIMIT $top_k"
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
      when contains_substring message "fts_section_text" ->
        Error (Schema_error "query Section BM25 index failed; expected indexes from inv-i7bj")
    | Error _ as error -> error
    | Ok (_ :: _ as rows) -> Ok rows
    | Ok [] ->
        let cypher =
          "MATCH (s:Section) WHERE contains(lower(s.text), lower($query)) RETURN s.id, 1.0 AS score ORDER BY s.id LIMIT $top_k"
        in
        Db.Connection.query conn
          (Db.Query.raw ~cypher ~params
             ~decode:Db.Decode.(tuple2 (string "s.id") (float "score"))
             ())
	        |> db "query Section text"

let check_embedding_config conn ~(embedding_config : Embedding_config.t) =
  match embedding_meta conn with
  | Error _ as error -> error
  | Ok (_, stored_config_hash) ->
      if not (String.equal stored_config_hash embedding_config.hash) then
        Error
          (Schema_error
             "embedding config changed since this vault was indexed; run indago rebuild")
      else
        let query =
          Db.Query.raw
            ~cypher:"MATCH (s:Section) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.embedding_config_hash"
            ~decode:Db.Decode.(value "s.embedding_config_hash")
            ()
        in
        match
          Db.Connection.query conn query |> db "read Section embedding coverage"
        with
        | Error _ as error -> error
        | Ok hashes
          when List.for_all
                 (function
                   | Db.Value.String hash ->
                       String.equal hash embedding_config.hash
                   | _ -> false)
                 hashes ->
            Ok ()
        | Ok _ ->
            Error
              (Schema_error
                 "section embeddings are missing or stale; run indago rebuild")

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
              match vector_literal query_vec with
              | Error _ as error -> error
              | Ok literal ->
                  (* DuckDB's hnsw extension requires a literal vector argument in
                     CALL QUERY_VECTOR_INDEX; it does not support $param placeholders.
                     This is the one remaining string-concatenated Cypher in Indago.
                     If LadybugDB ever supports parameterized proc-call arguments,
                     switch to Db.Param.list here. *)
                  let cypher =
                    "CALL QUERY_VECTOR_INDEX('Section', 'hnsw_section_embedding', "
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
                    |> db "query Section vector index"
                  in
                  match vector_result with
                  | Error (Db_error { cause = Eta_ladybug.Driver_error { message; _ }; _ })
                    when contains_substring message "hnsw_section_embedding" ->
                      Error (Schema_error "query Section vector index failed; expected indexes from inv-i7bj")
                  | Error _ as error -> error
                  | Ok rows -> Ok (List.sort (fun (_, left) (_, right) -> Float.compare left right) rows))

let rrf ~bm25 ~vector ~top_k ?(k = 60) () =
  if top_k <= 0 then []
  else
    let table = Hashtbl.create 32 in
    let add ranked =
      List.iteri
        (fun index (section_id, _) ->
          let rank = index + 1 in
          let previous = Option.value (Hashtbl.find_opt table section_id) ~default:0.0 in
          Hashtbl.replace table section_id (previous +. (1.0 /. float_of_int (k + rank))))
        ranked
    in
    add bm25;
    add vector;
    table |> Hashtbl.to_seq |> List.of_seq
    |> List.sort (fun (left_id, left_score) (right_id, right_score) ->
           match Float.compare right_score left_score with
           | 0 -> String.compare left_id right_id
           | value -> value)
    |> List.to_seq |> Seq.take top_k |> List.of_seq

let backlinks conn ~note_id ~cap =
  if cap <= 0 then Ok []
  else
    let cypher =
      "MATCH (src:Note)-[r:LinksTo|Embeds]->(dst:Note {id: $note_id}) RETURN DISTINCT src.id, src.title ORDER BY src.title ASC, src.id ASC LIMIT $cap"
    in
    Db.Connection.query conn
      (Db.Query.raw ~cypher
         ~params:
           [
             Db.Param.string "note_id" note_id;
             Db.Param.int "cap" (Int64.of_int cap);
           ]
         ~decode:Db.Decode.(tuple2 (string "src.id") (string "src.title"))
         ())
    |> db "hydrate search hit backlinks"

let hydrate_hit conn ~backlinks_cap ~section_id =
  let cypher =
    "MATCH (s:Section {id: $section_id})<-[:HasSection]-(n:Note) RETURN s.id, n.id, n.title, n.relative_path, s.heading, s.byte_start, s.byte_end"
  in
  Db.Connection.query conn
    (Db.Query.raw ~cypher
       ~params:[ Db.Param.string "section_id" section_id ]
       ~decode:
         Db.Decode.(
           tuple3
             (tuple3 (string "s.id") (string "n.id") (string "n.title"))
             (tuple3 (string "n.relative_path") (string "s.heading") (int "s.byte_start"))
             (int "s.byte_end"))
       ())
  |> db "hydrate search hit"
  |> function
  | Error _ as error -> error
  | Ok [] -> Ok None
  | Ok [ ((section_id, note_id, note_title), (note_path, heading, byte_start), byte_end) ] ->
      (match backlinks conn ~note_id ~cap:backlinks_cap with
      | Error _ as error -> error
      | Ok backlinks ->
          Ok
            (Some
               {
                 section_id;
                 note_id;
                 note_title;
                 note_path;
                 heading;
                 heading_breadcrumb = heading;
                 byte_start = Int64.to_int byte_start;
                 byte_end = Int64.to_int byte_end;
                 backlinks;
               }))
  | Ok _ -> Error (Schema_error ("duplicate Section id: " ^ section_id))
