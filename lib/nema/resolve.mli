type document = {
  path : string;
  title : string;
  aliases : string list;
}

type index

val build : document list -> index
val resolve_document : index -> string -> string option
val resolve_ref : index -> string -> (string, [ `Not_found | `Ambiguous ]) result
