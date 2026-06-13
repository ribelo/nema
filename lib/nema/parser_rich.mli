val parse : string -> (Rich_ast.document, Parse_error.t) result

val to_legacy : Rich_ast.document -> Ast.document
