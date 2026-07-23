type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | File_error of string
  | Corrupt_state of string
  | Parse_error of {
      path : string;
      cause : Parse_error.t;
    }

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

type structural_summary = {
  documents_added : int;
  documents_updated : int;
  documents_deleted : int;
  documents_failed : int;
  documents_indexed : int;
  sections_indexed : int;
  search_chunks_indexed : int;
  generation : int64;
  failures : (string * string) list;
}

type structural_change =
  | Upsert of Project.t
  | Mark_stale of string
  | Delete of string

val publish_structural :
  Db.Connection.t ->
  embedding_config:Embedding_config.t ->
  now:float ->
  changes:structural_change list ->
  tag_displays:(string * string option) list ->
  force_generation_bump:bool ->
  ((int64 * Resolve.index), error) result
(** Atomically apply structural changes, reconcile tag display winners, resolve
    references, and publish one Corpus generation. *)

val read_document_hashes :
  Db.Connection.t -> ((string * string * string) list, error) result
(** [(path, content_hash, state)] *)

val read_document_sources :
  Db.Connection.t -> ((string * string) list, error) result
(** Committed [(path, source)] rows ordered by normalized Vault path. *)

val reconcile_tag_displays :
  Db.Connection.t -> (string * string option) list -> (unit, error) result
(** Set deterministic display winners and delete tags with no occurrences. *)

val delete_document : Db.Connection.t -> path:string -> (unit, error) result

val upsert_document :
  Db.Connection.t ->
  embedding_config:Embedding_config.t ->
  now:float ->
  Project.t ->
  (unit, error) result

val mark_stale : Db.Connection.t -> path:string -> (unit, error) result

val resolve_all_references : Db.Connection.t -> (unit, error) result
val load_resolve_index : Db.Connection.t -> (Resolve.index, error) result

val bump_generation :
  Db.Connection.t -> from_generation:int64 -> (int64, error) result

val read_generation : Db.Connection.t -> (int64, error) result

val generation_still_current :
  generation_at_prepare:int64 option -> generation_now:int64 option -> bool
(** False when a prepared embedding batch targets a superseded Corpus generation. *)

type embedding_publication = Incomplete | Ready of int64

type meta = {
  corpus_generation : int64;
  embedding_config_hash : string;
  embedding : embedding_publication;
}

val set_embedding_publication :
  Db.Connection.t -> embedding_publication -> (unit, error) result

val read_meta :
  Db.Connection.t ->
  (meta, error) result

val embedding_coverage : Db.Connection.t -> (int * int, error) result
(** covered, total *)

val verify_embedding_ready :
  Db.Connection.t ->
  expected_config_hash:string ->
  (int64, error) result
(** Under caller-held publication gate: if every SearchChunk has a non-null
    embedding exactly matching an EmbeddingCache row for its key and the live
    config hash, returns the corpus generation to publish as
    embedding_generation. Otherwise [Error]. *)

val materialize_cached_embeddings : Db.Connection.t -> (int, error) result
(** Transactionally attach cached vectors to current SearchChunks that still
    have null embeddings. The caller must hold the exclusive publication gate. *)

val pending_embeddings :
  Db.Connection.t ->
  quiet_period_seconds:int ->
  bypass_quiet:bool ->
  now:float ->
  ((string * string * string) list, error) result
(** [(search_chunk_id, embedding_key, search_text)] *)

val queued_embedding_demand :
  Db.Connection.t ->
  quiet_period_seconds:int ->
  now:float ->
  (int * int * float option, error) result
(** [(eligible_count, waiting_quiet_count, next_eligible_at)] for chunks missing
    embeddings. [next_eligible_at] is a Unix timestamp for the earliest queued
    chunk still inside its quiet period. *)

val publish_embeddings :
  Db.Connection.t ->
  embedding_config:Embedding_config.t ->
  items:(string * string * float list) list ->
  (unit, error) result
(** [(search_chunk_id, embedding_key, vector)] *)

type embedding_batch_publication = Published | Superseded

val publish_embedding_batch :
  Db.Connection.t ->
  embedding_config:Embedding_config.t ->
  generation_at_prepare:int64 ->
  items:(string * string * float list) list ->
  (embedding_batch_publication, error) result
(** Under the caller-held publication gate, atomically publish a prepared batch
    only when its Corpus generation is still current. *)
