(** Public HTTP/CLI error contract. *)

type code =
  | Invalid_request
  | Not_found
  | Ambiguous_reference
  | Cypher_not_read_only
  | Cypher_timeout
  | Embedding_incomplete
  | Embedding_provider_unavailable
  | Rebuild_required
  | Rebuild_in_progress
  | Service_unavailable
  | Internal_error

type t = {
  code : code;
  message : string;
  details : Output.Json.t;
}

val code_to_string : code -> string
val http_status : code -> int
val cli_exit : code -> int
val exit_status : code -> Output.Exit.t
val make : ?details:Output.Json.t -> code:code -> message:string -> unit -> t
val to_json : t -> Output.Json.t
val envelope : t -> Output.Json.t
val of_json : Output.Json.t -> (t, string) result
