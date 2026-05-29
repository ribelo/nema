type t = Ast.document = {
  position : Position.t;
  frontmatter : Ast.frontmatter option;
  references : Ast.reference_definition list;
  blocks : Ast.block list;
}

let position t = t.position
let frontmatter t = t.frontmatter
let references t = t.references
let blocks t = t.blocks
