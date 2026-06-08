val is_number : string -> bool
(** [is_number text] is whether [text] is a YAML number: an optionally-signed
    integer or float, including dot-prefixed and scientific-notation forms.
    Hexadecimal, octal, and other non-YAML numeric literals are not numbers. *)

val parse :
  source:string ->
  start_offset:int ->
  raw:string ->
  (Ast.frontmatter, Parse_error.t) result
