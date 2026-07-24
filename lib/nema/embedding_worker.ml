type t = {
  mutable compatible : bool;
  mutable state : Health.worker_state;
  mutable next_batch_at : float option;
  mutable last_error : string option;
  mutable bypass_quiet : bool;
  mutable attempts : int;
  mutable dirty : bool;
  mutable deadline_mono : float option;
  random : Eta.Capabilities.random;
}

let create ~compatible ~state ~next_batch_at ~last_error ~bypass_quiet ~attempts ~dirty
    ~deadline_mono ~random =
  {
    compatible;
    state;
    next_batch_at;
    last_error;
    bypass_quiet;
    attempts;
    dirty;
    deadline_mono;
    random;
  }

let state t = t.state
let compatible t = t.compatible
let next_batch_at t = t.next_batch_at
let last_error t = t.last_error
let bypass_quiet t = t.bypass_quiet
let attempts t = t.attempts
let dirty t = t.dirty
let deadline_mono t = t.deadline_mono
let random t = t.random

let set_availability t ~state ~last_error =
  t.state <- state;
  t.last_error <- last_error

let set_state t state = t.state <- state
let set_compatible t compatible = t.compatible <- compatible
let set_last_error t error = t.last_error <- error
let set_bypass_quiet t value = t.bypass_quiet <- value
let set_attempts t attempts = t.attempts <- attempts

let increment_attempts t =
  t.attempts <- t.attempts + 1;
  t.attempts

let set_dirty t dirty = t.dirty <- dirty

let clear_deadline t =
  t.next_batch_at <- None;
  t.deadline_mono <- None

let set_deadline t ~wall ~monotonic =
  t.next_batch_at <- Some wall;
  t.deadline_mono <- Some monotonic
