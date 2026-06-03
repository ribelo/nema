type error =
  | Mutating_keyword of string
  | Missing_return
  | Empty_return_item
  | Unsupported_return of string
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val validate_read_only : string -> (unit, error) result
val return_columns : string -> (string list, error) result

val query :
  Db.Connection.t ->
  cypher:string ->
  params:Db.Param.t list ->
  (Db.Row.t list, error) result
