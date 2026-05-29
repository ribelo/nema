type error = Embedding_error of string

val pp_error : Format.formatter -> error -> unit

val embed :
  http:Eta_http.Client.t ->
  api_key:Eta_ai.api_key ->
  ?routing:Eta_ai_openrouter.routing ->
  ?input_type:string ->
  Config.t ->
  string ->
  (float array, error) Eta.Effect.t

