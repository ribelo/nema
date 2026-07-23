type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Api of Error.t

type mode = Bm25 | Vector | Hybrid

type worker_state =
  | Worker_idle
  | Worker_waiting
  | Worker_running
  | Worker_backoff
  | Worker_unavailable

type embedding_diagnostics = {
  covered : int;
  total : int;
  worker_state : worker_state;
  next_batch_at : string option;
}

type provider_failure = {
  message : string;
  retry_after_s : float option;
}

type vector_input =
  | Vector_ready of { vector : float array; total : int }
  | Vector_incompatible
  | Vector_provider_unavailable of embedding_diagnostics * provider_failure option
  | Vector_incomplete of embedding_diagnostics

type plan = Bm25_plan | Vector_plan of vector_input | Hybrid_plan of vector_input

type hit = {
  search_chunk_id : string;
  section_id : string;
  document_path : string;
  document_title : string;
  stale : bool;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  text : string;
  backlinks : (string * string) list;
  score : float option;
  distance : float option;
}

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Invalid_value message -> Format.pp_print_string ppf message
  | Api error -> Format.pp_print_string ppf error.Error.message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let rrf_k = 60
let backlinks_cap = 5

let candidate_depth ~top ~eligible =
  if top <= 0 then Error (Invalid_value "top must be positive")
  else
    let max_top = max_int / 5 in
    if top > max_top then
      Error
        (Api
           (Error.make ~code:Error.Invalid_request
              ~message:"top is too large for candidate-depth arithmetic" ()))
    else
      let requested = max 100 (5 * top) in
      Ok (min eligible requested)

let search_chunk_count conn =
  let q =
    Db.Query.raw
      ~cypher:"MATCH (c:SearchChunk) RETURN count(c) AS total"
      ~decode:Db.Decode.(int "total") ()
  in
  match Db.Connection.query conn q |> db "count BM25 search chunks" with
  | Error _ as error -> error
  | Ok [ total ] -> Ok (Int64.to_int total)
  | Ok _ -> Error (Invalid_value "invalid SearchChunk count row")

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
  then Error (Invalid_value "BM25 query must not contain control characters")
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

let filter_cypher filter =
  let parameter next value =
    let name = "filter_" ^ string_of_int next in
    ("$" ^ name, Db.Param.string name value, next + 1)
  in
  let rec compile next filter =
    match Filter.view filter with
    | Filter.V_all children -> compile_children next " AND " children
    | Filter.V_any children -> compile_children next " OR " children
    | Filter.V_not child ->
      let text, params, next = compile next child in
      ("NOT (" ^ text ^ ")", params, next)
  | Filter.V_path { op = Filter.Path_eq; value } ->
      let name, param, next = parameter next value in
      ("d.path = " ^ name, [ param ], next)
  | Filter.V_path { op = Filter.Path_under; value } ->
      let name, param, next = parameter next (value ^ "/") in
      ("d.path STARTS WITH " ^ name, [ param ], next)
  | Filter.V_tag tag ->
      let key = Unicode_string.casefold tag in
      let exact, exact_param, next = parameter next key in
      let prefix, prefix_param, next = parameter next (key ^ "/") in
      ( Printf.sprintf
          "EXISTS { MATCH (d)-[:Tagged]->(t:Tag) WHERE t.key = %s OR t.key STARTS WITH %s }"
          exact prefix,
        [ exact_param; prefix_param ],
        next )
  | Filter.V_freshness Current -> ("d.state = 'current'", [], next)
  | Filter.V_freshness Stale -> ("d.state = 'stale'", [], next)
  | Filter.V_property { origin; path; op } ->
      let origin_clause =
        match origin with
        | Frontmatter -> "p.origin = 'frontmatter' AND "
        | Inline -> "p.origin = 'inline' AND "
        | Any -> ""
      in
      (match op with
      | Exists ->
          let path_name, path_param, next = parameter next path in
          ( Printf.sprintf
              "EXISTS { MATCH (d)-[:HasProperty]->(p:Property) WHERE %sp.path = %s }"
              origin_clause path_name,
            [ path_param ],
            next )
      | Eq (value_type, value) ->
          let vt =
            match value_type with
            | Null -> "null"
            | String -> "string"
            | Number -> "number"
            | Boolean -> "boolean"
            | Date -> "date"
          in
          let path_name, path_param, next = parameter next path in
          let type_name, type_param, next = parameter next vt in
          let value_name, value_param, next =
            parameter next (Output.Json.to_string value)
          in
          ( Printf.sprintf
              "EXISTS { MATCH (d)-[:HasProperty]->(p:Property) WHERE %sp.path = %s AND p.value_type = %s AND p.value = %s }"
              origin_clause path_name type_name value_name,
            [ path_param; type_param; value_param ],
            next ))
  | Filter.V_reference { direction; document_path } -> (
      (* Expand ResolvesTo* separately: Ladybug mishandles relationship-type
         unions with coalesce inside some EXISTS shapes (see orphans). *)
      match direction with
      | Outgoing ->
          let name, param, next = parameter next document_path in
          ( Printf.sprintf
              "(EXISTS { MATCH (d)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document) WHERE td.path = %s AND r.kind IN ['link','embed','property'] } OR EXISTS { MATCH (d)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section) WHERE ts.document_path = %s AND r.kind IN ['link','embed','property'] } OR EXISTS { MATCH (d)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block) WHERE tb.document_path = %s AND r.kind IN ['link','embed','property'] })"
              name name name,
            [ param ],
            next )
      | Incoming ->
          let name, param, next = parameter next document_path in
          ( Printf.sprintf
              "(EXISTS { MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document) WHERE src.path = %s AND td.path = d.path AND r.kind IN ['link','embed','property'] } OR EXISTS { MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section) WHERE src.path = %s AND ts.document_path = d.path AND r.kind IN ['link','embed','property'] } OR EXISTS { MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block) WHERE src.path = %s AND tb.document_path = d.path AND r.kind IN ['link','embed','property'] })"
              name name name,
            [ param ],
            next ))
  and compile_children next separator children =
    let rec loop texts params next = function
      | [] ->
          ( "(" ^ String.concat separator (List.rev texts) ^ ")",
            List.rev params,
            next )
      | child :: rest ->
          let text, child_params, next = compile next child in
          loop (text :: texts) (List.rev_append child_params params) next rest
    in
    loop [] [] next children
  in
  let text, params, _ = compile 0 filter in
  (text, params)

let eligible_chunk_ids conn filter =
  let where, params =
    match filter with
    | None -> ("", [])
    | Some filter ->
        let text, params = filter_cypher filter in
        (" WHERE " ^ text, params)
  in
  let cypher =
    "MATCH (d:Document)-[:HasSection]->(:Section)-[:HasSearchChunk]->(c:SearchChunk)"
    ^ where ^ " RETURN DISTINCT c.id AS id"
  in
  let q = Db.Query.raw ~cypher ~params ~decode:Db.Decode.(string "id") () in
  Db.Connection.query conn q |> db "filter eligible search chunks"

let bm25 conn ~query ~top_k ~eligible =
  if top_k <= 0 then Ok []
  else
    match bm25_query_text query with
    | Error _ as error -> error
    | Ok None -> Ok []
    | Ok (Some query) ->
        let where, eligible_params =
          match eligible with
          | None -> ("", [])
          | Some ids ->
              ( " WHERE node.id IN $eligible",
                [
                  Db.Param.list "eligible"
                    (List.map (fun id -> Db.Value.String id) ids);
                ] )
        in
        let cypher =
          "CALL QUERY_FTS_INDEX('SearchChunk', 'fts_search_chunk_text', $query)"
          ^ where
          ^ " RETURN node.id AS id, score ORDER BY score DESC, node.id ASC LIMIT $limit"
        in
        let q =
          Db.Query.raw ~cypher
            ~params:
              (Db.Param.string "query" query
              :: Db.Param.int "limit" (Int64.of_int top_k)
             :: eligible_params)
            ~decode:Db.Decode.(tuple2 (string "id") (float "score"))
            ()
        in
        Db.Connection.query conn q |> db "query SearchChunk BM25"

let cosine_distance (a : float array) (b : float list) =
  let n = Array.length a in
  if List.length b <> n then
    Error
      (Invalid_value
         (Printf.sprintf "stored embedding has dimension %d, expected %d"
            (List.length b) n))
  else
    let dot = ref 0. in
    let na = ref 0. in
    let nb = ref 0. in
    let ok = ref true in
    List.iteri
      (fun i bv ->
        let av = a.(i) in
        if not (Float.is_finite av && Float.is_finite bv) then ok := false
        else (
          dot := !dot +. (av *. bv);
          na := !na +. (av *. av);
          nb := !nb +. (bv *. bv)))
      b;
    if not !ok then Error (Invalid_value "embedding contains a non-finite value")
    else if !na = 0. || !nb = 0. then
      Error (Invalid_value "embedding cosine distance is undefined for a zero vector")
    else Ok (1. -. (!dot /. (sqrt !na *. sqrt !nb)))

let parse_embedding_value = function
  | Db.Value.List values ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | Db.Value.Float f :: rest -> loop (f :: acc) rest
        | Db.Value.Int i :: rest -> loop (Int64.to_float i :: acc) rest
        | _ -> Error (Invalid_value "stored embedding contains a non-numeric value")
      in
      loop [] values
  | _ -> Error (Invalid_value "stored embedding is not a vector")

let vector_search_filtered conn ~query_vec ~top_k ~eligible_ids =
  if top_k <= 0 || eligible_ids = [] then Ok []
  else
    (* Eligible-first retrieval: score only the filtered SearchChunk universe. *)
    let rec take n = function
      | [] -> []
      | _ when n <= 0 -> []
      | x :: xs -> x :: take (n - 1) xs
    in
    let ids = eligible_ids in
    let cypher =
      "MATCH (c:SearchChunk) WHERE c.id IN $ids AND c.embedding IS NOT NULL RETURN c.id AS id, c.embedding AS embedding"
    in
    let q =
      Db.Query.raw ~cypher
        ~params:[ Db.Param.list "ids" (List.map (fun id -> Db.Value.String id) ids) ]
        ~decode:Db.Decode.(tuple2 (string "id") (value "embedding"))
        ()
    in
    match Db.Connection.query conn q |> db "filtered vector candidates" with
    | Error _ as error -> error
    | Ok rows ->
        let rec score acc = function
          | [] -> Ok (List.rev acc)
          | (id, embedding_value) :: rest ->
              let ( let* ) = Result.bind in
              let* embedding = parse_embedding_value embedding_value in
              let* distance = cosine_distance query_vec embedding in
              score ((id, distance) :: acc) rest
        in
        Result.map
          (fun scored ->
            scored
            |> List.sort (fun (id1, d1) (id2, d2) ->
                   match Float.compare d1 d2 with
                   | 0 -> String.compare id1 id2
                   | c -> c)
            |> take top_k)
          (score [] rows)

let vector_search conn ~query_vec ~top_k ~eligible =
  if top_k <= 0 then Ok []
  else
    match eligible with
    | Some ids -> vector_search_filtered conn ~query_vec ~top_k ~eligible_ids:ids
    | None -> (
        match Db.vector_literal (Array.to_list query_vec) with
        | Error message -> Error (Invalid_value message)
        | Ok literal ->
            let cypher =
              Printf.sprintf
                "CALL QUERY_VECTOR_INDEX('SearchChunk', 'hnsw_search_chunk_embedding', %s, %d) RETURN node.id AS id, distance ORDER BY distance ASC, node.id ASC"
                literal top_k
            in
            let q =
              Db.Query.raw ~cypher
                ~decode:Db.Decode.(tuple2 (string "id") (float "distance"))
                ()
            in
            Db.Connection.query conn q |> db "query SearchChunk vector")

let rrf ~bm25 ~vector =
  let scores = Hashtbl.create 64 in
  let add rank id =
    let contrib = 1.0 /. (float_of_int rrf_k +. float_of_int rank) in
    let prev = Option.value (Hashtbl.find_opt scores id) ~default:0. in
    Hashtbl.replace scores id (prev +. contrib)
  in
  List.iteri (fun index (id, _) -> add (index + 1) id) bm25;
  List.iteri (fun index (id, _) -> add (index + 1) id) vector;
  Hashtbl.fold (fun id score acc -> (id, score) :: acc) scores []
  |> List.sort (fun (id1, s1) (id2, s2) ->
         match Float.compare s2 s1 with
         | 0 -> String.compare id1 id2
         | c -> c)

let hydrate_backlinks conn ~document_paths =
  let branch ~cypher =
    let q =
      Db.Query.raw ~cypher
        ~params:
          [
            Db.Param.list "paths"
              (List.map (fun path -> Db.Value.String path) document_paths);
          ]
        ~decode:
          Db.Decode.(tuple2 (string "target_path") (tuple2 (string "path") (string "title")))
        ()
    in
    Db.Connection.query conn q |> db "hydrate backlinks branch"
  in
  let doc_cypher =
    "MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document)\n\
     WHERE td.path IN $paths AND r.kind IN ['link','embed']\n\
     RETURN td.path AS target_path, src.path AS path, src.title AS title, r.id AS rid"
  in
  let sec_cypher =
    "MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section)\n\
     WHERE ts.document_path IN $paths AND r.kind IN ['link','embed']\n\
     RETURN ts.document_path AS target_path, src.path AS path, src.title AS title, r.id AS rid"
  in
  let blk_cypher =
    "MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block)\n\
     WHERE tb.document_path IN $paths AND r.kind IN ['link','embed']\n\
     RETURN tb.document_path AS target_path, src.path AS path, src.title AS title, r.id AS rid"
  in
  match
    ( branch ~cypher:doc_cypher,
      branch ~cypher:sec_cypher,
      branch ~cypher:blk_cypher )
  with
  | Error _ as error, _, _ | _, (Error _ as error), _ | _, _, (Error _ as error) ->
      error
  | Ok docs, Ok secs, Ok blks ->
      let by_target = Hashtbl.create (List.length document_paths) in
      let add (target_path, (source_path, source_title)) =
        let sources =
          match Hashtbl.find_opt by_target target_path with
          | Some sources -> sources
          | None ->
              let sources = Hashtbl.create 8 in
              Hashtbl.add by_target target_path sources;
              sources
        in
        let count =
          match Hashtbl.find_opt sources source_path with
          | None -> 0
          | Some (_, count) -> count
        in
        Hashtbl.replace sources source_path (source_title, count + 1)
      in
      List.iter add docs;
      List.iter add secs;
      List.iter add blks;
      let result = Hashtbl.create (List.length document_paths) in
      List.iter
        (fun document_path ->
          let rows =
            match Hashtbl.find_opt by_target document_path with
            | None -> []
            | Some sources ->
                Hashtbl.fold
                  (fun path (title, count) acc -> (path, title, count) :: acc)
                  sources []
                |> List.sort (fun (p1, t1, n1) (p2, t2, n2) ->
                       match Int.compare n2 n1 with
                       | 0 -> (
                           match String.compare t1 t2 with
                           | 0 -> String.compare p1 p2
                           | order -> order)
                       | order -> order)
          in
          let rec take count = function
            | [] -> []
            | _ when count <= 0 -> []
            | (path, title, _) :: rest ->
                (path, title) :: take (count - 1) rest
          in
          Hashtbl.add result document_path (take backlinks_cap rows))
        document_paths;
      Ok result

let hydrate_hits conn ranked ~score_of ~distance_of =
  let ids = List.map fst ranked in
  let cypher =
    "MATCH (c:SearchChunk)<-[:HasSearchChunk]-(s:Section)<-[:HasSection]-(d:Document)\n\
     WHERE c.id IN $ids\n\
     RETURN c.id AS search_chunk_id, s.id AS section_id, d.path AS document_path,\n\
            d.title AS document_title, d.state AS state, s.heading AS heading,\n\
            s.heading_breadcrumb AS heading_breadcrumb, c.byte_start AS byte_start,\n\
            c.byte_end AS byte_end, c.text AS text"
  in
  let q =
    Db.Query.raw ~cypher
      ~params:[ Db.Param.list "ids" (List.map (fun id -> Db.Value.String id) ids) ]
      ~decode:
        Db.Decode.(
          tuple2
            (tuple3 (string "search_chunk_id") (string "section_id")
               (string "document_path"))
            (tuple2
               (tuple3 (string "document_title") (string "state")
                  (string "heading"))
               (tuple3 (string "heading_breadcrumb") (int "byte_start")
                  (tuple2 (int "byte_end") (string "text")))))
      ()
  in
  match Db.Connection.query conn q |> db "hydrate search hits" with
  | Error _ as error -> error
  | Ok rows ->
      let by_id = Hashtbl.create (List.length rows) in
      let invalid = ref None in
      List.iter
        (fun (((search_chunk_id, _, _), _) as row) ->
          if Hashtbl.mem by_id search_chunk_id then
            invalid := Some "search hit hydration returned duplicate rows"
          else Hashtbl.add by_id search_chunk_id row)
        rows;
      (match !invalid with
      | Some message -> Error (Invalid_value message)
      | None ->
          let document_paths =
            rows
            |> List.map (fun ((_, _, document_path), _) -> document_path)
            |> List.sort_uniq String.compare
          in
          match hydrate_backlinks conn ~document_paths with
          | Error _ as error -> error
          | Ok backlinks_by_path ->
              let rec build acc = function
                | [] -> Ok (List.rev acc)
                | (id, metric) :: rest -> (
                    match Hashtbl.find_opt by_id id with
                    | None ->
                        Error
                          (Invalid_value
                             (Printf.sprintf
                                "ranked SearchChunk %s is missing during hydration" id))
                    | Some
                        ( (search_chunk_id, section_id, document_path),
                          ( (document_title, state, heading),
                            (heading_breadcrumb, byte_start, (byte_end, text)) ) ) ->
                        let stale =
                          match state with
                          | "current" -> Ok false
                          | "stale" -> Ok true
                          | state ->
                              Error
                                (Invalid_value
                                   (Printf.sprintf
                                      "Document %s has invalid state %S"
                                      document_path state))
                        in
                        match stale with
                        | Error _ as error -> error
                        | Ok stale ->
                            let backlinks =
                              match Hashtbl.find_opt backlinks_by_path document_path with
                              | Some backlinks -> backlinks
                              | None -> []
                            in
                            build
                              ({
                                 search_chunk_id;
                                 section_id;
                                 document_path;
                                 document_title;
                                 stale;
                                 heading;
                                 heading_breadcrumb;
                                 byte_start = Int64.to_int byte_start;
                                 byte_end = Int64.to_int byte_end;
                                 text;
                                 backlinks;
                                 score = score_of metric;
                                 distance = distance_of metric;
                               }
                              :: acc)
                              rest)
              in
              build [] ranked)

let finalize conn ~top ranked ~score_of ~distance_of =
  match hydrate_hits conn ranked ~score_of ~distance_of with
  | Error _ as error -> error
  | Ok hydrated ->
      let rec loop acc counts = function
        | [] -> Ok (List.rev acc)
        | _ when List.length acc >= top -> Ok (List.rev acc)
        | hit :: rest ->
            let count =
              Option.value (Hashtbl.find_opt counts hit.document_path) ~default:0
            in
            if count >= 2 then loop acc counts rest
            else (
              Hashtbl.replace counts hit.document_path (count + 1);
              loop (hit :: acc) counts rest)
      in
      loop [] (Hashtbl.create 16) hydrated

let embedding_error ?provider_failure ~code ~message ~covered ~total ~worker_state
    ~next_batch_at () =
  let worker_state =
    match worker_state with
    | Worker_idle -> "idle"
    | Worker_waiting -> "waiting"
    | Worker_running -> "running"
    | Worker_backoff -> "backoff"
    | Worker_unavailable -> "unavailable"
  in
  let details =
    Output.Json.Object
      ([
         ("covered_chunks", Output.Json.Int covered);
         ("total_chunks", Output.Json.Int total);
         ("worker_state", Output.Json.String worker_state);
       ]
      @ (match next_batch_at with
        | None -> []
        | Some value -> [ ("next_batch_at", Output.Json.String value) ])
      @
      match provider_failure with
      | None -> []
      | Some failure ->
          [ ("provider_message", Output.Json.String failure.message) ]
          @
          match failure.retry_after_s with
          | None -> []
          | Some seconds ->
              [ ("retry_after_seconds", Output.Json.Float seconds) ])
  in
  Error (Api (Error.make ~code ~message ~details ()))

let search_now conn ~plan ~query ~top ~filter =
  let vector = function
    | Vector_ready { vector; _ } -> Ok vector
    | Vector_incompatible ->
        Error
          (Api
             (Error.make ~code:Error.Rebuild_required
                ~message:
                  "embedding configuration is incompatible with indexed vectors; run `nema rebuild`"
                ()))
    | Vector_provider_unavailable (diagnostics, failure) ->
        embedding_error ~code:Error.Embedding_provider_unavailable
          ~message:"embedding provider is unavailable"
          ?provider_failure:failure
          ~covered:diagnostics.covered ~total:diagnostics.total
          ~worker_state:diagnostics.worker_state
          ~next_batch_at:diagnostics.next_batch_at ()
    | Vector_incomplete diagnostics ->
        embedding_error ~code:Error.Embedding_incomplete
          ~message:"embedding coverage is incomplete"
          ~covered:diagnostics.covered ~total:diagnostics.total
          ~worker_state:diagnostics.worker_state
          ~next_batch_at:diagnostics.next_batch_at ()
  in
  let ( let* ) = Result.bind in
  let* eligible_ids =
    match filter with
    | None -> Ok None
    | Some _ -> Result.map Option.some (eligible_chunk_ids conn filter)
  in
  let* eligible_count =
    match eligible_ids with
    | Some ids -> Ok (List.length ids)
    | None -> (
        match plan with
        | Bm25_plan -> search_chunk_count conn
        | Vector_plan (Vector_ready { total; _ })
        | Hybrid_plan (Vector_ready { total; _ }) ->
            Ok total
        | Vector_plan Vector_incompatible | Hybrid_plan Vector_incompatible -> Ok 0
        | Vector_plan (Vector_provider_unavailable (diagnostics, _))
        | Hybrid_plan (Vector_provider_unavailable (diagnostics, _))
        | Vector_plan (Vector_incomplete diagnostics)
        | Hybrid_plan (Vector_incomplete diagnostics) ->
            Ok diagnostics.total)
  in
  let* depth = candidate_depth ~top ~eligible:eligible_count in
  match plan with
  | Bm25_plan ->
      let* ranked = bm25 conn ~query ~top_k:depth ~eligible:eligible_ids in
      finalize conn ~top ranked
        ~score_of:(fun score -> Some score)
        ~distance_of:(fun _ -> None)
  | Vector_plan input ->
      let* query_vec = vector input in
      let* ranked =
        vector_search conn ~query_vec ~top_k:depth ~eligible:eligible_ids
      in
      finalize conn ~top ranked ~score_of:(fun _ -> None)
        ~distance_of:(fun distance -> Some distance)
  | Hybrid_plan input ->
      let* query_vec = vector input in
      let* bm25_rows = bm25 conn ~query ~top_k:depth ~eligible:eligible_ids in
      let* vector_rows =
        vector_search conn ~query_vec ~top_k:depth ~eligible:eligible_ids
      in
      let ranked = rrf ~bm25:bm25_rows ~vector:vector_rows in
      finalize conn ~top ranked
        ~score_of:(fun score -> Some score)
        ~distance_of:(fun _ -> None)

let search conn ~plan ~query ~top ~filter =
  Eta.Effect.sync_result (fun () -> search_now conn ~plan ~query ~top ~filter)
  |> Eta.Effect.named "nema.search.execute"

let hit_to_json hit =
  let ranking =
    match (hit.score, hit.distance) with
    | Some score, _ -> [ ("score", Output.Json.Float score) ]
    | None, Some distance -> [ ("distance", Output.Json.Float distance) ]
    | None, None -> []
  in
  Output.Json.Object
    ([
       ("search_chunk_id", Output.Json.String hit.search_chunk_id);
       ("section_id", Output.Json.String hit.section_id);
       ("document_path", Output.Json.String hit.document_path);
       ("document_title", Output.Json.String hit.document_title);
       ("stale", Output.Json.Bool hit.stale);
       ("heading", Output.Json.String hit.heading);
       ("heading_breadcrumb", Output.Json.String hit.heading_breadcrumb);
       ("byte_start", Output.Json.Int hit.byte_start);
       ("byte_end", Output.Json.Int hit.byte_end);
       ("text", Output.Json.String hit.text);
       ( "backlinks",
         Output.Json.List
           (List.map
              (fun (path, title) ->
                Output.Json.Object
                  [
                    ("document_path", Output.Json.String path);
                    ("document_title", Output.Json.String title);
                  ])
              hit.backlinks) );
     ]
    @ ranking)
