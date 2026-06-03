type t = Ast.document = {
  position : Position.t;
  frontmatter : Ast.frontmatter option;
  body_start : int;
  references : Ast.reference_definition list;
  blocks : Ast.block list;
}

val position : t -> Position.t
val frontmatter : t -> Ast.frontmatter option
val body_start : t -> int
val references : t -> Ast.reference_definition list
val blocks : t -> Ast.block list
