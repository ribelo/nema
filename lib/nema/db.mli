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

val close_connection : Connection.t -> unit
(** Close the connection and its underlying database so the path can be
    reopened in-process. *)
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

val checkpoint : Connection.t -> (unit, error) result
(** Persist the committed publication before it is exposed as complete. *)

val with_checkpoint_on_commit :
  Connection.t ->
  operation:string ->
  (unit -> ('a, Eta_ladybug.error) result) ->
  ('a, Eta_ladybug.error) result
(** Run one transaction with Ladybug's commit threshold lowered so the commit
    includes its checkpoint. The normal threshold is restored afterward. *)

val rebuild_schema_in_place :
  Connection.t -> embedding_config:Embedding_config.t -> (unit, error) result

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

val cypher_value_to_json :
  ?pk_by_id:(int64, Output.Json.t) Hashtbl.t -> Value.t -> Output.Json.t
(** Encode one Ladybug value for Cypher JSON. Relationship [source]/[target]
    are endpoint primary-key values resolved from [pk_by_id] and any nodes
    present in the same value. *)

val cypher_row_to_json :
  ?pk_by_id:(int64, Output.Json.t) Hashtbl.t ->
  (string * Value.t) list ->
  (Output.Json.t, error) result
(** Encode one Cypher result row. Nodes in the row and optional [pk_by_id]
    supply primary-key resolution for relationship endpoints (cyph-tag2). *)

val rows_need_endpoint_index : (string * Value.t) list list -> bool
(** True when any returned row contains a relationship that needs endpoint
    primary-key resolution. *)

val load_primary_key_index :
  Connection.t -> ((int64, Output.Json.t) Hashtbl.t, error) result
(** Load every node primary key keyed by packed Ladybug internal id. *)
val quote_float : float -> (string, string) result
val vector_literal : float list -> (string, string) result
