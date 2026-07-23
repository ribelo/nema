type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Api of Error.t

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Api error -> Format.pp_print_string ppf error.Error.message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

type resolution_target =
  | Unresolved
  | Document of string
  | Section of { document_path : string; section_id : string }
  | Block of { document_path : string; block_id : string }

let resolution_target (doc_path : Db.Value.t) (section_id : Db.Value.t)
    (section_doc : Db.Value.t) (block_id : Db.Value.t) (block_doc : Db.Value.t) =
  match (doc_path, section_id, section_doc, block_id, block_doc) with
  | Null, Null, Null, Null, Null -> Ok Unresolved
  | String path, Null, Null, Null, Null -> Ok (Document path)
  | Null, String section_id, String document_path, Null, Null ->
      Ok (Section { document_path; section_id })
  | Null, Null, Null, String block_id, String document_path ->
      Ok (Block { document_path; block_id })
  | _ ->
      Error
        (Db_error
           {
             operation = "graph links";
             cause =
               Eta_ladybug.Invalid_value
                 "reference has an invalid or multiple resolution target";
           })

let target_to_json = function
  | Unresolved -> Output.Json.Null
  | Document path ->
      Output.Json.Object [ ("document_path", Output.Json.String path) ]
  | Section { document_path; section_id } ->
      Output.Json.Object
        [
          ("document_path", Output.Json.String document_path);
          ("section_id", Output.Json.String section_id);
        ]
  | Block { document_path; block_id } ->
      Output.Json.Object
        [
          ("document_path", Output.Json.String document_path);
          ("block_id", Output.Json.String block_id);
        ]

let links_now conn ~document_path =
  let cypher =
    "MATCH (d:Document {path: $path})-[:HasReference]->(r:Reference)\n\
     WHERE r.kind IN ['link','embed']\n\
     OPTIONAL MATCH (r)-[:ResolvesToDocument]->(td:Document)\n\
     OPTIONAL MATCH (r)-[:ResolvesToSection]->(ts:Section)\n\
     OPTIONAL MATCH (r)-[:ResolvesToBlock]->(tb:Block)\n\
     RETURN r.id AS reference_id, r.kind AS kind, r.raw_target AS raw_target,\n\
            td.path AS doc_path, ts.id AS section_id, ts.document_path AS section_doc,\n\
            tb.block_id AS block_id, tb.document_path AS block_doc\n\
     ORDER BY r.raw_target, r.id"
  in
  let q =
    Db.Query.raw ~cypher
      ~params:[ Db.Param.string "path" document_path ]
      ~decode:
        Db.Decode.(
          tuple2
            (tuple3 (string "reference_id") (string "kind") (string "raw_target"))
            (tuple2
               (tuple3 (value "doc_path") (value "section_id") (value "section_doc"))
               (tuple2 (value "block_id") (value "block_doc"))))
      ()
  in
  match Db.Connection.query conn q |> db "graph links" with
  | Error _ as error -> error
  | Ok rows ->
      let rec encode acc = function
        | [] -> Ok (List.rev acc)
        | ( (reference_id, kind, raw_target),
            ((doc_path, section_id, section_doc), (block_id, block_doc)) )
          :: rest -> (
            match
              resolution_target doc_path section_id section_doc block_id block_doc
            with
            | Error _ as error -> error
            | Ok target ->
                let json =
                  Output.Json.Object
                    [
                      ("reference_id", Output.Json.String reference_id);
                      ("kind", Output.Json.String kind);
                      ("raw_target", Output.Json.String raw_target);
                      ("resolved", Output.Json.Bool (target <> Unresolved));
                      ("target", target_to_json target);
                    ]
                in
                encode (json :: acc) rest)
      in
      encode [] rows

let backlinks_now conn ~document_path =
  (* UNION rather than EXISTS-OR: Ladybug drops some ResolvesToBlock rows from
     EXISTS shapes even when direct MATCH finds them. *)
  let cypher =
    "MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document)\n\
     WHERE td.path = $path AND r.kind IN ['link','embed']\n\
     RETURN r.id AS reference_id, r.kind AS kind, src.path AS source_document_path\n\
     UNION\n\
     MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section)\n\
     WHERE ts.document_path = $path AND r.kind IN ['link','embed']\n\
     RETURN r.id AS reference_id, r.kind AS kind, src.path AS source_document_path\n\
     UNION\n\
     MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block)\n\
     WHERE tb.document_path = $path AND r.kind IN ['link','embed']\n\
     RETURN r.id AS reference_id, r.kind AS kind, src.path AS source_document_path\n\
     ORDER BY source_document_path, reference_id"
  in
  let q =
    Db.Query.raw ~cypher
      ~params:[ Db.Param.string "path" document_path ]
      ~decode:
        Db.Decode.(
          tuple3 (string "reference_id") (string "kind")
            (string "source_document_path"))
      ()
  in
  match Db.Connection.query conn q |> db "graph backlinks" with
  | Error _ as error -> error
  | Ok rows ->
      Ok
        (List.map
           (fun (reference_id, kind, source_document_path) ->
             Output.Json.Object
               [
                 ("reference_id", Output.Json.String reference_id);
                 ("kind", Output.Json.String kind);
                 ( "source_document_path",
                   Output.Json.String source_document_path );
               ])
           rows)

let validate_tag tag =
  if tag = "" || String.starts_with ~prefix:"#" tag then
    Error
      (Error.make ~code:Invalid_request ~message:"invalid tag value" ())
  else Ok ()

let tagged_now conn ~tag =
  match validate_tag tag with
  | Error error -> Error (Api error)
  | Ok () ->
    let key = Unicode_string.casefold tag in
    let cypher =
      "MATCH (d:Document)-[:Tagged]->(t:Tag)\n\
       WHERE t.key = $key OR t.key STARTS WITH $prefix\n\
       RETURN DISTINCT d.path AS document_path, t.key AS tag\n\
       ORDER BY document_path, tag"
    in
    let q =
      Db.Query.raw ~cypher
        ~params:
          [
            Db.Param.string "key" key;
            Db.Param.string "prefix" (key ^ "/");
          ]
        ~decode:Db.Decode.(tuple2 (string "document_path") (string "tag"))
        ()
    in
    match Db.Connection.query conn q |> db "graph tagged" with
    | Error _ as error -> error
    | Ok rows ->
        Ok
          (List.map
             (fun (document_path, tag) ->
               Output.Json.Object
                 [
                   ("document_path", Output.Json.String document_path);
                   ("tag", Output.Json.String tag);
                 ])
             rows)

let orphans_now conn =
  (* Ladybug mishandles relationship-type unions + coalesce inside EXISTS, so
     expand ResolvesTo* separately and compare endpoint paths directly. *)
  let cypher =
    "MATCH (d:Document)\n\
     WHERE d.state = 'current'\n\
       AND NOT EXISTS {\n\
         MATCH (d)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document)\n\
         WHERE r.kind IN ['link','embed'] AND td.path <> d.path AND td.state = 'current'\n\
       }\n\
       AND NOT EXISTS {\n\
         MATCH (d)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section)\n\
         WHERE r.kind IN ['link','embed'] AND ts.document_path <> d.path\n\
           AND EXISTS { MATCH (td:Document {path: ts.document_path}) WHERE td.state = 'current' }\n\
       }\n\
       AND NOT EXISTS {\n\
         MATCH (d)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block)\n\
         WHERE r.kind IN ['link','embed'] AND tb.document_path <> d.path\n\
           AND EXISTS { MATCH (td:Document {path: tb.document_path}) WHERE td.state = 'current' }\n\
       }\n\
       AND NOT EXISTS {\n\
         MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document)\n\
         WHERE src.state = 'current' AND r.kind IN ['link','embed']\n\
           AND td.path = d.path AND src.path <> d.path\n\
       }\n\
       AND NOT EXISTS {\n\
         MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section)\n\
         WHERE src.state = 'current' AND r.kind IN ['link','embed']\n\
           AND ts.document_path = d.path AND src.path <> d.path\n\
       }\n\
       AND NOT EXISTS {\n\
         MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block)\n\
         WHERE src.state = 'current' AND r.kind IN ['link','embed']\n\
           AND tb.document_path = d.path AND src.path <> d.path\n\
       }\n\
     RETURN d.path AS document_path ORDER BY document_path"
  in
  let q =
    Db.Query.raw ~cypher ~decode:Db.Decode.(string "document_path") ()
  in
  match Db.Connection.query conn q |> db "graph orphans" with
  | Error _ as error -> error
  | Ok rows ->
      Ok
        (List.map
           (fun document_path ->
             Output.Json.Object
               [ ("document_path", Output.Json.String document_path) ])
           rows)

let max_neighborhood_depth = 10

let neighborhood_edges conn frontier =
  let params =
    [
      Db.Param.list "frontier"
        (List.map (fun path -> Db.Value.String path) frontier);
    ]
  in
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(td:Document)\n\
         WHERE r.kind IN ['link','embed'] AND src.path <> td.path\n\
           AND (src.path IN $frontier OR td.path IN $frontier)\n\
         RETURN DISTINCT src.path AS src, td.path AS dst\n\
         UNION\n\
         MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToSection]->(ts:Section)\n\
         WHERE r.kind IN ['link','embed'] AND src.path <> ts.document_path\n\
           AND (src.path IN $frontier OR ts.document_path IN $frontier)\n\
         RETURN DISTINCT src.path AS src, ts.document_path AS dst\n\
         UNION\n\
         MATCH (src:Document)-[:HasReference]->(r:Reference)-[:ResolvesToBlock]->(tb:Block)\n\
         WHERE r.kind IN ['link','embed'] AND src.path <> tb.document_path\n\
           AND (src.path IN $frontier OR tb.document_path IN $frontier)\n\
         RETURN DISTINCT src.path AS src, tb.document_path AS dst"
      ~params ~decode:Db.Decode.(tuple2 (string "src") (string "dst")) ()
  in
  Db.Connection.query conn q |> db "graph neighborhood frontier"

let neighborhood_now conn ~document_path ~depth =
  if depth <= 0 then
    Error
      (Api
         (Error.make ~code:Invalid_request
            ~message:"depth must be a positive integer" ()))
  else if depth > max_neighborhood_depth then
    Error
      (Api
         (Error.make ~code:Invalid_request
            ~message:
              (Printf.sprintf "depth must not exceed %d" max_neighborhood_depth)
            ()))
  else
    let dist = Hashtbl.create 64 in
    Hashtbl.add dist document_path 0;
    let rec expand distance frontier =
      if distance >= depth || frontier = [] then Ok ()
      else
        match neighborhood_edges conn frontier with
        | Error _ as error -> error
        | Ok edges ->
            let frontier_set = Hashtbl.create (List.length frontier) in
            List.iter (fun path -> Hashtbl.add frontier_set path ()) frontier;
            let next = ref [] in
            let discover path =
              if not (Hashtbl.mem dist path) then (
                Hashtbl.add dist path (distance + 1);
                next := path :: !next)
            in
            List.iter
              (fun (src, dst) ->
                if Hashtbl.mem frontier_set src then discover dst;
                if Hashtbl.mem frontier_set dst then discover src)
              edges;
            expand (distance + 1) !next
    in
    match expand 0 [ document_path ] with
    | Error _ as error -> error
    | Ok () ->
        let rows =
          Hashtbl.fold (fun path distance acc -> (path, distance) :: acc) dist []
          |> List.sort (fun (p1, d1) (p2, d2) ->
                 match Int.compare d1 d2 with
                 | 0 -> String.compare p1 p2
                 | order -> order)
        in
        Ok
          (List.map
             (fun (document_path, distance) ->
               Output.Json.Object
                 [
                   ("document_path", Output.Json.String document_path);
                   ("distance", Output.Json.Int distance);
                 ])
             rows)

let links conn ~document_path =
  Eta.Effect.sync_result (fun () -> links_now conn ~document_path)
  |> Eta.Effect.named "nema.graph.links"

let backlinks conn ~document_path =
  Eta.Effect.sync_result (fun () -> backlinks_now conn ~document_path)
  |> Eta.Effect.named "nema.graph.backlinks"

let tagged conn ~tag =
  Eta.Effect.sync_result (fun () -> tagged_now conn ~tag)
  |> Eta.Effect.named "nema.graph.tagged"

let orphans conn =
  Eta.Effect.sync_result (fun () -> orphans_now conn)
  |> Eta.Effect.named "nema.graph.orphans"

let neighborhood conn ~document_path ~depth =
  Eta.Effect.sync_result (fun () ->
      neighborhood_now conn ~document_path ~depth)
  |> Eta.Effect.named "nema.graph.neighborhood"
