type node_table = {
  name : string;
  columns : (string * string) list;
  primary_key : string option;
}

type rel_table = {
  name : string;
  from_table : string;
  to_table : string;
  properties : (string * string) list;
}

type index_def = {
  name : string;
  create_call : string;
}

val schema_version : int
val search_payload_version : string
val node_tables : embedding_dimensions:int -> node_table list
val rel_tables : unit -> rel_table list
val indexes : unit -> index_def list
val fts_index : index_def
val vector_index : index_def
val ddl : embedding_dimensions:int -> string list
