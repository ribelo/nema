val parse : string -> (Rich_ast.document, Parse_error.t) result

val to_document : Rich_ast.document -> Ast.document
