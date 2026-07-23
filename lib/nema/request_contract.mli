val validate_object_members :
  allowed:string list -> Output.Json.t -> (Output.Json.t, Error.t) result

val field : string -> Output.Json.t -> Output.Json.t option

val require_string :
  Output.Json.t -> string -> (string, Error.t) result

val optional_positive_int :
  Output.Json.t -> string -> default:int -> (int, Error.t) result

val cypher_params : Output.Json.t -> (Db.Param.t list, Error.t) result
val require_empty_object : Output.Json.t -> (unit, Error.t) result
