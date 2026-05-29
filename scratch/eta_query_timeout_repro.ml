let pp_error ppf message = Format.pp_print_string ppf message

let () =
  let api_key =
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | Some key when key <> "" -> Eta_ai.api_key key
    | _ -> failwith "OPENROUTER_API_KEY is required"
  in
  let request =
    {
      Eta_ai.embedding_model = "qwen/qwen3-embedding-4b";
      embedding_input = Eta_ai.Embedding_text "Artificial Intelligence";
      encoding_format = Some "float";
      dimensions = Some 2560;
      user = None;
    }
  in
  let started = Unix.gettimeofday () in
  let result =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let rt = Eta.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
    let client = Eta_http.Client.make ~sw ~net:(Eio.Stdenv.net env) () in
    Eta_ai_openrouter.Embeddings.run_with_routing client ~api_key
      ~input_type:"search_query" request
    |> Eta.Effect.map_error (fun (_ : Eta_ai.ai_error) -> "ai_error")
    |> Eta.Effect.timeout_as (Eta.Duration.seconds 1) ~on_timeout:"timeout"
    |> Eta.Runtime.run rt
  in
  Printf.printf "elapsed=%.3f\n%!" (Unix.gettimeofday () -. started);
  match result with
  | Eta.Exit.Ok response ->
      Printf.printf "ok embeddings=%d\n%!" (List.length response.Eta_ai.embeddings)
  | Eta.Exit.Error cause ->
      Printf.printf "error %s\n%!"
        (Format.asprintf "%a" (Eta.Cause.pp pp_error) cause)
