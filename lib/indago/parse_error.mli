type t = { position : Position.t; message : string }

val make : position:Position.t -> message:string -> t
val position : t -> Position.t
val message : t -> string
val pp : Format.formatter -> t -> unit
