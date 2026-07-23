type runner = {
  run : 'a. ('a, Error.t) Eta.Effect.t -> ('a, Error.t) result;
}

type t = {
  store : Job_store.t;
  runner : runner;
  wake : Eio.Condition.t;
  mutable wake_generation : int;
}

let create ~runner =
  {
    store = Job_store.create ();
    runner;
    wake = Eio.Condition.create ();
    wake_generation = 0;
  }

let run t effect = t.runner.run effect

let signal t =
  t.wake_generation <- t.wake_generation + 1;
  Eio.Condition.broadcast t.wake

let observed_generation t = t.wake_generation

let wait_for_signal t ~observed_generation =
  Eio.Condition.loop_no_mutex t.wake (fun () ->
      if t.wake_generation <> observed_generation then Some () else None)

let accept t ~kind ~id ~accepted_at =
  Job_store.accept t.store ~kind ~id ~accepted_at |> run t

let find_job t ~kind ~id = Job_store.find_job t.store ~kind ~id |> run t
let active_job t ~kind = Job_store.active_job t.store ~kind |> run t
let next_job t = Job_store.next_job t.store |> run t

let start t ~kind ~id ~started_at =
  Job_store.start t.store ~kind ~id ~started_at |> run t

let checkpoint_with t ~kind ~id update =
  Job_store.checkpoint_with t.store ~kind ~id update |> run t

let checkpoint_running_sync_with t update =
  Job_store.checkpoint_running_sync_with t.store update |> run t

let set_sync_retry t ~retry =
  Job_store.set_sync_retry t.store ~retry |> run t

let clear_sync_retry t = Job_store.clear_sync_retry t.store |> run t

let mark_rebuild_mutation_started t ~id =
  Job_store.mark_rebuild_mutation_started t.store ~id |> run t

let complete t ~kind ~id ~finished_at ~generation ~summary =
  Job_store.complete t.store ~kind ~id ~finished_at ~generation ~summary |> run t

let fail t ~kind ~id ~finished_at ~generation ~summary ~error ~operational =
  Job_store.fail t.store ~kind ~id ~finished_at ~generation ~summary ~error
    ~operational
  |> run t
