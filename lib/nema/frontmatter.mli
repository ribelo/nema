val is_number : string -> bool
(** [is_number text] is whether [text] is a YAML number: an optionally-signed
    integer or float, including dot-prefixed and scientific-notation forms.
    Hexadecimal, octal, and other non-YAML numeric literals are not numbers. *)

val looks_like_number : string -> bool
(** [looks_like_number text] is whether [text] contains only digits and dots
    (and an optional leading sign). Strings that pass this check but fail
    [is_number] cause the frontmatter parser to emit a malformed-number error,
    so they must not be emitted as bare scalars. *)

val is_iso_date : string -> bool
(** [is_iso_date text] is whether [text] is an ISO [YYYY-MM-DD] date, which a
    bare YAML scalar would be parsed as. *)

val is_valid_iso_date : string -> bool
(** [is_valid_iso_date text] additionally requires a real Gregorian calendar
    date with a positive year. *)

val parse :
  source:string ->
  start_offset:int ->
  raw:string ->
  (Ast.frontmatter, Parse_error.t) result
