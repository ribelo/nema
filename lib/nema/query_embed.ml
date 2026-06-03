type error = Embedding_error of string

let pp_error ppf (Embedding_error message) = Format.pp_print_string ppf message

let vector_of_response (response : Eta_ai.Embedding.response) =
  match response.embeddings with
  | [ embedding ] -> (
      match embedding.embedding with
      | Eta_ai.Embedding.Float vector -> Ok (Array.of_list vector)
      | Eta_ai.Embedding.Base64 _ ->
          Error (Embedding_error "embedding provider returned base64 vector"))
  | [] -> Error (Embedding_error "embedding provider returned no vectors")
  | _ -> Error (Embedding_error "embedding provider returned multiple vectors")

let embed ~http ~api_key ?routing config query =
  let request =
    Embedding.request ~model:config.Config.embedding_model
      ~dimensions:config.embedding_dimensions
      ~input:(Eta_ai.Embedding.Text query)
  in
  let input_type = (Embedding_config.of_config config).query_input_type in
  Eta_ai_openrouter.Embeddings.run_with_routing http ~api_key ?routing
    ~input_type request
  |> Eta.Effect.map_error (fun error ->
         Embedding_error (Embedding.error_to_string error))
  |> Eta.Effect.timeout_as (Eta.Duration.seconds 3)
       ~on_timeout:(Embedding_error "embedding provider timed out after 3 seconds")
  |> Eta.Effect.bind (fun response ->
         Eta.Effect.from_result (vector_of_response response))
