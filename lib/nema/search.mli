type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Schema_error of string

type hit = {
  section_id : string;
  note_id : string;
  note_title : string;
  note_path : string;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  text : string;
  backlinks : (string * string) list;
}

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val bm25_query_text : string -> (string option, error) result
val bm25 : Db.Connection.t -> query:string -> top_k:int -> ((string * float) list, error) result
val check_embedding_config :
  Db.Connection.t -> embedding_config:Embedding_config.t -> (unit, error) result

val vector :
  Db.Connection.t ->
  embedding_config:Embedding_config.t ->
  query_vec:float array ->
  top_k:int ->
  ((string * float) list, error) result
val rrf :
  bm25:(string * float) list ->
  vector:(string * float) list ->
  top_k:int ->
  ?k:int ->
  unit ->
  (string * float) list
val heading_breadcrumb : string list -> string -> string
val hydrate_hit :
  Db.Connection.t ->
  relation_names:string list ->
  backlinks_cap:int ->
  section_id:string ->
  (hit option, error) result
