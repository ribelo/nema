type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Api of Error.t
  | Invalid_data of string

type show = {
  path : string;
  frontmatter : Output.Json.t;
  body : string;
}

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val validate_ref : string -> (unit, Error.t) result
val show : Db.Connection.t -> ref:string -> (show, error) Eta.Effect.t
val show_with_index :
  Db.Connection.t -> index:Resolve.index -> ref:string -> (show, error) Eta.Effect.t
val show_to_json : show -> Output.Json.t
