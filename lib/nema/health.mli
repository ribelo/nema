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

val compact_json : Output.Json.t -> Output.Json.t
(** Drop the full [checks] array for compact CLI status output. *)

val collect :
  Db.Connection.t ->
  pid:int ->
  instance_id:string ->
  ready:bool ->
  watcher_status:string ->
  watcher_last_event_at:string option ->
  watcher_last_error:string option ->
  worker_state:worker_state ->
  queue_size:int ->
  next_batch_at:string option ->
  embedding_last_error:string option ->
  embedding_compatible:bool ->
  unindexed_errors:(string * string) list ->
  corpus_last_error:string option ->
  ?vault_unavailable:bool ->
  ?rebuild_required:string ->
  unit ->
  (t, string) result
