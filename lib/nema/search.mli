type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Api of Error.t

type mode = Bm25 | Vector | Hybrid

type hit = {
  search_chunk_id : string;
  section_id : string;
  document_path : string;
  document_title : string;
  stale : bool;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  text : string;
  backlinks : (string * string) list;
  score : float option;
  distance : float option;
}

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val search :
  Db.Connection.t ->
  mode:mode ->
  query:string ->
  top:int ->
  filter:Filter.t option ->
  query_vec:float array option ->
  embedding_ready:bool ->
  embedding_compatible:bool ->
  provider_available:bool ->
  covered:int ->
  total:int ->
  worker_state:string ->
  next_batch_at:string option ->
  (hit list, error) result

val hit_to_json : hit -> Output.Json.t

(** Internal ranking helpers exposed for unit tests. *)
val candidate_depth : top:int -> eligible:int -> (int, error) result

val rrf :
  bm25:(string * float) list ->
  vector:(string * float) list ->
  top_k:int ->
  (string * float) list
