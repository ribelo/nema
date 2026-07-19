(** Pure embedding worker retry policy. *)

val parse_retry_after : string -> float option

val next_delay :
  attempts:int -> string -> jitter:float -> float * int
(** [attempts] is the failure count after this failure. Returns
    [(delay_seconds, next_attempts)]. *)
