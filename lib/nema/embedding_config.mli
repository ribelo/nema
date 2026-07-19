type t = {
  provider : string;
  model : string;
  dimensions : int;
  payload_version : string;
  hash : string;
}

val of_config : Config.t -> t
val openrouter : model:string -> dimensions:int -> t
val canonical : t -> string
