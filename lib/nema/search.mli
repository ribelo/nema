type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Api of Error.t

type mode = Bm25 | Vector | Hybrid

type worker_state =
  | Worker_idle
  | Worker_waiting
  | Worker_running
  | Worker_backoff
  | Worker_unavailable

type embedding_diagnostics = {
  covered : int;
  total : int;
  worker_state : worker_state;
  next_batch_at : string option;
}

type provider_failure = {
  message : string;
  retry_after_s : float option;
}

type vector_input =
  | Vector_ready of { vector : float array; total : int }
  | Vector_incompatible
  | Vector_provider_unavailable of embedding_diagnostics * provider_failure option
  | Vector_incomplete of embedding_diagnostics

type plan = Bm25_plan | Vector_plan of vector_input | Hybrid_plan of vector_input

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
  plan:plan ->
  query:string ->
  top:int ->
  filter:Filter.t option ->
  (hit list, error) Eta.Effect.t

val hit_to_json : hit -> Output.Json.t

(** Internal ranking helpers exposed for unit tests. *)
val candidate_depth : top:int -> eligible:int -> (int, error) result

val rrf :
  bm25:(string * float) list ->
  vector:(string * float) list ->
  (string * float) list
