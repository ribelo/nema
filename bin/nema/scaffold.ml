open Nema

type vault_error = [ `Error of string | `Exit of int * string ]

let version = "dev"

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error message -> Error message

let rec mkdir_p path =
  if path = "" || Sys.file_exists path then ()
  else (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)

let normalize_path path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

let db_path marker = Filename.concat marker "db"

let read_lock_holder path =
  try
    match String.trim (In_channel.with_open_bin path In_channel.input_all) with
    | "" -> "unknown"
    | pid -> pid
  with Sys_error _ -> "unknown"

let is_lock_error message =
  String.starts_with ~prefix:"workspace is locked by another nema process" message

let with_lock_file path f =
  let fd = Unix.openfile path [ Unix.O_CREAT; Unix.O_RDWR ] 0o644 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      match Unix.lockf fd Unix.F_TLOCK 0 with
      | exception Unix.Unix_error (Unix.EACCES, _, _)
      | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
          Error
            (Printf.sprintf
               "workspace is locked by another nema process: %s (pid %s)" path
               (read_lock_holder path))
      | exception Unix.Unix_error (_, _, message) -> Error message
      | () ->
          Unix.ftruncate fd 0;
          ignore
            (Unix.write_substring fd
               (string_of_int (Unix.getpid ()))
               0
               (String.length (string_of_int (Unix.getpid ()))));
          f ())

let rec remove_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | exception Unix.Unix_error (_, _, message) -> failwith message
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
      Sys.readdir path
      |> Array.iter (fun name -> remove_path (Filename.concat path name));
      Unix.rmdir path
  | _ -> Unix.unlink path

let remove_database_artifacts database =
  let dir = Filename.dirname database in
  let base = Filename.basename database in
  if Sys.file_exists dir then
    Sys.readdir dir
    |> Array.iter (fun name ->
           if String.equal name base || String.starts_with ~prefix:(base ^ ".") name
           then remove_path (Filename.concat dir name))

let write_readme marker =
  let path = Filename.concat marker "README.md" in
  if not (Sys.file_exists path) then
    Out_channel.with_open_bin path (fun channel ->
        output_string channel
          "# Nema\n\nThis directory contains Nema's local database and lock file.\n")

let write_default_config marker =
  let path = Filename.concat marker "config.toml" in
  if not (Sys.file_exists path) then
    Out_channel.with_open_bin path (fun channel ->
        output_string channel Config.default_config_toml)

let install_skills ~dir =
  List.fold_left
    (fun acc (rel, content) ->
      match acc with
      | Error _ as error -> error
      | Ok written -> (
          let target = Filename.concat dir rel in
          try
            mkdir_p (Filename.dirname target);
            Out_channel.with_open_bin target (fun oc -> output_string oc content);
            Ok (target :: written)
          with Sys_error message -> Error message))
    (Ok []) Nema_skills.files
  |> Result.map List.rev

let vault_selection vault_path global_vault =
  if global_vault then Vault.Global
  else match vault_path with Some path -> Explicit path | None -> Auto (Sys.getcwd ())

let resolve_init_root vault_path global_vault positional =
  match (global_vault, vault_path, positional) with
  | true, None, None -> (
      match Vault.resolve Global with
      | Ok vault -> Ok vault.Vault.root
      | Error error -> Error (Vault.show_error error))
  | true, _, _ -> Error "--global cannot be combined with --workspace or PATH"
  | false, Some _, Some _ -> Error "--workspace cannot be combined with PATH"
  | false, Some path, None | false, None, Some path -> Ok (normalize_path path)
  | false, None, None ->
      Error "workspace root is required; pass PATH, --workspace PATH, or --global"

let open_vault_conn vault =
  let marker = Vault.marker_dir vault.Vault.root in
  let database = db_path marker in
  if not (Sys.file_exists database) then
        Error
          (`Exit
            ( Output.Exit.code Usage_error,
              "workspace is not initialized at " ^ marker ^ "; run nema init first" ))
  else
    match
      Db.open_vault ~path:database
        ~embedding_config:(Embedding_config.of_config vault.config)
        ~index_rules_hash:(Config.index_rules_hash vault.config)
    with
    | Error (Db.Schema_mismatch message) ->
        Error (`Exit (Output.Exit.code Usage_error, message))
    | Error error -> Error (`Error (Db.show_error error))
    | Ok conn -> Ok conn

let with_conn_close conn f =
  Fun.protect ~finally:(fun () -> ignore (Db.Connection.close conn)) f

let resolve_open_vault vault_path global_vault =
  match Vault.resolve (vault_selection vault_path global_vault) with
  | Error error -> Error (`Error (Vault.show_error error))
  | Ok vault -> (
      match open_vault_conn vault with
      | Error _ as error -> error
      | Ok conn -> Ok (vault, conn))

let with_conn_close conn f =
  Fun.protect ~finally:(fun () -> ignore (Db.Connection.close conn)) f

let with_vault vault_path global_vault f =
  try
    match Vault.resolve (vault_selection vault_path global_vault) with
    | Error error ->
        let message = Vault.show_error error in
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok vault -> (
        match f vault with
        | Error (`Exit (code, message)) ->
            Output.Stderr.error message;
            code
        | Error (`Error message) ->
            Output.Stderr.error message;
            Output.Exit.code Internal_error
        | Ok code -> code)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let with_vault_conn vault_path global_vault f =
  with_vault vault_path global_vault (fun vault ->
      match open_vault_conn vault with
      | Error _ as error -> error
      | Ok conn -> with_conn_close conn (fun () -> f vault conn))

let require_api_key () =
  match Sys.getenv_opt "OPENROUTER_API_KEY" with
  | None | Some "" ->
      Error (Output.Exit.code Usage_error, "OPENROUTER_API_KEY is required for search embeddings")
  | Some key -> Ok key

let require_embeddings_enabled vault action =
  if vault.Vault.config.embedding_enabled then Ok ()
  else
    Error
      ( Output.Exit.code Usage_error,
        action ^ " requires embeddings; set embedding.enabled = true and rebuild with embeddings" )

let with_vault_and_key vault_path global_vault f =
  with_vault vault_path global_vault (fun vault ->
      match require_embeddings_enabled vault "this command" with
      | Error (code, message) -> Error (`Exit (code, message))
      | Ok () -> (
          match require_api_key () with
          | Error (code, message) -> Error (`Exit (code, message))
          | Ok key -> f vault key))

type otlp_endpoint = {
  host : string;
  port : int;
  path : string;
}

type otlp_config = {
  endpoint : otlp_endpoint;
  traces_path : string;
  logs_path : string;
  metrics_path : string;
  service_name : string;
}

let getenv_nonempty name =
  match Sys.getenv_opt name with
  | Some value when String.trim value <> "" -> Some (String.trim value)
  | _ -> None

let rec strip_trailing_slash path =
  let length = String.length path in
  if length > 1 && path.[length - 1] = '/' then
    strip_trailing_slash (String.sub path 0 (length - 1))
  else path

let join_otlp_path base suffix =
  match strip_trailing_slash base with
  | "" | "/" -> suffix
  | base -> base ^ suffix

let parse_otlp_host_port env host_port =
  if host_port = "" then Error (env ^ " must include a host")
  else
    match String.rindex_opt host_port ':' with
    | None -> Ok (host_port, 4318)
    | Some index ->
        let host = String.sub host_port 0 index in
        let port_text =
          String.sub host_port (index + 1)
            (String.length host_port - index - 1)
        in
        if host = "" then Error (env ^ " must include a host")
        else
          match int_of_string_opt port_text with
          | Some port when port > 0 && port <= 65535 -> Ok (host, port)
          | _ -> Error (env ^ " has invalid port " ^ port_text)

let parse_otlp_endpoint env raw =
  let prefix = "http://" in
  if String.starts_with ~prefix:"https://" raw then
    Error (env ^ " uses https://, but eta_otel currently supports OTLP/HTTP only")
  else if not (String.starts_with ~prefix raw) then
    Error (env ^ " must be an http:// OTLP endpoint")
  else
    let rest =
      String.sub raw (String.length prefix)
        (String.length raw - String.length prefix)
    in
    let host_port, path =
      match String.index_opt rest '/' with
      | None -> (rest, "")
      | Some index ->
          ( String.sub rest 0 index,
            String.sub rest index (String.length rest - index) )
    in
    match parse_otlp_host_port env host_port with
    | Error _ as error -> error
    | Ok (host, port) -> Ok { host; port; path }

let parse_otlp_env env =
  match getenv_nonempty env with
  | None -> Ok None
  | Some raw -> parse_otlp_endpoint env raw |> Result.map (fun value -> Some value)

let same_otlp_endpoint left right =
  String.equal left.host right.host && left.port = right.port

let path_or_default endpoint default =
  match endpoint with
  | Some { path; _ } when path <> "" && path <> "/" -> path
  | _ -> default

let otlp_config_from_env () =
  let ( let* ) = Result.bind in
  let* base = parse_otlp_env "OTEL_EXPORTER_OTLP_ENDPOINT" in
  let* traces = parse_otlp_env "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT" in
  let* logs = parse_otlp_env "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT" in
  let* metrics = parse_otlp_env "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT" in
  match List.filter_map Fun.id [ traces; logs; metrics; base ] with
  | [] -> Ok None
  | endpoint :: rest ->
      if not (List.for_all (same_otlp_endpoint endpoint) rest) then
        Error
          "Nema OTLP exporter requires traces, logs, and metrics endpoints to use the same host and port"
      else
        let base_path =
          match base with Some endpoint -> endpoint.path | None -> ""
        in
        let signal_default suffix = join_otlp_path base_path suffix in
        let service_name =
          getenv_nonempty "OTEL_SERVICE_NAME" |> Option.value ~default:"nema"
        in
        Ok
          (Some
             {
               endpoint;
               traces_path =
                 path_or_default traces (signal_default "/v1/traces");
               logs_path = path_or_default logs (signal_default "/v1/logs");
               metrics_path =
                 path_or_default metrics (signal_default "/v1/metrics");
               service_name;
             })

let now_ms clock () = int_of_float (Eio.Time.now clock *. 1000.0)

let create_otlp_exporter ~sw ~net ~clock config =
  let runtime_factory tracer = Eta_eio.Runtime.create ~sw ~clock ~tracer () in
  let http_client = Eta_http_eio.Client.make_h1 ~sw ~net () in
  Eta_otel.create ~runtime_factory ~http_client ~clock:(Eta_eio.clock clock)
    ~now_ms:(now_ms clock) ~host:config.endpoint.host
    ~port:config.endpoint.port ~traces_path:config.traces_path
    ~logs_path:config.logs_path ~metrics_path:config.metrics_path
    ~disable_self_metrics:true ~service_name:config.service_name
    ~service_version:version ~scope_name:"nema" ()

let command_name () =
  if Array.length Sys.argv > 1 then Sys.argv.(1) else "unknown"

let command_span pp_error eff =
  eff
  |> Eta.Effect.annotate ~key:"nema.command" ~value:(command_name ())
  |> Eta.Effect.named
       ~error_renderer:(fun error -> Format.asprintf "%a" pp_error error)
       "nema.command"

let run_eta pp_error f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  match otlp_config_from_env () with
  | Error message -> Error message
  | Ok config ->
      let exporter =
        Option.map (create_otlp_exporter ~sw ~net ~clock) config
      in
      let rt =
        match exporter with
        | None -> Eta_eio.Runtime.create ~sw ~clock ()
        | Some exporter ->
            Eta_eio.Runtime.create ~sw ~clock
              ~tracer:(Eta_otel.tracer exporter)
              ~logger:(Eta_otel.logger exporter) ~meter:(Eta_otel.meter exporter)
              ()
      in
      Fun.protect
        ~finally:(fun () ->
          Option.iter (Eta_otel.shutdown ~timeout_s:2.0) exporter)
        (fun () ->
          match Eta.Runtime.run rt (command_span pp_error (f ~sw ~net ~clock)) with
          | Eta.Exit.Ok value -> Ok value
          | Eta.Exit.Error error ->
              Error (Format.asprintf "%a" (Eta.Cause.pp pp_error) error))

let run_effect pp_error eff =
  run_eta pp_error (fun ~sw:_ ~net:_ ~clock:_ -> eff)

let run_effect_with_http pp_error f =
  run_eta pp_error (fun ~sw ~net ~clock ->
      let client = Eta_http_eio.Client.make ~sw ~net ~clock () in
      f client)

let embedding_provider client vault api_key =
  Indexer.openrouter_embedding_provider client ~api_key
    ~model_id:vault.Vault.config.embedding_model
    ~dimensions:vault.config.embedding_dimensions

let embed_query vault key query =
  let api_key = Eta_ai.api_key key in
  let embed client = Query_embed.embed ~http:client ~api_key vault.Vault.config query in
  run_effect_with_http Query_embed.pp_error embed

let with_embedded_conn vault_path global_vault query f =
  with_vault_and_key vault_path global_vault (fun vault key ->
      match embed_query vault key query with
      | Error message -> Error (`Error message)
      | Ok query_vec -> (
          match open_vault_conn vault with
          | Error _ as error -> error
          | Ok conn ->
              with_conn_close conn (fun () ->
                  f vault conn query_vec)))

let run_embedding_phase conn vault key =
  let api_key = Eta_ai.api_key key in
  run_effect_with_http Indexer.pp_error (fun client ->
      Indexer.embed_pending conn ~workspace_root:vault.Vault.root
        (embedding_provider client vault api_key)
        ~batch_size:vault.Vault.config.embedding_batch_size
        ~concurrency:vault.Vault.config.embedding_concurrency ())

let validate_search_args query top =
  if String.trim query = "" then Error "search query must not be empty"
  else if top <= 0 then Error "--top must be positive"
  else Ok ()

let hydrate_hits conn ~relation_names ~backlinks_cap fused =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (section_id, score) :: rest -> (
        match Search.hydrate_hit conn ~relation_names ~backlinks_cap ~section_id with
        | Error error -> Error (Search.show_error error)
        | Ok None -> loop acc rest
        | Ok (Some hit) -> loop ((score, hit) :: acc) rest)
  in
  loop [] fused

let output_ranked_hits conn ~relation_names ~backlinks_cap ~json ~pretty ranked =
  match hydrate_hits conn ~relation_names ~backlinks_cap ranked with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Internal_error
  | Ok hits ->
      List.iter
        (fun (score, hit) ->
          Cli_render.print_json_record ~json ~pretty
            (Cli_render.search_hit_json score hit))
        hits;
      Output.Exit.code Ok

let read_json_argument = function
  | "-" -> Ok (In_channel.input_all stdin)
  | text -> Ok text

let parse_frontmatter_flags flags =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | flag :: rest -> (
        match Note.parse_frontmatter_flag flag with
        | Error error -> Error (Note.show_error error)
        | Ok field -> loop (field :: acc) rest)
  in
  loop [] flags
