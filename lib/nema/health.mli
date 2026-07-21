type worker_state =
  | Idle
  | Waiting
  | Running
  | Backoff
  | Unavailable

type t = {
  pid : int;
  instance_id : string;
  ready : bool;
  corpus_status : string;
  generation : int64;
  current_documents : int;
  stale_documents : int;
  unindexed_documents : int;
  corpus_last_error : string option;
  watcher_status : string;
  watcher_last_event_at : string option;
  watcher_last_error : string option;
  embedding_status : string;
  covered_chunks : int;
  total_chunks : int;
  queue_size : int;
  worker_state : worker_state;
  next_batch_at : string option;
  embedding_last_error : string option;
  checks : Output.Json.t list;
}

val worker_state_to_string : worker_state -> string
val to_json : t -> Output.Json.t

val unavailable :
  ?previous:t ->
  pid:int ->
  instance_id:string ->
  watcher_status:string ->
  watcher_last_event_at:string option ->
  watcher_last_error:string option ->
  worker_state:worker_state ->
  next_batch_at:string option ->
  embedding_last_error:string option ->
  check_id:string ->
  reason:string ->
  unit ->
  t
(** Construct an exact health response without reading the database. A previous
    snapshot contributes only last-known generation and count fields; readiness
    and availability are always reported from the current failure. *)

val compact_json : Output.Json.t -> Output.Json.t
(** Drop the full [checks] array for compact CLI status output. *)

val decode_instance_status :
  Output.Json.t -> ((int * string * bool), string) result
(** Decode the process identity and structural-readiness fields required by
    lifecycle commands. *)

val matches_ready_instance :
  expected_pid:int -> expected_instance_id:string -> Output.Json.t -> bool
(** Whether a health response proves the expected Service identity and
    structural readiness. Embedding readiness is deliberately irrelevant. *)

val collect :
  Db.Connection.t ->
  pid:int ->
  instance_id:string ->
  ready:bool ->
  watcher_status:string ->
  watcher_last_event_at:string option ->
  watcher_last_error:string option ->
  worker_state:worker_state ->
  next_batch_at:string option ->
  embedding_last_error:string option ->
  embedding_compatible:bool ->
  unindexed_documents:int ->
  reconciliation_errors:(string * string) list ->
  corpus_last_error:string option ->
  ?vault_unavailable:bool ->
  ?rebuild_required:string ->
  unit ->
  (t, string) result
