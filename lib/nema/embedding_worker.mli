type t

val create :
  compatible:bool ->
  state:Health.worker_state ->
  next_batch_at:float option ->
  last_error:string option ->
  bypass_quiet:bool ->
  attempts:int ->
  dirty:bool ->
  deadline_mono:float option ->
  random:Eta.Capabilities.random ->
  t

val state : t -> Health.worker_state
val compatible : t -> bool
val next_batch_at : t -> float option
val last_error : t -> string option
val bypass_quiet : t -> bool
val attempts : t -> int
val dirty : t -> bool
val deadline_mono : t -> float option
val random : t -> Eta.Capabilities.random

val set_availability :
  t -> state:Health.worker_state -> last_error:string option -> unit

val set_state : t -> Health.worker_state -> unit
val set_compatible : t -> bool -> unit
val set_last_error : t -> string option -> unit
val set_bypass_quiet : t -> bool -> unit
val set_attempts : t -> int -> unit
val increment_attempts : t -> int
val set_dirty : t -> bool -> unit

val clear_deadline : t -> unit
val set_deadline : t -> wall:float -> monotonic:float -> unit
