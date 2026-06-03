type t = {
  provider : string;
  model : string;
  dimensions : int;
  document_input_type : string;
  query_input_type : string;
  payload_version : int;
  hash : string;
}

val of_config : Config.t -> t
val openrouter : model:string -> dimensions:int -> t
val canonical : t -> string
