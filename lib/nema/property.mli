type value_type =
  | Object
  | Array
  | Null
  | String
  | Number
  | Boolean
  | Date

type t = {
  id : string;
  document_path : string;
  origin : string;
  path : string;
  ordinal : int;
  value_type : value_type;
  value : Output.Json.t;
}

val value_type_to_string : value_type -> string
val value_type_of_string : string -> value_type option
val yaml_to_json : Ast.yaml -> Output.Json.t
val project_frontmatter :
  document_path:string -> (string * Ast.yaml) list -> t list
val project_inline :
  document_path:string -> (string * string) list -> t list
