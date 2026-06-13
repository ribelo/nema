type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

val lookup : Ast.reference_definition list -> string -> (string * string option) option
val find_unescaped : string -> int -> char -> int option
val unescape_scalar : string -> string
val normalize_label : string -> string
val parse_target : string -> string * string option
val parse_target_strict : string -> (string * string option) option
val strip_angle_destination : string -> string
val is_title_continuation_line : line -> bool
val definition : line -> Ast.reference_definition option
val collect : line list -> Ast.reference_definition list
