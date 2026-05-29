type error = Embedding_error of string

let pp_error ppf (Embedding_error message) = Format.pp_print_string ppf message

let ai_error_to_string = function
  | Eta_ai.Eta_http_error _ -> "http error"
  | Provider_error { provider; status; code; message; _ } ->
      Printf.sprintf "%s provider error%s%s: %s" provider
        (match status with None -> "" | Some status -> " status " ^ string_of_int status)
        (match code with None -> "" | Some code -> " code " ^ code)
        message
  | Decode_error { provider; message; _ } ->
      Printf.sprintf "%s decode error: %s" provider message
  | Invalid_tool { name; message } ->
      Printf.sprintf "invalid tool %s: %s" name message
  | Unsupported { provider; feature } ->
      Printf.sprintf "%s does not support %s" provider feature

let vector_of_response (response : Eta_ai.embedding_response) =
  match response.embeddings with
  | [ embedding ] -> (
      match embedding.embedding with
      | Eta_ai.Embedding_float vector -> Ok (Array.of_list vector)
      | Embedding_base64 _ ->
          Error (Embedding_error "embedding provider returned base64 vector"))
  | [] -> Error (Embedding_error "embedding provider returned no vectors")
  | _ -> Error (Embedding_error "embedding provider returned multiple vectors")

let embed ~http ~api_key ?routing ?(input_type = "search_query") config query =
  let request =
    {
      Eta_ai.embedding_model = config.Config.embedding_model;
      embedding_input = Embedding_text query;
      encoding_format = Some "float";
      dimensions = Some config.embedding_dimensions;
      user = None;
    }
  in
  let input_type = if String.equal input_type "none" then None else Some input_type in
  Eta_ai_openrouter.Embeddings.run_with_routing http ~api_key ?routing
    ?input_type request
  |> Eta.Effect.map_error (fun error ->
         Embedding_error (ai_error_to_string error))
  |> Eta.Effect.timeout_as (Eta.Duration.seconds 3)
       ~on_timeout:(Embedding_error "embedding provider timed out after 3 seconds")
  |> Eta.Effect.bind (fun response ->
         Eta.Effect.from_result (vector_of_response response))
