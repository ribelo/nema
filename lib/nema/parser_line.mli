type t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

val text_without_newline : string -> string
val split : string -> t list
val is_blank : t -> bool
