type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val links : Db.Connection.t -> note_id:string -> ((string * string) list, error) result
val backlinks : Db.Connection.t -> note_id:string -> ((string * string) list, error) result
val tagged : Db.Connection.t -> tag:string -> (string list, error) result
val orphans : Db.Connection.t -> unit -> (string list, error) result
val neighborhood : Db.Connection.t -> note_id:string -> depth:int -> ((string * int) list, error) result

