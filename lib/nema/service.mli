type t
type startup_state = Service_state.t

module Job : sig
  type t = Service_state.job
  type kind = Service_state.job_kind = Sync | Rebuild
  type state = Service_state.job_state = Accepted | Running | Completed | Failed

  val id : t -> string
  val state : t -> state
  val to_json : t -> Output.Json.t
end

type effect_runner = {
  run : 'a. ('a, Query_embed.error) Eta.Effect.t -> ('a, Query_embed.error) result;
  run_io : 'a 'error. ('a, 'error) Eta.Effect.t -> ('a, 'error) result;
}

type planner_runner = { run : 'a. (unit -> 'a) -> 'a }

type embedding_provider =
  | Provider_unavailable of string
  | Openrouter of {
      api_key : Eta_ai.api_key;
      http : Eta_http.Client.t;
    }

type runtime = {
  effects : effect_runner;
  planner : planner_runner;
  now_mono : unit -> float;
  embedding_provider : embedding_provider;
}

type work_observer = {
  run : 'a. name:string -> attrs:(string * string) list -> (unit -> 'a) -> 'a;
}

val create :
  config:Config.t ->
  conn:Db.Connection.t ->
  embedding_compatible:bool ->
  persisted_state:startup_state ->
  ?rebuild_required:string ->
  instance_id:string ->
  base_url:string ->
  runtime:runtime ->
  work_observer:work_observer ->
  unit ->
  t

val close : t -> unit
(** Release Service-owned runtime resources. Does not close the caller-owned
    database connection. *)

val ready : t -> bool
val instance_id : t -> string
val base_url : t -> string
val pid : t -> int
val new_instance_id : unit -> (string, string) Eta.Effect.t
val load_startup_state : unit -> (startup_state, string) Eta.Effect.t

val startup_reconcile : t -> (unit, string) result
val resume_pending_jobs : t -> unit
val resume_pending_rebuild : t -> unit
(** Resume a Rebuild that must finish before the Service begins accepting
    queries. Pending Sync work is left to background maintenance. *)
val handler : t -> Eta_http.Server.handler

val accept_sync : t -> (Job.t, Error.t) result
val accept_rebuild : t -> (Job.t, Error.t) result
val job_status :
  t -> kind:Job.kind -> id:string -> (Job.t, Error.t) result

val health : t -> (Health.t, string) result
val run_maintenance_once : t -> unit
val process_embeddings_once : t -> bypass_quiet:bool -> unit
val run_background :
  t -> mono_clock:_ Eio.Time.Mono.t -> stop:unit Eio.Promise.t -> unit
val interrupt : t -> unit

(** Record a watcher event (path change or overflow) for coalesced reconcile. *)
val observe_watch_event : t -> Watcher.event -> unit
