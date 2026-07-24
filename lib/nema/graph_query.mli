type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Api of Error.t

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val validate_tag : string -> (unit, Error.t) result

type target =
  | Unresolved
  | Document of string
  | Section of { document_path : string; section_id : string }
  | Block of { document_path : string; block_id : string }

type link = {
  reference_id : string;
  kind : string;
  raw_target : string;
  target : target;
}

type backlink = {
  reference_id : string;
  kind : string;
  source_document_path : string;
}

type tagged = { document_path : string; tag : string }
type orphan = { document_path : string }
type neighbor = { document_path : string; distance : int }

val links :
  Db.Connection.t ->
  document_path:string ->
  (link list, error) Eta.Effect.t
val backlinks :
  Db.Connection.t ->
  document_path:string ->
  (backlink list, error) Eta.Effect.t
val tagged :
  Db.Connection.t -> tag:string -> (tagged list, error) Eta.Effect.t
val orphans : Db.Connection.t -> (orphan list, error) Eta.Effect.t
val neighborhood :
  Db.Connection.t ->
  document_path:string ->
  depth:int ->
  (neighbor list, error) Eta.Effect.t
