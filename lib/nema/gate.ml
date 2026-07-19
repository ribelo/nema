(** Fiber-friendly exclusive publication gate (Eio).
    Writers publish under the lock; readers wait rather than observing
    intermediate row state. Never blocks the whole domain. *)

type t = {
  mutex : Eio.Mutex.t;
  cond : Eio.Condition.t;
  mutable writers_waiting : int;
  mutable active_readers : int;
}

let create () =
  {
    mutex = Eio.Mutex.create ();
    cond = Eio.Condition.create ();
    writers_waiting = 0;
    active_readers = 0;
  }

let with_read t f =
  Eio.Mutex.lock t.mutex;
  while t.writers_waiting > 0 do
    Eio.Condition.await t.cond t.mutex
  done;
  t.active_readers <- t.active_readers + 1;
  Eio.Mutex.unlock t.mutex;
  Fun.protect
    ~finally:(fun () ->
      Eio.Mutex.lock t.mutex;
      t.active_readers <- t.active_readers - 1;
      if t.active_readers = 0 then Eio.Condition.broadcast t.cond;
      Eio.Mutex.unlock t.mutex)
    f

let with_write t f =
  Eio.Mutex.lock t.mutex;
  t.writers_waiting <- t.writers_waiting + 1;
  while t.active_readers > 0 do
    Eio.Condition.await t.cond t.mutex
  done;
  Fun.protect
    ~finally:(fun () ->
      t.writers_waiting <- t.writers_waiting - 1;
      Eio.Condition.broadcast t.cond;
      Eio.Mutex.unlock t.mutex)
    f
