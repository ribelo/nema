val error_to_string : Eta_ai.ai_error -> string
val request :
  model:string -> dimensions:int -> input:Eta_ai.embedding_input -> Eta_ai.embedding_request
