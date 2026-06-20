(** Shared CLI wiring helpers. *)

open Nema

val version : string

val read_file : string -> (string, string) result
val mkdir_p : string -> unit
val normalize_path : string -> string
val db_path : string -> string

val is_lock_error : string -> bool
val with_lock_file :
  string -> (unit -> ('a, string) result) -> ('a, string) result

val remove_database_artifacts : string -> unit
val write_readme : string -> unit
val write_default_config : string -> unit

val install_skills : dir:string -> (string list, string) result

val vault_selection : string option -> bool -> Vault.selection
val resolve_init_root : string option -> bool -> string option -> (string, string) result

val with_conn_close : Db.Connection.t -> (unit -> 'a) -> 'a

type vault_error = [
  | `Error of string
  | `Exit of int * string
]

val with_vault :
  string option ->
  bool ->
  (Vault.t -> (int, vault_error) result) ->
  int
val with_vault_conn :
  string option ->
  bool ->
  (Vault.t -> Db.Connection.t -> (int, vault_error) result) ->
  int
val require_embeddings_enabled :
  Vault.t -> string -> (unit, int * string) result
val with_embedded_conn :
  string option ->
  bool ->
  string ->
  (Vault.t -> Db.Connection.t -> float array -> (int, vault_error) result) ->
  int

val run_effect : (Format.formatter -> 'cause -> unit) -> ('a, 'cause) Eta.Effect.t -> ('a, string) result
val run_embedding_phase :
  Db.Connection.t -> Vault.t -> string -> (Indexer.embedding_summary, string) result
val embed_query : Vault.t -> string -> string -> (float array, string) result

val validate_search_args : string -> int -> (unit, string) result
val output_ranked_hits :
  Db.Connection.t ->
  relation_names:string list ->
  backlinks_cap:int ->
  json:bool ->
  pretty:bool ->
  (string * float) list ->
  int

val read_json_argument : string -> (string, 'a) result
val parse_frontmatter_flags :
  string list -> ((string * Note.frontmatter_value) list, string) result
