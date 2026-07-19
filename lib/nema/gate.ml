(** Exclusive publication gate: writers publish under the lock; readers wait. *)

type t = {
  mutex : Mutex.t;
  cond : Condition.t;
  mutable writers_waiting : int;
  mutable active_readers : int;
}

let create () =
  {
    mutex = Mutex.create ();
    cond = Condition.create ();
    writers_waiting = 0;
    active_readers = 0;
  }

let with_read t f =
  Mutex.lock t.mutex;
  while t.writers_waiting > 0 do
    Condition.wait t.cond t.mutex
  done;
  t.active_readers <- t.active_readers + 1;
  Mutex.unlock t.mutex;
  Fun.protect
    ~finally:(fun () ->
      Mutex.lock t.mutex;
      t.active_readers <- t.active_readers - 1;
      if t.active_readers = 0 then Condition.broadcast t.cond;
      Mutex.unlock t.mutex)
    f

let with_write t f =
  Mutex.lock t.mutex;
  t.writers_waiting <- t.writers_waiting + 1;
  while t.active_readers > 0 do
    Condition.wait t.cond t.mutex
  done;
  Fun.protect
    ~finally:(fun () ->
      t.writers_waiting <- t.writers_waiting - 1;
      Condition.broadcast t.cond;
      Mutex.unlock t.mutex)
    f
