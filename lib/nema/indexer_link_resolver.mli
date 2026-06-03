type note_candidate = {
  id : string;
  relative_path : string;
  filename : string;
  title : string;
  aliases : string list;
}

type index

val build : note_candidate list -> index
val resolve : index -> string -> string option
val resolve_candidate : note_candidate list -> string -> string option
