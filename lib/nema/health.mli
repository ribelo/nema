type worker_state =
  | Idle
  | Waiting
  | Running
  | Backoff
  | Unavailable

type corpus_status = Corpus_healthy | Corpus_degraded | Corpus_unavailable
type watcher_status = Watcher_healthy | Watcher_degraded

type embedding_status =
  | Embedding_ready
  | Embedding_incomplete
  | Embedding_unavailable

type check_status = Check_healthy | Check_unhealthy | Check_skipped
type check_severity = Severity_error | Severity_warning | Severity_info

type t = private {
  pid : int;
  instance_id : string;
  ready : bool;
  corpus_status : corpus_status;
  generation : int64;
  current_documents : int;
  stale_documents : int;
  unindexed_documents : int;
  corpus_last_error : string option;
  watcher_status : watcher_status;
  watcher_last_event_at : string option;
  watcher_last_error : string option;
  embedding_status : embedding_status;
  covered_chunks : int;
  total_chunks : int;
  queue_size : int;
  worker_state : worker_state;
  next_batch_at : string option;
  embedding_last_error : string option;
  checks : Output.Json.t list;
}

type observation

val observe : Db.Connection.t -> observation * string list
(** Best-effort independent reads of health facts that may remain available in
    a partial schema. Every failed read is returned for mandatory logging. *)

val worker_state_to_string : worker_state -> string
val corpus_status_to_string : corpus_status -> string
val watcher_status_to_string : watcher_status -> string
val embedding_status_to_string : embedding_status -> string
val check_status_to_string : check_status -> string
val check_severity_to_string : check_severity -> string
val to_json : t -> Output.Json.t

val unavailable :
  ?previous:t ->
  ?observation:observation ->
  pid:int ->
  instance_id:string ->
  unindexed_documents:int ->
  watcher_status:watcher_status ->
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
    snapshot and best-effort observation contribute database-backed count fields;
    [unindexed_documents], readiness, and availability always report current
    Service state. *)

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
  watcher_status:watcher_status ->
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
