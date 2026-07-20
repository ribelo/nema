type error = Embedding_error of string

let pp_error ppf (Embedding_error message) = Format.pp_print_string ppf message

(** Pure validation of provider batch vectors against request shape. *)
let validate_batch_vectors ~dimensions ~expected_count vectors =
  if List.length vectors <> expected_count then
    Error
      (Embedding_error "embedding provider returned wrong item count")
  else
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | vector :: rest ->
          if List.length vector <> dimensions then
            Error
              (Embedding_error
                 "embedding provider returned wrong dimensions")
          else if not (List.for_all Float.is_finite vector) then
            Error
              (Embedding_error
                 "embedding provider returned non-finite values")
          else loop (vector :: acc) rest
    in
    loop [] vectors

let validate_batch_items ~dimensions ~expected_count items =
  if List.length items <> expected_count then
    Error (Embedding_error "embedding provider returned wrong item count")
  else
    let ordered = Array.make expected_count None in
    let rec place = function
      | [] ->
          let rec collect index acc =
            if index = expected_count then
              validate_batch_vectors ~dimensions ~expected_count (List.rev acc)
            else
              match ordered.(index) with
              | None ->
                  Error
                    (Embedding_error
                       "embedding provider omitted a requested item")
              | Some vector -> collect (index + 1) (vector :: acc)
          in
          collect 0 []
      | (None, _) :: _ ->
          Error
            (Embedding_error "embedding provider returned an item without an index")
      | (Some index, _) :: _ when index < 0 || index >= expected_count ->
          Error
            (Embedding_error
               "embedding provider returned an out-of-range item index")
      | (Some index, _) :: _ when Option.is_some ordered.(index) ->
          Error
            (Embedding_error "embedding provider returned a duplicate item index")
      | (Some index, vector) :: rest ->
          ordered.(index) <- Some vector;
          place rest
    in
    place items

let items_of_response (response : Eta_ai.Embedding.response) =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | embedding :: rest -> (
        match embedding.Eta_ai.Embedding.embedding with
        | Eta_ai.Embedding.Float vector ->
            loop ((embedding.index, vector) :: acc) rest
        | Eta_ai.Embedding.Base64 _ ->
            Error (Embedding_error "embedding provider returned base64 vector"))
  in
  match response.embeddings with
  | [] -> Error (Embedding_error "embedding provider returned no vectors")
  | items -> loop [] items

let vector_of_response ~dimensions response =
  match items_of_response response with
  | Error _ as error -> error
  | Ok items -> (
      match validate_batch_items ~dimensions ~expected_count:1 items with
      | Ok [ vector ] -> Ok (Array.of_list vector)
      | Ok _ ->
          Error (Embedding_error "embedding provider returned multiple vectors")
      | Error _ as error -> error)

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
         Eta.Effect.from_result
           (vector_of_response ~dimensions:config.dimensions response))

let embed_many ~http ~api_key ?routing (config : Embedding_config.t) texts =
  if texts = [] then Eta.Effect.pure []
  else
    let request =
      Embedding.request ~model:config.model ~dimensions:config.dimensions
        ~input:(Eta_ai.Embedding.Texts texts)
    in
    run_request ~http ~api_key ?routing request
    |> Eta.Effect.bind (fun response ->
           match items_of_response response with
           | Error _ as error -> Eta.Effect.from_result error
           | Ok items ->
               Eta.Effect.from_result
                 (validate_batch_items ~dimensions:config.dimensions
                    ~expected_count:(List.length texts) items))
