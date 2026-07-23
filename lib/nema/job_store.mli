type t

val create : unit -> t

val accept :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  accepted_at:float ->
  (Service_state.job * bool, Error.t) Eta.Effect.t
(** Return the existing active job and [false], or durably accept the supplied
    identity and return [true]. *)

val find_job :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  (Service_state.job option, Error.t) Eta.Effect.t

val active_job :
  t ->
  kind:Service_state.job_kind ->
  (Service_state.job option, Error.t) Eta.Effect.t

val next_job :
  t -> ((Service_state.job_kind * Service_state.job) option, Error.t) Eta.Effect.t

val start :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  started_at:float ->
  (Service_state.job, Error.t) Eta.Effect.t

val checkpoint_with :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  (Service_state.job -> (int64 * Service_state.summary, string) result) ->
  (Service_state.job, Error.t) Eta.Effect.t

val checkpoint_running_sync_with :
  t ->
  (Service_state.job -> (int64 * Service_state.summary, string) result) ->
  (bool, Error.t) Eta.Effect.t

val set_sync_retry :
  t -> retry:Service_state.sync_retry -> (bool, Error.t) Eta.Effect.t

val clear_sync_retry : t -> (bool, Error.t) Eta.Effect.t

val mark_rebuild_mutation_started :
  t -> id:string -> (Service_state.job, Error.t) Eta.Effect.t

val complete :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  finished_at:float ->
  generation:int64 ->
  summary:(Service_state.job -> Service_state.summary) ->
  (Service_state.job, Error.t) Eta.Effect.t

val fail :
  t ->
  kind:Service_state.job_kind ->
  id:string ->
  finished_at:float ->
  generation:(Service_state.job -> int64 option) ->
  summary:(Service_state.job -> Service_state.summary option) ->
  error:Service_state.job_error ->
  operational:Service_state.operational option ->
  (Service_state.job, Error.t) Eta.Effect.t
