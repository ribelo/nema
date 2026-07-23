type t = { mutex : Eio.Mutex.t }
type 'a mutation = Unchanged of 'a | Replace of Service_state.t * 'a

let create () = { mutex = Eio.Mutex.create () }

let persistence_error operation message =
  Error.make ~code:Error.Internal_error
    ~message:(Printf.sprintf "service-state %s failed: %s" operation message) ()

let with_lock t f =
  Eio.Mutex.lock t.mutex;
  Fun.protect ~finally:(fun () -> Eio.Mutex.unlock t.mutex) f

let load () =
  Result.map_error (persistence_error "load") (Service_state.load ())

let save state =
  Result.map_error (persistence_error "save") (Service_state.save state)

let read t = with_lock t load

let transact t mutation =
  with_lock t (fun () ->
      let ( let* ) = Result.bind in
      let* state = load () in
      match mutation state with
      | Error _ as error -> error
      | Ok (Unchanged result) -> Ok result
      | Ok (Replace (state, result)) ->
          let* () = save state in
          Ok result)

let mutation_error message =
  Error.make ~code:Error.Internal_error
    ~message:("service-state mutation failed: " ^ message) ()

let transition = Result.map_error mutation_error

let slot (state : Service_state.t) = function
  | Service_state.Sync -> state.Service_state.sync
  | Rebuild -> state.rebuild

let replace_active (state : Service_state.t) kind job =
  match kind with
  | Service_state.Sync ->
      { state with sync = { state.sync with active = Some job } }
  | Rebuild ->
      { state with rebuild = { state.rebuild with active = Some job } }

let finish (state : Service_state.t) kind job =
  let current = slot state kind in
  let history = Service_state.trim_history (job :: current.history) in
  match kind with
  | Service_state.Sync ->
      { state with sync = { active = None; history } }
  | Rebuild ->
      { state with rebuild = { active = None; history } }

let active (state : Service_state.t) ~kind ~id =
  match (slot state kind).active with
  | Some job when String.equal (Service_state.id job) id -> Ok job
  | _ -> Error (mutation_error ("active job changed: " ^ id))

let accept t ~kind ~id ~accepted_at =
  transact t (fun state ->
      match (slot state kind).active with
      | Some job
        when Service_state.state job = Service_state.Accepted
             || Service_state.state job = Running ->
          Ok (Unchanged (job, false))
      | _ ->
          let job = Service_state.accepted_job ~kind ~id ~accepted_at in
          Ok (Replace (replace_active state kind job, (job, true))))

let find_job t ~kind ~id =
  Result.map
    (fun state -> Service_state.find_job state ~kind ~id)
    (read t)

let active_job t ~kind =
  Result.map (fun state -> (slot state kind).active) (read t)

let next_job t = Result.map Service_state.next_job (read t)

let start t ~kind ~id ~started_at =
  transact t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* job = transition (Service_state.start_job ~started_at job) in
      Ok (Replace (replace_active state kind job, job)))

let checkpoint_with t ~kind ~id make_checkpoint =
  transact t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* generation, summary =
        Result.map_error mutation_error (make_checkpoint job)
      in
      let* job =
        transition (Service_state.checkpoint_job ~generation ~summary job)
      in
      Ok (Replace (replace_active state kind job, job)))

let checkpoint_running_sync_with t make_checkpoint =
  transact t (fun state ->
      match state.sync.active with
      | Some job when Service_state.state job = Service_state.Running ->
          let ( let* ) = Result.bind in
          let* generation, summary =
            Result.map_error mutation_error (make_checkpoint job)
          in
          let* job =
            transition (Service_state.checkpoint_job ~generation ~summary job)
          in
          Ok (Replace (replace_active state Service_state.Sync job, true))
      | _ -> Ok (Unchanged false))

let set_sync_retry t ~retry =
  transact t (fun state ->
      match state.sync.active with
      | Some job when Service_state.state job = Service_state.Running ->
          let ( let* ) = Result.bind in
          let* job = transition (Service_state.with_sync_retry job retry) in
          Ok (Replace (replace_active state Service_state.Sync job, true))
      | _ -> (
          match state.sync.history with
          | job :: rest
            when Service_state.state job = Service_state.Failed
                 && (match Service_state.error job with
                    | Some prior ->
                        prior.code = "embedding_provider_unavailable"
                    | None -> false) ->
              let ( let* ) = Result.bind in
              let* job = transition (Service_state.with_sync_retry job retry) in
              let state =
                { state with sync = { state.sync with history = job :: rest } }
              in
              Ok (Replace (state, true))
          | _ -> Ok (Unchanged false)))

let clear_sync_retry t =
  transact t (fun state ->
      match state.sync.active with
      | Some job
        when Service_state.state job = Service_state.Running
             && Option.is_some (Service_state.sync_retry job) ->
          let ( let* ) = Result.bind in
          let* job = transition (Service_state.without_operational job) in
          Ok (Replace (replace_active state Service_state.Sync job, true))
      | _ -> (
          match state.sync.history with
          | job :: rest
            when Service_state.state job = Service_state.Failed
                 && Option.is_some (Service_state.sync_retry job) ->
              let ( let* ) = Result.bind in
              let* job = transition (Service_state.without_operational job) in
              let state =
                { state with sync = { state.sync with history = job :: rest } }
              in
              Ok (Replace (state, true))
          | _ -> Ok (Unchanged false)))

let mark_rebuild_mutation_started t ~id =
  transact t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind:Service_state.Rebuild ~id in
      let* job =
        transition (Service_state.with_rebuild_mutation_started job)
      in
      Ok (Replace (replace_active state Rebuild job, job)))

let complete t ~kind ~id ~finished_at ~generation ~summary =
  transact t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* job =
        transition
          (Service_state.complete_job ~finished_at ~generation
             ~summary:(summary job) job)
      in
      Ok (Replace (finish state kind job, job)))

let fail t ~kind ~id ~finished_at ~generation ~summary ~error ~operational =
  transact t (fun state ->
      let ( let* ) = Result.bind in
      let* job = active state ~kind ~id in
      let* job =
        transition
          (Service_state.fail_job ~finished_at ~generation:(generation job)
             ~summary:(summary job) ~error ~operational job)
      in
      Ok (Replace (finish state kind job, job)))
