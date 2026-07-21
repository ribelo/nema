val validate : path:string -> status:int -> Output.Json.t -> (unit, string) result
(** Validate the successful response body for a CLI endpoint. *)

type health_response = {
  body : Output.Json.t;
  pid : int;
  instance_id : string;
  ready : bool;
}

type health_response_error =
  | Http_error of Error.t
  | Invalid_response of string

val decode_health_response :
  status:int ->
  Output.Json.t ->
  (health_response, health_response_error) result
(** Decode a lifecycle [GET /health] response. Successful identity fields are
    returned only after the complete health response contract is validated. *)

val decode_health_response_body :
  status:int -> string -> (health_response, health_response_error) result
(** Parse and decode a lifecycle [GET /health] response body. *)
