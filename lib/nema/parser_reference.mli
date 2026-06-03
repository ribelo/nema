type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

val lookup : Ast.reference_definition list -> string -> (string * string option) option
val parse_target : string -> string * string option
val strip_angle_destination : string -> string
val definition : line -> Ast.reference_definition option
val collect : line list -> Ast.reference_definition list
