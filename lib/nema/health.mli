type severity = Info | Warning | Error
type status = Pass | Fail | Unknown

type check = {
  id : string;
  severity : severity;
  status : status;
  message : string;
  remediation : string option;
}

val make :
  ?remediation:string ->
  id:string ->
  severity:severity ->
  status:status ->
  message:string ->
  unit ->
  check

val severity_to_string : severity -> string
val status_to_string : status -> string
val check_to_json : check -> Output.Json.t
val checks_to_json : check list -> Output.Json.t

val int_query_result :
  Db.Connection.t -> string -> (int option, Eta_ladybug.error) result

val section_embedding_coverage :
  Db.Connection.t -> Embedding_config.t -> (int * int, Eta_ladybug.error) result
