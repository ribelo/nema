let pp_error ppf error = Query_embed.pp_error ppf error

let () =
  let api_key =
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | Some key when key <> "" -> Eta_ai.api_key key
    | _ -> failwith "OPENROUTER_API_KEY is required"
  in
  let config = Config.default in
  let started = Unix.gettimeofday () in
  let result =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let rt = Eta.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
    let client = Eta_http.Client.make ~sw ~net:(Eio.Stdenv.net env) () in
    Query_embed.embed ~http:client ~api_key config "Artificial Intelligence"
    |> Eta.Runtime.run rt
  in
  Printf.printf "elapsed=%.3f\n%!" (Unix.gettimeofday () -. started);
  match result with
  | Eta.Exit.Ok vector -> Printf.printf "ok dim=%d\n%!" (Array.length vector)
  | Eta.Exit.Error cause ->
      Printf.printf "error %s\n%!"
        (Format.asprintf "%a" (Eta.Cause.pp pp_error) cause)
