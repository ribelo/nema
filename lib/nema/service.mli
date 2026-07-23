type t

type effect_runner = {
  run : 'a. ('a, Query_embed.error) Eta.Effect.t -> ('a, Query_embed.error) result;
  run_cypher : 'a. ('a, Cypher.error) Eta.Effect.t -> ('a, Cypher.error) result;
}

type planner_runner = { run : 'a. (unit -> 'a) -> 'a }

type work_observer = {
  run : 'a. name:string -> attrs:(string * string) list -> (unit -> 'a) -> 'a;
}

val create :
  config:Config.t ->
  conn:Db.Connection.t ->
  embedding_compatible:bool ->
  persisted_state:Service_state.t ->
  ?rebuild_required:string ->
  instance_id:string ->
  base_url:string ->
  unit ->
  t

val close : t -> unit
(** Release Service-owned runtime resources. Does not close the caller-owned
    database connection. *)

val set_http_client : t -> Eta_http.Client.t -> unit
val set_effect_runner : t -> effect_runner -> unit
val set_planner_runner : t -> planner_runner -> unit
val set_work_observer : t -> work_observer -> unit
val set_monotonic_clock : t -> _ Eio.Time.Mono.t -> unit
val ready : t -> bool
val instance_id : t -> string
val base_url : t -> string
val pid : t -> int
val new_instance_id : unit -> string

val startup_reconcile : t -> (unit, string) result
val resume_pending_jobs : t -> unit
val resume_pending_rebuild : t -> unit
(** Resume a Rebuild that must finish before the Service begins accepting
    queries. Pending Sync work is left to background maintenance. *)
val set_ready : t -> bool -> unit
val handler : t -> Eta_http.Server.handler

val accept_sync : t -> (Service_state.job, Error.t) result
val accept_rebuild : t -> (Service_state.job, Error.t) result
val job_status :
  t -> kind:Service_state.job_kind -> id:string -> (Service_state.job, Error.t) result

val health : t -> (Health.t, string) result
val run_maintenance_once : t -> unit
val process_embeddings_once : t -> bypass_quiet:bool -> unit
val run_background :
  t -> mono_clock:_ Eio.Time.Mono.t -> stop:unit Eio.Promise.t -> unit
val interrupt : t -> unit

(** Record a watcher event (path change or overflow) for coalesced reconcile. *)
val observe_watch_event : t -> Watcher.event -> unit
