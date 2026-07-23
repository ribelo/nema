type t = {
  mutex : Eio.Mutex.t;
  mutable snapshot : Service_state.t option;
}
type 'a mutation = Unchanged of 'a | Replace of Service_state.t * 'a

let create () = { mutex = Eio.Mutex.create (); snapshot = None }

let persistence_error operation message =
  Error.make ~code:Error.Internal_error
    ~message:(Printf.sprintf "service-state %s failed: %s" operation message) ()

let with_lock t f =
  Eio.Mutex.lock t.mutex;
  Fun.protect ~finally:(fun () -> Eio.Mutex.unlock t.mutex) f

let load_file () =
  Result.map_error (persistence_error "load") (Service_state.load ())

let save state =
  Result.map_error (persistence_error "save") (Service_state.save state)

let snapshot t =
  match t.snapshot with
  | Some state -> Ok state
  | None ->
      Result.map
        (fun state ->
          t.snapshot <- Some state;
          state)
        (load_file ())

let read_now t = with_lock t (fun () -> snapshot t)

let transact_now t mutation =
  with_lock t (fun () ->
      let ( let* ) = Result.bind in
      let* state = snapshot t in
      match mutation state with
      | Error _ as error -> error
      | Ok (Unchanged result) -> Ok result
      | Ok (Replace (state, result)) ->
          let* () = save state in
          t.snapshot <- Some state;
          Ok result)

let mutation_error message =
  Error.make ~code:Error.Internal_error
    ~message:("service-state mutation failed: " ^ message) ()

let transition result = Result.map_error mutation_error result

let slot (state : Service_state.t) = function
  | Service_state.Sync -> state.Service_state.sync
  | Rebuild -> state.rebuild

let active (state : Service_state.t) ~kind ~id =
  match (slot state kind).active with
  | Some job when String.equal (Service_state.id job) id -> Ok job
  | _ -> Error (mutation_error ("active job changed: " ^ id))

let accept_now t ~kind ~id ~accepted_at =
  transact_now t (fun state ->
      match (slot state kind).active with
      | Some job
        when Service_state.state job = Service_state.Accepted
             || Service_state.state job = Running ->
          Ok (Unchanged (job, false))
      | _ ->
          let job = Service_state.accepted_job ~kind ~id ~accepted_at in
          Result.map
            (fun state -> Replace (state, (job, true)))
            (transition (Service_state.install_active ~kind ~job state)))

let find_job_now t ~kind ~id =
  Result.map
    (fun state -> Service_state.find_job state ~kind ~id)
    (read_now t)

let active_job_now t ~kind =
  Result.map (fun state -> (slot state kind).active) (read_now t)

let next_job_now t = Result.map Service_state.next_job (read_now t)

let start_now t ~kind ~id ~started_at =
  transact_now t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* job = transition (Service_state.start_job ~started_at job) in
      let* state = transition (Service_state.install_active ~kind ~job state) in
      Ok (Replace (state, job)))

let checkpoint_with_now t ~kind ~id make_checkpoint =
  transact_now t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* generation, summary =
        Result.map_error mutation_error (make_checkpoint job)
      in
      let* job =
        transition (Service_state.checkpoint_job ~generation ~summary job)
      in
      let* state = transition (Service_state.install_active ~kind ~job state) in
      Ok (Replace (state, job)))

let checkpoint_running_sync_with_now t make_checkpoint =
  transact_now t (fun state ->
      match state.sync.active with
      | Some job when Service_state.state job = Service_state.Running ->
          let ( let* ) = Result.bind in
          let* generation, summary =
            Result.map_error mutation_error (make_checkpoint job)
          in
          let* job =
            transition (Service_state.checkpoint_job ~generation ~summary job)
          in
          let* state =
            transition
              (Service_state.install_active ~kind:Service_state.Sync ~job state)
          in
          Ok (Replace (state, true))
      | _ -> Ok (Unchanged false))

let set_sync_retry_now t ~retry =
  transact_now t (fun state ->
      match state.sync.active with
      | Some job when Service_state.state job = Service_state.Running ->
          let ( let* ) = Result.bind in
          let* job = transition (Service_state.with_sync_retry job retry) in
          let* state =
            transition
              (Service_state.install_active ~kind:Service_state.Sync ~job state)
          in
          Ok (Replace (state, true))
      | _ -> (
          match state.sync.history with
          | job :: _rest
            when Service_state.state job = Service_state.Failed
                 && (match Service_state.error job with
                    | Some prior ->
                        prior.code = "embedding_provider_unavailable"
                    | None -> false) ->
              let ( let* ) = Result.bind in
              let* job = transition (Service_state.with_sync_retry job retry) in
              let* state =
                transition
                  (Service_state.replace_job ~kind:Service_state.Sync ~job state)
              in
              Ok (Replace (state, true))
          | _ -> Ok (Unchanged false)))

let clear_sync_retry_now t =
  transact_now t (fun state ->
      match state.sync.active with
      | Some job
        when Service_state.state job = Service_state.Running
             && Option.is_some (Service_state.sync_retry job) ->
          let ( let* ) = Result.bind in
          let* job = transition (Service_state.without_operational job) in
          let* state =
            transition
              (Service_state.install_active ~kind:Service_state.Sync ~job state)
          in
          Ok (Replace (state, true))
      | _ -> (
          match state.sync.history with
          | job :: _rest
            when Service_state.state job = Service_state.Failed
                 && Option.is_some (Service_state.sync_retry job) ->
              let ( let* ) = Result.bind in
              let* job = transition (Service_state.without_operational job) in
              let* state =
                transition
                  (Service_state.replace_job ~kind:Service_state.Sync ~job state)
              in
              Ok (Replace (state, true))
          | _ -> Ok (Unchanged false)))

let mark_rebuild_mutation_started_now t ~id =
  transact_now t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind:Service_state.Rebuild ~id in
      let* job =
        transition (Service_state.with_rebuild_mutation_started job)
      in
      let* state =
        transition (Service_state.install_active ~kind:Rebuild ~job state)
      in
      Ok (Replace (state, job)))

let complete_now t ~kind ~id ~finished_at ~generation ~summary =
  transact_now t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* job =
        transition
          (Service_state.complete_job ~finished_at ~generation
             ~summary:(summary job) job)
      in
      let* state = transition (Service_state.finish_active ~kind ~job state) in
      Ok (Replace (state, job)))

let fail_now t ~kind ~id ~finished_at ~generation ~summary ~error ~operational =
  transact_now t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* job =
        transition
          (Service_state.fail_job ~finished_at ~generation:(generation job)
             ~summary:(summary job) ~error ~operational job)
      in
      let* state = transition (Service_state.finish_active ~kind ~job state) in
      Ok (Replace (state, job)))

let effect name operation =
  Eta.Effect.sync_result operation |> Eta.Effect.named ("nema.jobs." ^ name)

let accept t ~kind ~id ~accepted_at =
  effect "accept" (fun () -> accept_now t ~kind ~id ~accepted_at)

let find_job t ~kind ~id =
  effect "find" (fun () -> find_job_now t ~kind ~id)

let active_job t ~kind =
  effect "active" (fun () -> active_job_now t ~kind)

let next_job t = effect "next" (fun () -> next_job_now t)

let start t ~kind ~id ~started_at =
  effect "start" (fun () -> start_now t ~kind ~id ~started_at)

let checkpoint_with t ~kind ~id make_checkpoint =
  effect "checkpoint" (fun () ->
      checkpoint_with_now t ~kind ~id make_checkpoint)

let checkpoint_running_sync_with t make_checkpoint =
  effect "checkpoint_sync" (fun () ->
      checkpoint_running_sync_with_now t make_checkpoint)

let set_sync_retry t ~retry =
  effect "set_sync_retry" (fun () -> set_sync_retry_now t ~retry)

let clear_sync_retry t =
  effect "clear_sync_retry" (fun () -> clear_sync_retry_now t)

let mark_rebuild_mutation_started t ~id =
  effect "mark_rebuild_mutation" (fun () ->
      mark_rebuild_mutation_started_now t ~id)

let complete t ~kind ~id ~finished_at ~generation ~summary =
  effect "complete" (fun () ->
      complete_now t ~kind ~id ~finished_at ~generation ~summary)

let fail t ~kind ~id ~finished_at ~generation ~summary ~error ~operational =
  effect "fail" (fun () ->
      fail_now t ~kind ~id ~finished_at ~generation ~summary ~error
        ~operational)
