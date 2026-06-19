type severity = Info | Warning | Error
type status = Pass | Fail | Unknown

type check = {
  id : string;
  severity : severity;
  status : status;
  message : string;
  remediation : string option;
}

let make ?remediation ~id ~severity ~status ~message () =
  { id; severity; status; message; remediation }

let severity_to_string = function
  | Info -> "info"
  | Warning -> "warning"
  | Error -> "error"

let status_to_string = function
  | Pass -> "pass"
  | Fail -> "fail"
  | Unknown -> "unknown"

let check_to_json check =
  let fields =
    [
      ("id", Output.Json.String check.id);
      ("severity", String (severity_to_string check.severity));
      ("status", String (status_to_string check.status));
      ("message", String check.message);
    ]
  in
  let fields =
    match check.remediation with
    | None -> fields
    | Some remediation -> fields @ [ ("remediation", String remediation) ]
  in
  Output.Json.Object fields

let checks_to_json checks = Output.Json.List (List.map check_to_json checks)

let int_query_result conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(int "count") ())
  |> Result.map (function [ value ] -> Some (Int64.to_int value) | _ -> None)

let section_embedding_coverage conn (config : Embedding_config.t) =
  let ( let* ) = Result.bind in
  let* section_rows =
    Db.Connection.query conn
      (Db.Query.raw
         ~cypher:
           "MATCH (s:Section) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id AS id, s.content_hash AS content_hash"
         ~decode:Db.Decode.(tuple2 (string "id") (string "content_hash"))
         ())
  in
  let* rows =
    Db.Connection.query conn
      (Db.Query.raw
         ~cypher:
           "MATCH (e:SectionEmbedding) RETURN e.id, e.content_hash, e.embedding_config_hash"
         ~decode:
           Db.Decode.(
             tuple2 (string "e.id")
               (tuple2 (value "e.content_hash")
                  (value "e.embedding_config_hash")))
         ())
  in
  let embeddings = Hashtbl.create (List.length rows) in
  List.iter
    (fun (id, metadata) -> Hashtbl.replace embeddings id metadata)
    rows;
  let valid =
    section_rows
    |> List.filter (fun (id, content_hash) ->
           match Hashtbl.find_opt embeddings id with
           | Some (Db.Value.String embedding_content_hash, Db.Value.String hash) ->
               String.equal embedding_content_hash content_hash
               && String.equal hash config.hash
           | _ -> false)
    |> List.length
  in
  Ok (List.length section_rows, valid)
