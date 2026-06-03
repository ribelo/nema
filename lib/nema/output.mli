module Json : sig
  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | String of string
    | List of t list
    | Object of (string * t) list

  val to_string : ?pretty:bool -> t -> string
  val parse : string -> (t, string) result
end

module Tty : sig
  val stdout_is_tty : unit -> bool
end

module Mode : sig
  type t = Pretty | Compact

  val resolve : json:bool option -> pretty:bool option -> unit -> t
end

module Stderr : sig
  val warn : string -> unit
  val error : string -> unit
end

module Exit : sig
  type t = Ok | Usage_error | Internal_error

  val code : t -> int
  val exit_with : t -> 'a
end
