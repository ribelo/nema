type database_lock

type readiness_error =
  | No_registered_service
  | Readiness_unavailable of string
  | Readiness_rebuild_required of string
  | Invalid_readiness_state of string
  | Identity_verification_failed of string
  | Readiness_http_error of Error.t

type inspection = {
  process_alive : bool;
  http_healthy : bool;
  identity_matches : bool;
  health : Output.Json.t;
  problem : readiness_error option;
}

type health_request =
  base_url:string -> max_time:float -> (int * string, string) result

val readiness_error_message : readiness_error -> string
val readiness_error_exit : readiness_error -> int

val load_base_url : unit -> (string, string) Eta.Effect.t

val register_current_instance :
  instance_id:string ->
  base_url:string ->
  (Service.startup_state * bool, string) Eta.Effect.t
(** Atomically register this process and return the durable startup state plus
    whether a pending Rebuild must resume before ordinary startup reconcile. *)

val open_database : Config.t -> (Db.open_status, Db.error) Eta.Effect.t
val close_database : Db.Connection.t -> (unit, string) Eta.Effect.t

val acquire_database_lock : unit -> (database_lock, string) Eta.Effect.t
val release_database_lock : database_lock -> (unit, string) Eta.Effect.t
val prepare_daemon_log : unit -> (string, string) Eta.Effect.t

val spawn_daemon : executable:string -> log_path:string -> (int, string) Eta.Effect.t

val start_daemon :
  get_health:health_request ->
  executable:string ->
  base_url:string ->
  (int, readiness_error) Eta.Effect.t
(** Spawn and identity-verify a daemon. A daemon reporting Rebuild-required is
    deliberately left running; every other readiness failure terminates only
    the directly spawned child before returning. *)

val wait_for_ready_instance :
  get_health:health_request ->
  base_url:string ->
  expected_pid:int ->
  (unit, readiness_error) Eta.Effect.t

val terminate_spawned_child : int -> (unit, string) Eta.Effect.t

val inspect_registered :
  get_health:health_request -> (inspection, readiness_error) Eta.Effect.t

val stop_registered :
  get_health:health_request -> wait_for_exit:bool -> (unit, readiness_error) Eta.Effect.t
