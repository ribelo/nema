val error_to_string : Eta_ai.ai_error -> string

val request :
  model:string ->
  dimensions:int ->
  input:Eta_ai.Embedding.input ->
  Eta_ai.Embedding.request
