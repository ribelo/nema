type error =
  | File_error of string
  | Parse_error of Parse_error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Embedding_error of string
  | Duplicate_note_id of {
      id : string;
      existing_path : string;
      new_path : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

val pp_error : Format.formatter -> error -> unit

type summary = {
  files_scanned : int;
  files_indexed : int;
  files_skipped : int;
  files_deleted : int;
  files_failed : int;
}

type drift_summary = {
  files_scanned : int;
  files_current : int;
  files_new : int;
  files_changed : int;
  files_deleted : int;
  files_failed : int;
}

type embedding_summary = {
  sections_scanned : int;
  sections_embedded : int;
  sections_skipped : int;
  sections_failed : int;
}

type embedding_provider = {
  model_id : string;
  dimensions : int;
  config_hash : string;
  embed : string list -> (float list list, error) Eta.Effect.t;
}

val index_file : Db.Connection.t -> vault:Vault.t -> path:string -> (unit, error) Eta.Effect.t
val check_vault : Db.Connection.t -> vault:Vault.t -> (drift_summary, error) Eta.Effect.t
val drift_stale : drift_summary -> bool
val index_vault : Db.Connection.t -> vault:Vault.t -> force:bool -> (summary, error) Eta.Effect.t
val embed_pending :
  Db.Connection.t ->
  workspace_root:string ->
  embedding_provider ->
  ?batch_size:int ->
  ?concurrency:int ->
  unit ->
  (embedding_summary, error) Eta.Effect.t

val openrouter_embedding_provider :
  Eta_http.Client.t ->
  api_key:Eta_ai.api_key ->
  model_id:string ->
  dimensions:int ->
  embedding_provider
