val is_number : string -> bool
(** [is_number text] is whether [text] is a YAML number: an optionally-signed
    integer or float, including dot-prefixed and scientific-notation forms.
    Hexadecimal, octal, and other non-YAML numeric literals are not numbers. *)

val is_iso_date : string -> bool
(** [is_iso_date text] is whether [text] is an ISO [YYYY-MM-DD] date, which a
    bare YAML scalar would be parsed as. *)

val parse :
  source:string ->
  start_offset:int ->
  raw:string ->
  (Ast.frontmatter, Parse_error.t) result
