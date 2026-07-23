type t

type runner = {
  run : 'a. ('a, Error.t) Eta.Effect.t -> ('a, Error.t) result;
}

val create : runner:runner -> t

val signal : t -> unit
val observed_generation : t -> int
val wait_for_signal : t -> observed_generation:int -> unit

val accept :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  accepted_at:float ->
  (Service_state.job * bool, Error.t) result

val find_job :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  (Service_state.job option, Error.t) result

val active_job :
  t ->
  kind:Service_state.job_kind ->
  (Service_state.job option, Error.t) result

val next_job :
  t -> ((Service_state.job_kind * Service_state.job) option, Error.t) result

val start :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  started_at:float ->
  (Service_state.job, Error.t) result

val checkpoint_with :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  (Service_state.job -> (int64 * Service_state.summary, string) result) ->
  (Service_state.job, Error.t) result

val checkpoint_running_sync_with :
  t ->
  (Service_state.job -> (int64 * Service_state.summary, string) result) ->
  (bool, Error.t) result

val set_sync_retry :
  t -> retry:Service_state.sync_retry -> (bool, Error.t) result

val clear_sync_retry : t -> (bool, Error.t) result

val mark_rebuild_mutation_started :
  t -> id:string -> (Service_state.job, Error.t) result

val complete :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  finished_at:float ->
  generation:int64 ->
  summary:(Service_state.job -> Service_state.summary) ->
  (Service_state.job, Error.t) result

val fail :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  finished_at:float ->
  generation:(Service_state.job -> int64 option) ->
  summary:(Service_state.job -> Service_state.summary option) ->
  error:Service_state.job_error ->
  operational:Service_state.operational option ->
  (Service_state.job, Error.t) result
