(** Nema's LadybugDB boundary. *)

module Value = Eta_ladybug.Value
module Row = Eta_ladybug.Row
module Param = Eta_ladybug.Param
module Decode = Eta_ladybug.Decode
module Expr = Eta_ladybug.Expr
module Pattern = Eta_ladybug.Pattern
module Query = Eta_ladybug.Query
module Extension = Eta_ladybug.Extension
module Database = Eta_ladybug.Database
module Connection = Eta_ladybug.Connection
module Pool = Eta_ladybug.Pool

type error =
  | Ladybug of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Schema_mismatch of string
  | Bootstrap_failed of {
      statement : string;
      cause : Eta_ladybug.error;
    }
  | Rebuild_required of string

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val ensure_extensions : Connection.t -> Extension.official list -> (unit, error) result
val open_fresh :
  path:string ->
  embedding_config:Embedding_config.t ->
  (Connection.t, error) result
type open_status = {
  conn : Connection.t;
  embedding_compatible : bool;
  rebuild_required : string option;
}
(** [rebuild_required] is [Some reason] when the stored schema is incompatible.
    The connection remains open so the Service can accept [POST /rebuild]. *)

val open_existing :
  path:string ->
  embedding_config:Embedding_config.t ->
  (open_status, error) result
(** [embedding_compatible] is false when embedding config hash differs or rebuild
    is required. *)

val value_to_json : Value.t -> Output.Json.t
val cypher_value_to_json : Value.t -> Output.Json.t
(** Encode one Ladybug value for Cypher JSON. Relationship [source]/[target]
    are endpoint primary-key values when the corresponding nodes are present in
    the same value (e.g. a path). *)

val cypher_row_to_json : (string * Value.t) list -> Output.Json.t
(** Encode one Cypher result row. Nodes anywhere in the row supply primary-key
    resolution for relationship endpoints in that row (cyph-tag2). *)
val quote_float : float -> (string, string) result
val vector_literal : float list -> (string, string) result
