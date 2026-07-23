val inline_text : Ast.inline list -> string

type t = {
  tags : string list;
  block_ids : (string * Position.t) list;
}

val empty : t
val inline : t -> Ast.inline -> t
val list_item : t -> Ast.list_item -> t
val block : t -> Ast.block -> t
val blocks : Ast.block list -> t
