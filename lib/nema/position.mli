(** Byte ranges in the original UTF-8 source. *)

type t = private { start_offset : int; end_offset : int }

val unsafe_make : start_offset:int -> end_offset:int -> t
val start_offset : t -> int
val end_offset : t -> int
val length : t -> int
val merge : t -> t -> t
