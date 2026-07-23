(** Embedding worker retry policy. *)

val next_delay :
  random:Eta.Capabilities.random ->
  attempts:int ->
  retry_after_s:float option ->
  float * int
(** [attempts] is the failure count after this failure. Returns
    [(delay_seconds, next_attempts)]. *)
