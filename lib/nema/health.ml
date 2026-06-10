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
  Db.Connection.query conn
    (Db.Query.raw
       ~cypher:
         "MATCH (s:Section) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.embedding_config_hash"
       ~decode:Db.Decode.(value "s.embedding_config_hash")
       ())
  |> Result.map (fun hashes ->
         let valid =
           hashes
           |> List.filter (function
                | Db.Value.String hash -> String.equal hash config.hash
                | _ -> false)
           |> List.length
         in
         (List.length hashes, valid))
