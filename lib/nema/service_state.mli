type job_kind = Sync | Rebuild
type job_state = Accepted | Running | Completed | Failed

type job_error = {
  code : string;
  message : string;
  details : Output.Json.t;
}

type sync_summary = {
  generation : int64;
  documents_added : int;
  documents_updated : int;
  documents_deleted : int;
  documents_failed : int;
  embedded_chunks : int;
  total_chunks : int;
}

type rebuild_summary = {
  generation : int64;
  documents_indexed : int;
  documents_failed : int;
  sections_indexed : int;
  search_chunks_indexed : int;
  embedding_queue_size : int;
}

type summary =
  | Sync_summary of sync_summary
  | Rebuild_summary of rebuild_summary

type sync_retry = {
  attempts_in_cycle : int;
  not_before : float;
  retry_after_until : float option;
  bypass_quiet : bool;
  message : string;
}

type operational = Sync_retry of sync_retry | Rebuild_mutation_started

type job

val kind : job -> job_kind
val id : job -> string
val accepted_at : job -> float
val state : job -> job_state
val started_at : job -> float option
val finished_at : job -> float option
val generation : job -> int64 option
val summary : job -> summary option
val error : job -> job_error option
val operational : job -> operational option

type instance = {
  id : string;
  pid : int;
  base_url : string;
  started_at : float;
}

type operation_slot = private {
  active : job option;
  history : job list;
}

type t = private {
  instance : instance option;
  sync : operation_slot;
  rebuild : operation_slot;
}

val accepted_job : kind:job_kind -> id:string -> accepted_at:float -> job

val start_job : started_at:float -> job -> (job, string) result

val checkpoint_job :
  generation:int64 -> summary:summary -> job -> (job, string) result

val complete_job :
  finished_at:float ->
  generation:int64 ->
  summary:summary ->
  job ->
  (job, string) result

val fail_job :
  finished_at:float ->
  generation:int64 option ->
  summary:summary option ->
  error:job_error ->
  operational:operational option ->
  job ->
  (job, string) result

val history_limit : int
val empty : t
val load : unit -> (t, string) result
val save : t -> (unit, string) result
val to_json : t -> Output.Json.t
val job_to_json : job -> Output.Json.t
val job_of_json : Output.Json.t -> (job, string) result
val with_rebuild_mutation_started : job -> (job, string) result
val rebuild_mutation_started : job -> bool
(** The durable in-place mutation marker carried by a running Rebuild or a
    failed Rebuild whose mutation may have left partial derived state. *)

val rebuild_recovery_required : t -> bool
(** True when the newest durable Rebuild evidence says destructive mutation
    began and no later Rebuild completed successfully. *)
val find_job : t -> kind:job_kind -> id:string -> job option
val with_sync_retry : job -> sync_retry -> (job, string) result
val without_operational : job -> (job, string) result
val sync_retry : job -> sync_retry option
val active_job : t -> kind:job_kind -> job option
val next_job : t -> (job_kind * job) option
(** Select the previously running job first. When none is running, select the
    earliest accepted job, preferring Rebuild only for equal timestamps. *)
val trim_history : job list -> job list

val with_instance : instance option -> t -> (t, string) result

val install_active :
  kind:job_kind -> job:job -> t -> (t, string) result
(** Install a validated accepted/running job into an empty slot, or replace the
    same active job after a validated phase transition. *)

val finish_active :
  kind:job_kind -> job:job -> t -> (t, string) result
(** Move the named active job into bounded terminal history. *)

val replace_job :
  kind:job_kind -> job:job -> t -> (t, string) result
(** Replace the same job in its active slot or history without changing its
    placement. *)

val with_history :
  kind:job_kind -> job list -> t -> (t, string) result
(** Construct validated durable history, primarily for state restoration. *)

(** True when health identity matches the persisted instance registry. *)
val identity_matches :
  instance -> instance_id:string -> pid:int -> bool
