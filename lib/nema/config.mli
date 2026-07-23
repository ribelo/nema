type bind = private {
  host : string;
  port : int;
}

type embedding = private {
  model : string;
  dimensions : int;
  quiet_period_seconds : int;
}

type t = private {
  vault : string;
  bind : bind;
  embedding : embedding;
}

type error =
  | Parse_error of { source : string; line : int; column : int; message : string }
  | Type_error of { key : string; expected : string; actual : string }
  | Unknown_key of string
  | Duplicate_key of { key : string; expected : string }
  | Invalid_value of { key : string; message : string }
  | Io_error of string
  | Already_initialized of string
  | Missing_config of string

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val default_bind : bind
val default_embedding : embedding
val make_bind : host:string -> port:int -> (bind, error) result

val make_embedding :
  model:string ->
  dimensions:int ->
  quiet_period_seconds:int ->
  (embedding, error) result

val default_config_toml : vault:string -> string
val make : vault:string -> bind:bind -> embedding:embedding -> (t, error) result

val load : unit -> (t, error) Eta.Effect.t
val load_file : string -> (t, error) Eta.Effect.t
val init : absolute_vault_path:string -> (string, error) Eta.Effect.t
val base_url : t -> string
