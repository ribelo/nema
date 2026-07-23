module Json : sig
  module Number : sig
    val canonical : string -> (string, string) result
  end

  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | Number of string
    | String of string
    | List of t list
    | Object of (string * t) list

  val to_string : ?pretty:bool -> t -> string
  val parse : string -> (t, string) result
  val equal : t -> t -> bool
end

module Tty : sig
  val stdout_is_tty : unit -> bool
  val stderr_is_tty : unit -> bool
end

module Mode : sig
  type t = Pretty | Compact

  val resolve : json:bool option -> pretty:bool option -> unit -> t
end

module Stderr : sig
  val warn : string -> unit
  val error : string -> unit
  val with_tty_check : (unit -> bool) -> (unit -> 'a) -> 'a
end

module Exit : sig
  type t =
    | Ok
    | Usage_error
    | State_error
    | Unavailable
    | Internal_error
    | Connection_error

  val code : t -> int
end
