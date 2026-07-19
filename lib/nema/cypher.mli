type error =
  | Api of Error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val query :
  Db.Connection.t ->
  cypher:string ->
  params:Db.Param.t list ->
  (Output.Json.t list, error) Eta.Effect.t
