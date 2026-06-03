val of_document : Document.t -> Output.Json.t
val yaml : Ast.yaml -> Output.Json.t
val of_frontmatter : Ast.frontmatter -> Output.Json.t
val of_block : Ast.block -> Output.Json.t
val of_inline : Ast.inline -> Output.Json.t
