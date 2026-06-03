val parse :
  ?references:Ast.reference_definition list ->
  base:int ->
  string ->
  Ast.inline list

val extract_trailing_block_id :
  Ast.inline list -> Ast.inline list * string option
