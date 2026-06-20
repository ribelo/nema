(** Nema's LadybugDB boundary.

    Product code imports this module instead of [Eta_ladybug] directly. *)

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

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val ensure_extensions : Connection.t -> Extension.official list -> (unit, error) result
val open_fresh :
  path:string ->
  config:Config.t ->
  embedding_config:Embedding_config.t ->
  index_rules_hash:string ->
  (Connection.t, error) result

val value_to_json : Value.t -> Output.Json.t

val quote_float : float -> (string, string) result
val vector_literal : float list -> (string, string) result

val open_vault :
  path:string ->
  embedding_config:Embedding_config.t ->
  index_rules_hash:string ->
  (Connection.t, error) result
