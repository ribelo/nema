type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Api of Error.t

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val validate_tag : string -> (unit, Error.t) result

val links :
  Db.Connection.t ->
  document_path:string ->
  (Output.Json.t list, error) Eta.Effect.t
val backlinks :
  Db.Connection.t ->
  document_path:string ->
  (Output.Json.t list, error) Eta.Effect.t
val tagged :
  Db.Connection.t -> tag:string -> (Output.Json.t list, error) Eta.Effect.t
val orphans : Db.Connection.t -> (Output.Json.t list, error) Eta.Effect.t
val neighborhood :
  Db.Connection.t ->
  document_path:string ->
  depth:int ->
  (Output.Json.t list, error) Eta.Effect.t
