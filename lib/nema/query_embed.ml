type error = Embedding_error of string

let pp_error ppf (Embedding_error message) = Format.pp_print_string ppf message

let vectors_of_response (response : Eta_ai.Embedding.response) =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | embedding :: rest -> (
        match embedding.Eta_ai.Embedding.embedding with
        | Eta_ai.Embedding.Float vector -> loop (vector :: acc) rest
        | Eta_ai.Embedding.Base64 _ ->
            Error (Embedding_error "embedding provider returned base64 vector"))
  in
  match response.embeddings with
  | [] -> Error (Embedding_error "embedding provider returned no vectors")
  | items -> loop [] items

let vector_of_response response =
  match vectors_of_response response with
  | Ok [ vector ] -> Ok (Array.of_list vector)
  | Ok _ -> Error (Embedding_error "embedding provider returned multiple vectors")
  | Error _ as error -> error

let run_request ~http ~api_key ?routing request =
  Eta_ai_openrouter.embeddings http ~api_key ?routing request
  |> Eta.Effect.map_error (fun error ->
         Embedding_error (Embedding.error_to_string error))
  |> Eta.Effect.timeout_as (Eta.Duration.seconds 30)
       ~on_timeout:
         (Embedding_error "embedding provider timed out after 30 seconds")

let embed ~http ~api_key ?routing (config : Embedding_config.t) query =
  let request =
    Embedding.request ~model:config.model ~dimensions:config.dimensions
      ~input:(Eta_ai.Embedding.Text query)
  in
  run_request ~http ~api_key ?routing request
  |> Eta.Effect.bind (fun response ->
         Eta.Effect.from_result (vector_of_response response))

let embed_many ~http ~api_key ?routing (config : Embedding_config.t) texts =
  if texts = [] then Eta.Effect.pure []
  else
    let request =
      Embedding.request ~model:config.model ~dimensions:config.dimensions
        ~input:(Eta_ai.Embedding.Texts texts)
    in
    run_request ~http ~api_key ?routing request
    |> Eta.Effect.bind (fun response ->
           match vectors_of_response response with
           | Error _ as error -> Eta.Effect.from_result error
           | Ok vectors ->
               if List.length vectors <> List.length texts then
                 Eta.Effect.from_result
                   (Error
                      (Embedding_error
                         "embedding provider returned wrong item count"))
               else
                 let rec validate acc = function
                   | [] -> Ok (List.rev acc)
                   | vector :: rest ->
                       if List.length vector <> config.dimensions then
                         Error
                           (Embedding_error
                              "embedding provider returned wrong dimensions")
                       else if not (List.for_all Float.is_finite vector) then
                         Error
                           (Embedding_error
                              "embedding provider returned non-finite values")
                       else validate (vector :: acc) rest
                 in
                 Eta.Effect.from_result (validate [] vectors))
