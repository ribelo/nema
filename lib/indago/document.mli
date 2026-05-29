type t = Ast.document = {
  position : Position.t;
  frontmatter : Ast.frontmatter option;
  references : Ast.reference_definition list;
  blocks : Ast.block list;
}

val position : t -> Position.t
val frontmatter : t -> Ast.frontmatter option
val references : t -> Ast.reference_definition list
val blocks : t -> Ast.block list
