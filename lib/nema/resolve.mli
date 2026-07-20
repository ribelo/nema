type document = {
  path : string;
  title : string;
  aliases : string list;
}

type index

val build : document list -> index
val resolve_document :
  ?source_relative:bool -> index -> source_path:string -> string -> string option
val resolve_ref : index -> string -> (string, [ `Not_found | `Ambiguous ]) result
