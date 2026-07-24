type database_lock = Unix.file_descr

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

let readiness_error_message = function
  | No_registered_service -> "no running service is registered"
  | Readiness_unavailable message
  | Readiness_rebuild_required message
  | Invalid_readiness_state message
  | Identity_verification_failed message ->
      message
  | Readiness_http_error error -> error.message

let readiness_error_exit = function
  | No_registered_service | Identity_verification_failed _ -> 64
  | Readiness_unavailable _ -> 69
  | Readiness_rebuild_required _ -> 65
  | Invalid_readiness_state _ -> 70
  | Readiness_http_error error -> Error.cli_exit error.code

let load_base_url_now () =
  match Service_state.load () with
  | Ok { instance = Some instance; _ } -> Ok instance.base_url
  | Ok { instance = None; _ } -> Error "service is not registered"
  | Error message -> Error ("invalid service state: " ^ message)

let load_base_url () =
  Eta.Effect.sync_result load_base_url_now
  |> Eta.Effect.named "nema.lifecycle.load_base_url"

let register_current_instance_now ~instance_id ~base_url =
  let ( let* ) = Result.bind in
  let* state = Service_state.load () in
  let* state =
    Service_state.with_instance
      (Some
         {
           id = instance_id;
           pid = Unix.getpid ();
           base_url;
           started_at = Time_util.now_unix ();
         })
      state
  in
  let* () = Service_state.save state in
  let rebuild_resumes_first =
    match Service_state.next_job state with
    | Some (Service_state.Rebuild, _) -> true
    | None | Some (Sync, _) -> false
  in
  Ok (state, rebuild_resumes_first)

let register_current_instance ~instance_id ~base_url =
  Eta.Effect.sync_result (fun () ->
      register_current_instance_now ~instance_id ~base_url)
  |> Eta.Effect.named "nema.lifecycle.register_instance"

let open_database config =
  Eta.Effect.sync_result (fun () ->
      Db.open_existing ~path:(Paths.database_path ())
        ~embedding_config:(Embedding_config.of_config config))
  |> Eta.Effect.named "nema.lifecycle.open_database"

let close_database conn =
  Eta.Effect.sync_result (fun () ->
      Db.close_connection conn;
      Ok ())
  |> Eta.Effect.named "nema.lifecycle.close_database"

let acquire_database_lock () =
  Eta.Effect.sync_result Paths.try_acquire_db_lock
  |> Eta.Effect.named "nema.lifecycle.acquire_database_lock"

let release_database_lock lock =
  Eta.Effect.sync_result (fun () -> Paths.release_db_lock lock)
  |> Eta.Effect.named "nema.lifecycle.release_database_lock"

let prepare_daemon_log () =
  Eta.Effect.sync_result Paths.prepare_daemon_log_path
  |> Eta.Effect.named "nema.lifecycle.prepare_daemon_log"

let unix_error_message error operation argument =
  let cause = Unix.error_message error in
  match (operation, argument) with
  | "", "" -> cause
  | operation, "" -> operation ^ ": " ^ cause
  | "", argument -> argument ^ ": " ^ cause
  | operation, argument -> operation ^ " " ^ argument ^ ": " ^ cause

let spawn_daemon_now ~executable ~log_path =
  let guards = ref [] in
  let null = ref None in
  let log = ref None in
  let close descriptor = try Unix.close descriptor with Unix.Unix_error _ -> () in
  let cleanup () =
    List.iter close !guards;
    Option.iter close !null;
    Option.iter close !log
  in
  try
    for _ = 1 to 3 do
      guards := Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 :: !guards
    done;
    let null_fd = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
    null := Some null_fd;
    let log_fd =
      Unix.openfile log_path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ]
        0o600
    in
    log := Some log_fd;
    match Unix.fork () with
    | 0 ->
        ignore (Unix.setsid ());
        List.iter close !guards;
        Unix.dup2 null_fd Unix.stdin;
        Unix.dup2 log_fd Unix.stdout;
        Unix.dup2 log_fd Unix.stderr;
        close null_fd;
        close log_fd;
        (try Unix.execvp executable [| executable; "serve" |]
         with _ -> Unix._exit 127)
    | pid ->
        cleanup ();
        Ok pid
  with
  | Unix.Unix_error (error, operation, argument) ->
      cleanup ();
      Error (unix_error_message error operation argument)

let spawn_daemon ~executable ~log_path =
  Eta.Effect.sync_result (fun () -> spawn_daemon_now ~executable ~log_path)
  |> Eta.Effect.named "nema.lifecycle.spawn_daemon"

let process_status_message = function
  | Unix.WEXITED code -> Printf.sprintf "exited with status %d" code
  | WSIGNALED signal -> Printf.sprintf "was terminated by signal %d" signal
  | WSTOPPED signal -> Printf.sprintf "was stopped by signal %d" signal

let process_is_running pid =
  try
    Unix.kill pid 0;
    true
  with
  | Unix.Unix_error (Unix.ESRCH, _, _) -> false
  | Unix.Unix_error _ -> true

let health_rebuild_required = function
  | Output.Json.Object fields -> (
      match List.assoc_opt "checks" fields with
      | Some (Output.Json.List checks) ->
          List.find_map
            (function
              | Output.Json.Object check -> (
                  match
                    ( List.assoc_opt "id" check,
                      List.assoc_opt "status" check,
                      List.assoc_opt "message" check )
                  with
                  | ( Some (Output.Json.String "schema"),
                      Some (Output.Json.String "unhealthy"),
                      Some (Output.Json.String message) ) ->
                      Some message
                  | _ -> None)
              | _ -> None)
            checks
      | _ -> None)
  | _ -> None

let decode_health ~context status body =
  match Response_contract.decode_health_response_body ~status body with
  | Ok health -> Ok health
  | Error (Response_contract.Invalid_response message) ->
      Error (Invalid_readiness_state (context ^ ": " ^ message))
  | Error (Response_contract.Http_error error) ->
      Error (Readiness_http_error error)

let wait_for_ready_instance_now ~get_health ~base_url ~expected_pid =
  let rec wait () =
    match Unix.waitpid [ Unix.WNOHANG ] expected_pid with
    | pid, status when pid = expected_pid ->
        Error
          (Readiness_unavailable
             ("service process " ^ process_status_message status))
    | 0, _ -> (
        match Service_state.load () with
        | Error message ->
            Error (Invalid_readiness_state ("invalid service state: " ^ message))
        | Ok ({ instance = Some instance; _ } as state)
          when instance.pid = expected_pid && instance.base_url = base_url -> (
            match get_health ~base_url ~max_time:0.25 with
            | Error _ -> retry ()
            | Ok (status, body) -> (
                match decode_health ~context:"invalid service health response" status body with
                | Error error -> Error error
                | Ok health ->
                    if
                      health.ready && health.pid = expected_pid
                      && health.instance_id = instance.id
                    then Ok ()
                    else if
                      health.pid <> expected_pid
                      || health.instance_id <> instance.id
                    then retry ()
                    else
                      let active_rebuild =
                        match state.rebuild.active with
                        | Some job ->
                            Service_state.state job = Service_state.Accepted
                            || Service_state.state job = Service_state.Running
                        | None -> false
                      in
                      (match health_rebuild_required health.body with
                      | Some message when not active_rebuild ->
                          Error (Readiness_rebuild_required message)
                      | None | Some _ -> retry ())))
        | Ok _ -> retry ())
    | _ -> retry ()
    | exception Unix.Unix_error (Unix.ECHILD, _, _) ->
        Error
          (Readiness_unavailable
             "directly spawned service process is no longer a child")
  and retry () =
    Unix.sleepf 0.1;
    wait ()
  in
  wait ()

let wait_for_ready_instance ~get_health ~base_url ~expected_pid =
  Eta.Effect.sync_result (fun () ->
      wait_for_ready_instance_now ~get_health ~base_url ~expected_pid)
  |> Eta.Effect.named "nema.lifecycle.wait_for_ready_instance"

let wait_for_process_exit pid attempts =
  let rec wait remaining =
    if not (process_is_running pid) then Ok ()
    else if remaining <= 0 then Error "timed out waiting for service stop"
    else (
      Unix.sleepf 0.1;
      wait (remaining - 1))
  in
  wait attempts

let terminate_spawned_child_now pid =
  let rec wait attempts =
    match Unix.waitpid [ Unix.WNOHANG ] pid with
    | waited, _ when waited = pid -> Ok ()
    | 0, _ when attempts > 0 ->
        Unix.sleepf 0.1;
        wait (attempts - 1)
    | 0, _ -> (
        try
          Unix.kill pid Sys.sigkill;
          ignore (Unix.waitpid [] pid);
          Ok ()
        with
        | Unix.Unix_error (error, operation, argument) ->
            Error (unix_error_message error operation argument))
    | _ -> Ok ()
    | exception Unix.Unix_error (Unix.ECHILD, _, _) -> Ok ()
  in
  match
    try Ok (Unix.kill pid Sys.sigterm) with
    | Unix.Unix_error (Unix.ESRCH, _, _) -> Ok ()
    | Unix.Unix_error (error, operation, argument) ->
        Error (unix_error_message error operation argument)
  with
  | Error _ as error -> error
  | Ok () -> wait 300

let terminate_spawned_child pid =
  Eta.Effect.sync_result (fun () -> terminate_spawned_child_now pid)
  |> Eta.Effect.named "nema.lifecycle.terminate_spawned_child"

let start_daemon_now ~get_health ~executable ~base_url =
  match Paths.prepare_daemon_log_path () with
  | Error message ->
      Error
        (Invalid_readiness_state
           ("failed to prepare daemon state: " ^ message))
  | Ok log_path -> (
      match spawn_daemon_now ~executable ~log_path with
      | Error message ->
          Error
            (Invalid_readiness_state ("failed to start daemon: " ^ message))
      | Ok expected_pid -> (
          match
            wait_for_ready_instance_now ~get_health ~base_url ~expected_pid
          with
          | Ok () -> Ok expected_pid
          | Error (Readiness_rebuild_required _ as error) -> Error error
          | Error error -> (
              match terminate_spawned_child_now expected_pid with
              | Ok () -> Error error
              | Error termination_error ->
                  Error
                    (Readiness_unavailable
                       (readiness_error_message error
                      ^ "; terminating failed daemon child failed: "
                      ^ termination_error)))))

let start_daemon ~get_health ~executable ~base_url =
  Eta.Effect.sync_result (fun () ->
      start_daemon_now ~get_health ~executable ~base_url)
  |> Eta.Effect.named "nema.lifecycle.start_daemon"

let load_instance () =
  match Service_state.load () with
  | Error message ->
      Error (Invalid_readiness_state ("invalid service state: " ^ message))
  | Ok { instance = None; _ } -> Error No_registered_service
  | Ok { instance = Some instance; _ } -> Ok instance

let inspect_registered_now ~get_health =
  let ( let* ) = Result.bind in
  let* instance = load_instance () in
  let process_alive = process_is_running instance.pid in
  match get_health ~base_url:instance.base_url ~max_time:30. with
  | Error message ->
      Ok
        {
          process_alive;
          http_healthy = false;
          identity_matches = false;
          health = Output.Json.Null;
          problem = Some (Readiness_unavailable message);
        }
  | Ok (status, body) -> (
      match decode_health ~context:"invalid service health response" status body with
      | Error problem ->
          Ok
            {
              process_alive;
              http_healthy = false;
              identity_matches = false;
              health = Output.Json.Null;
              problem = Some problem;
            }
      | Ok health ->
          let identity_matches =
            Service_state.identity_matches instance
              ~instance_id:health.instance_id ~pid:health.pid
          in
          let problem =
            if not process_alive then
              Some
                (Readiness_unavailable
                   "registered service process is not live")
            else if not identity_matches then
              Some
                (Identity_verification_failed
                   "running service identity does not match the registry")
            else None
          in
          Ok
            {
              process_alive;
              http_healthy = true;
              identity_matches;
              health = Health.compact_json health.body;
              problem;
            })

let inspect_registered ~get_health =
  Eta.Effect.sync_result (fun () -> inspect_registered_now ~get_health)
  |> Eta.Effect.named "nema.lifecycle.inspect_registered"

let stop_registered_now ~get_health ~wait_for_exit =
  let ( let* ) = Result.bind in
  let* instance = load_instance () in
  let* status, body =
    match get_health ~base_url:instance.base_url ~max_time:30. with
    | Ok response -> Ok response
    | Error _ ->
        Error
          (Readiness_unavailable
             "service health check failed; refusing to signal stale pid")
  in
  let* health = decode_health ~context:"invalid health response during stop" status body in
  if
    not
      (Service_state.identity_matches instance ~instance_id:health.instance_id
         ~pid:health.pid)
  then
    Error
      (Identity_verification_failed
         "refusing to stop process that failed identity verification")
  else
    match
      try Ok (Unix.kill health.pid Sys.sigterm) with
      | Unix.Unix_error (error, operation, argument) ->
          Error (unix_error_message error operation argument)
    with
    | Error message -> Error (Readiness_unavailable message)
    | Ok () ->
        if not wait_for_exit then Ok ()
        else
          Result.map_error
            (fun message -> Readiness_unavailable message)
            (wait_for_process_exit health.pid 50)

let stop_registered ~get_health ~wait_for_exit =
  Eta.Effect.sync_result (fun () ->
      stop_registered_now ~get_health ~wait_for_exit)
  |> Eta.Effect.named "nema.lifecycle.stop_registered"
