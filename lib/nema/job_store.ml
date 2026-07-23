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
