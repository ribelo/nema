type error = Embedding_error of { message : string; retry_after_s : float option }

val make_error : ?retry_after_s:float -> string -> error
val message : error -> string
val retry_after_s : error -> float option
val pp_error : Format.formatter -> error -> unit
val error_of_ai_error : Eta_ai.ai_error -> error

(** Reject wrong item counts, dimensions, or non-finite values. *)
val validate_batch_vectors :
  dimensions:int ->
  expected_count:int ->
  float list list ->
  (float list list, error) result

(** Validate provider item indices and return vectors in request order. *)
val validate_batch_items :
  dimensions:int ->
  expected_count:int ->
  (int option * float list) list ->
  (float list list, error) result

val embed :
  http:Eta_http.Client.t ->
  api_key:Eta_ai.api_key ->
  ?routing:Eta_ai_openrouter.routing ->
  Embedding_config.t ->
  string ->
  (float array, error) Eta.Effect.t

val embed_many :
  http:Eta_http.Client.t ->
  api_key:Eta_ai.api_key ->
  ?routing:Eta_ai_openrouter.routing ->
  Embedding_config.t ->
  string list ->
  (float list list, error) Eta.Effect.t
