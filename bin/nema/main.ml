open Cmdliner
open Nema

let exit_infos =
  let open Cmd.Exit in
  [
    info 0 ~doc:"Success.";
    info 64 ~doc:"Invalid request / not found / ambiguous / mutating Cypher.";
    info 65 ~doc:"Embedding incomplete or rebuild required.";
    info 69 ~doc:"Service unavailable, connection failure, or timeout.";
    info 70 ~doc:"Internal error.";
  ]

let json =
  let doc = "Force JSONL output." in
  Arg.(value & flag & info [ "json" ] ~doc)

let pretty =
  let doc = "Force human-readable output." in
  Arg.(value & flag & info [ "pretty" ] ~doc)

let help_default = Term.(ret (const (`Help (`Pager, None))))

let render ~json ~pretty value =
  let mode = Output.Mode.resolve ~json:(Some json) ~pretty:(Some pretty) () in
  match mode with
  | Output.Mode.Compact ->
      (match value with
      | Output.Json.List items ->
          List.iter
            (fun item -> print_endline (Output.Json.to_string item))
            items
      | other -> print_endline (Output.Json.to_string other))
  | Pretty -> print_endline (Output.Json.to_string ~pretty:true value)

let load_base_url () =
  match Config.load () with
  | Ok config -> Ok (Config.base_url config)
  | Error error -> Error (Config.show_error error)

let http_get url =
  try
    let uri = url in
    let cmd = Printf.sprintf "curl -sS -f --max-time 30 %s" (Filename.quote uri) in
    let ic = Unix.open_process_in cmd in
    let body = In_channel.input_all ic in
    match Unix.close_process_in ic with
    | Unix.WEXITED 0 -> Ok body
    | _ -> Error "connection failed"
  with Sys_error message -> Error message

let http_post url body =
  try
    let cmd =
      Printf.sprintf
        "curl -sS -f --max-time 30 -H %s -d %s %s"
        (Filename.quote "content-type: application/json")
        (Filename.quote body) (Filename.quote url)
    in
    let ic = Unix.open_process_in cmd in
    let body = In_channel.input_all ic in
    match Unix.close_process_in ic with
    | Unix.WEXITED 0 -> Ok body
    | Unix.WEXITED 22 ->
        (* curl -f treats HTTP errors as 22; still return body if any via non -f *)
        Error "http_error"
    | _ -> Error "connection failed"
  with Sys_error message -> Error message

let http_post_allow_error url body =
  try
    let cmd =
      Printf.sprintf
        "curl -sS --max-time 30 -H %s -d %s -w %s %s"
        (Filename.quote "content-type: application/json")
        (Filename.quote body)
        (Filename.quote "\n%{http_code}")
        (Filename.quote url)
    in
    let ic = Unix.open_process_in cmd in
    let text = In_channel.input_all ic in
    match Unix.close_process_in ic with
    | Unix.WEXITED 0 | Unix.WEXITED 22 -> (
        match String.rindex_opt text '\n' with
        | None -> Error "connection failed"
        | Some index ->
            let body = String.sub text 0 index in
            let code =
              String.sub text (index + 1) (String.length text - index - 1)
              |> String.trim
            in
            (match int_of_string_opt code with
            | None -> Error "connection failed"
            | Some code -> Ok (code, body)))
    | _ -> Error "connection failed"
  with Sys_error message -> Error message

let http_get_allow_error ?(max_time = 30.) url =
  try
    let cmd =
      Printf.sprintf "curl -sS --max-time %g -w %s %s" max_time
        (Filename.quote "\n%{http_code}") (Filename.quote url)
    in
    let ic = Unix.open_process_in cmd in
    let text = In_channel.input_all ic in
    match Unix.close_process_in ic with
    | Unix.WEXITED 0 | Unix.WEXITED 22 -> (
        match String.rindex_opt text '\n' with
        | None -> Error "connection failed"
        | Some index ->
            let body = String.sub text 0 index in
            let code =
              String.sub text (index + 1) (String.length text - index - 1)
              |> String.trim
            in
            (match int_of_string_opt code with
            | None -> Error "connection failed"
            | Some code -> Ok (code, body)))
    | _ -> Error "connection failed"
  with Sys_error message -> Error message

type readiness_wait_error =
  | Readiness_unavailable of string
  | Invalid_readiness_state of string
  | Identity_verification_failed of string

let readiness_error_message = function
  | Readiness_unavailable message
  | Invalid_readiness_state message
  | Identity_verification_failed message ->
      message

let wait_for_ready_instance ~base_url ~expected_pid ~timeout_seconds =
  let deadline = Unix.gettimeofday () +. timeout_seconds in
  let rec wait () =
    let remaining = deadline -. Unix.gettimeofday () in
    if remaining <= 0. then
      Error (Readiness_unavailable "service failed to become structurally ready")
    else
      match Service_state.load () with
      | Error message ->
          Error (Invalid_readiness_state ("invalid service state: " ^ message))
      | Ok { instance = Some instance; _ }
        when instance.pid = expected_pid && instance.base_url = base_url -> (
          match
            http_get_allow_error ~max_time:(min 0.25 remaining)
              (base_url ^ "/health")
          with
          | Ok (200, body) -> (
              match Output.Json.parse body with
              | Error message ->
                  Error
                    (Invalid_readiness_state
                       ("invalid service health response: " ^ message))
              | Ok health -> (
                  match Health.decode_instance_status health with
                  | Error message ->
                      Error
                        (Invalid_readiness_state
                           ("invalid service health response: " ^ message))
                  | Ok (pid, instance_id, ready) ->
                      if
                        ready && pid = expected_pid
                        && instance_id = instance.id
                      then Ok ()
                      else retry ()))
          | Ok _ | Error _ -> retry ())
      | Ok _ -> retry ()
  and retry () =
    let remaining = deadline -. Unix.gettimeofday () in
    if remaining <= 0. then
      Error (Readiness_unavailable "service failed to become structurally ready")
    else (
      Unix.sleepf (min 0.1 remaining);
      wait ())
  in
  wait ()

let process_is_running pid =
  try
    Unix.kill pid 0;
    true
  with
  | Unix.Unix_error (Unix.ESRCH, _, _) -> false
  | Unix.Unix_error _ -> true

let rec wait_for_process_exit pid attempts =
  if not (process_is_running pid) then Ok ()
  else if attempts <= 0 then Error "timed out waiting for service stop"
  else (
    Unix.sleepf 0.1;
    wait_for_process_exit pid (attempts - 1))

let decode_response body =
  match Output.Json.parse body with
  | Error message ->
      Output.Stderr.error ("invalid service response: " ^ message);
      Output.Exit.code Internal_error
  | Ok (Output.Json.Object fields as json) -> (
      match List.assoc_opt "error" fields with
      | Some error_json -> (
          match Error.of_json error_json with
          | Error message ->
              Output.Stderr.error message;
              Output.Exit.code Internal_error
          | Ok error ->
              Output.Stderr.error error.message;
              Error.cli_exit error.code)
      | None ->
          render ~json:false ~pretty:false json;
          0)
  | Ok json ->
      render ~json:false ~pretty:false json;
      0

let with_service f =
  match load_base_url () with
  | Error message ->
      Output.Stderr.error
        (message ^ "; start the service with `nema serve` or `nema daemon`");
      69
  | Ok base_url -> f base_url

let client_post ~json ~pretty path body =
  with_service (fun base_url ->
      match http_post_allow_error (base_url ^ path) body with
      | Error message ->
          Output.Stderr.error
            (message ^ "; start the service with `nema serve` or `nema daemon`");
          69
      | Ok (_code, response_body) -> (
          match Output.Json.parse response_body with
          | Error message ->
              Output.Stderr.error ("invalid service response: " ^ message);
              Output.Exit.code Internal_error
          | Ok (Output.Json.Object fields as value) -> (
              match List.assoc_opt "error" fields with
              | Some error_json -> (
                  match Error.of_json error_json with
                  | Error message ->
                      Output.Stderr.error message;
                      Output.Exit.code Internal_error
                  | Ok error ->
                      Output.Stderr.error error.message;
                      Error.cli_exit error.code)
              | None ->
                  render ~json ~pretty value;
                  0)
          | Ok value ->
              render ~json ~pretty value;
              0))

let client_get ~json ~pretty path =
  with_service (fun base_url ->
      match http_get_allow_error (base_url ^ path) with
      | Error message ->
          Output.Stderr.error
            (message ^ "; start the service with `nema serve` or `nema daemon`");
          69
      | Ok (_code, response_body) -> (
          match Output.Json.parse response_body with
          | Error message ->
              Output.Stderr.error ("invalid service response: " ^ message);
              Output.Exit.code Internal_error
          | Ok (Output.Json.Object fields as value) -> (
              match List.assoc_opt "error" fields with
              | Some error_json -> (
                  match Error.of_json error_json with
                  | Error message ->
                      Output.Stderr.error message;
                      Output.Exit.code Internal_error
                  | Ok error ->
                      Output.Stderr.error error.message;
                      Error.cli_exit error.code)
              | None ->
                  render ~json ~pretty value;
                  0)
          | Ok value ->
              render ~json ~pretty value;
              0))

let init_path =
  let doc = "Absolute path to the Obsidian Vault." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"ABSOLUTE_VAULT_PATH" ~doc)

let init_cmd =
  let run path =
    match Config.init ~absolute_vault_path:path with
    | Error error ->
        Output.Stderr.error (Config.show_error error);
        Output.Exit.code Usage_error
    | Ok config_path ->
        print_endline config_path;
        0
  in
  let term = Term.(const run $ init_path) in
  Cmd.v (Cmd.info "init" ~doc:"Write user-level Nema config for a Vault." ~exits:exit_infos) term

let file =
  let doc = "Markdown file to parse." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE" ~doc)

let parse_cmd =
  let run json pretty path =
    match
      try Ok (In_channel.with_open_bin path In_channel.input_all)
      with Sys_error message -> Error message
    with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok source -> (
        match Parser.parse source with
        | Error error ->
            Output.Stderr.error (Format.asprintf "%a" Parse_error.pp error);
            Output.Exit.code Usage_error
        | Ok document ->
            render ~json ~pretty (Json_view.of_document document);
            0)
  in
  let term = Term.(const run $ json $ pretty $ file) in
  Cmd.v (Cmd.info "parse" ~doc:"Parse a markdown file locally." ~exits:exit_infos) term

let acquire_lock () = Paths.try_acquire_db_lock ()

let persist_instance ~instance_id ~base_url =
  let state =
    match Service_state.load () with
    | Ok state -> state
    | Error message -> failwith message
  in
  let state =
    {
      state with
      instance =
        Some
          {
            id = instance_id;
            pid = Unix.getpid ();
            base_url;
            started_at = Time_util.now_unix ();
          };
    }
  in
  match Service_state.save state with
  | Ok () -> ()
  | Error message -> failwith message

let run_service () =
  match Config.load () with
  | Error error ->
      Output.Stderr.error (Config.show_error error);
      Output.Exit.code Usage_error
  | Ok config -> (
      match acquire_lock () with
      | Error message ->
          Output.Stderr.error message;
          Output.Exit.code Usage_error
      | Ok lock_fd ->
          let embedding_config = Embedding_config.of_config config in
          let db_path = Paths.database_path () in
          (match Db.open_existing ~path:db_path ~embedding_config with
          | Error error ->
              Unix.close lock_fd;
              Output.Stderr.error (Db.show_error error);
              Output.Exit.code Internal_error
          | Ok { conn; embedding_compatible; rebuild_required } ->
              let instance_id = Nema.Private.Ids.instance () in
              let base_url = Config.base_url config in
              persist_instance ~instance_id ~base_url;
              let service =
                Service.create ~config ~conn ~embedding_compatible
                  ?rebuild_required ~instance_id ~base_url ()
              in
              let exit_code =
                try
                  Eio_main.run (fun env ->
                      Eio.Switch.run (fun sw ->
                          let net = Eio.Stdenv.net env in
                          let clock = Eio.Stdenv.clock env in
                          let client =
                            Eta_http_eio.Client.make_h1 ~sw ~net ()
                          in
                          Service.set_http_client service client;
                          let runtime =
                            Eta_eio.Runtime.create ~sw ~clock ()
                          in
                          Service.set_effect_runner service
                            {
                              Service.run =
                                (fun effect ->
                                  match Eta.Runtime.run runtime effect with
                                  | Eta.Exit.Ok value -> Ok value
                                  | Eta.Exit.Error cause -> (
                                      match
                                        Eta.Exit.to_result
                                          (Eta.Exit.Error cause)
                                      with
                                      | Some (Error message) -> Error message
                                      | Some (Ok _) -> Error "unexpected ok"
                                      | None -> Error "effect failed"));
                            };
                          let startup =
                            match rebuild_required with
                            | Some reason ->
                                Output.Stderr.error reason;
                                Service.set_ready service false;
                                Ok ()
                            | None -> Service.startup_reconcile service
                          in
                          match startup with
                          | Error message ->
                              Output.Stderr.error message;
                              70
                          | Ok () ->
                              (* A Rebuild must finish before queries become
                                 available. Sync embedding work resumes in the
                                 maintenance fiber after HTTP is listening. *)
                              Service.resume_pending_rebuild service;
                              let addr =
                                match String.lowercase_ascii config.bind.host with
                                | "127.0.0.1" | "localhost" ->
                                    `Tcp
                                      ( Eio.Net.Ipaddr.V4.loopback,
                                        config.bind.port )
                                | "::1" ->
                                    `Tcp
                                      ( Eio.Net.Ipaddr.V6.loopback,
                                        config.bind.port )
                                | _ ->
                                    `Tcp
                                      ( Eio.Net.Ipaddr.V4.loopback,
                                        config.bind.port )
                              in
                              let handler =
                                Eta_http.Server.Handler.with_default_error_response
                                  (Service.handler service)
                              in
                              Eio.Fiber.fork ~sw (fun () ->
                                  while true do
                                    Eio.Time.sleep clock 0.5;
                                    Service.run_maintenance_once service;
                                    Service.process_embeddings_once service
                                      ~bypass_quiet:false
                                  done);
                              Eta_http_eio.Server.run_h1 ~sw ~net ~clock ~addr
                                handler;
                              0))
                with exn ->
                  Output.Stderr.error ("service failed: " ^ Printexc.to_string exn);
                  70
              in
              Service.close service;
              Db.close_connection conn;
              Unix.close lock_fd;
              exit_code))

let serve_cmd =
  let run () = run_service () in
  Cmd.v
    (Cmd.info "serve" ~doc:"Run the Nema service in the foreground."
       ~exits:exit_infos)
    Term.(const run $ const ())

let daemon_cmd =
  let run () =
    match Config.load () with
    | Error error ->
        Output.Stderr.error (Config.show_error error);
        Output.Exit.code Usage_error
    | Ok config ->
        let log_path = Paths.daemon_log_path () in
        ignore (Paths.ensure_state_dir ());
        let self =
          if Array.length Sys.argv > 0 then Sys.argv.(0) else "nema"
        in
        let cmd =
          Printf.sprintf "nohup %s serve >>%s 2>&1 & echo $!"
            (Filename.quote self) (Filename.quote log_path)
        in
        let ic = Unix.open_process_in cmd in
        let pid_text = String.trim (In_channel.input_all ic) in
        ignore (Unix.close_process_in ic);
        (* Wait briefly for readiness. *)
        let base_url = Config.base_url config in
        (match int_of_string_opt pid_text with
        | None ->
            Output.Stderr.error "daemon did not return a valid process id";
            70
        | Some expected_pid -> (
            match
              wait_for_ready_instance ~base_url ~expected_pid
                ~timeout_seconds:5.
            with
            | Ok () ->
                print_endline pid_text;
                0
            | Error error ->
                Output.Stderr.error
                  (readiness_error_message error
                 ^ "; inspect `nema doctor` and run `nema rebuild` if required");
                (match error with
                | Readiness_unavailable _ -> 69
                | Invalid_readiness_state _ -> 70
                | Identity_verification_failed _ -> 64)))
  in
  Cmd.v
    (Cmd.info "daemon" ~doc:"Start the Nema service in the background."
       ~exits:exit_infos)
    Term.(const run $ const ())

let status_cmd =
  let run json pretty =
    match Service_state.load () with
    | Error message ->
        Output.Stderr.error message;
        70
    | Ok { instance = None; _ } ->
        Output.Stderr.error "no running service is registered";
        69
    | Ok { instance = Some instance; _ } -> (
        match http_get_allow_error (instance.base_url ^ "/health") with
        | Error message ->
            Output.Stderr.error
              (message ^ "; start the service with `nema serve` or `nema daemon`");
            69
        | Ok (code, body) when code < 200 || code >= 300 ->
            Output.Stderr.error ("service health HTTP " ^ string_of_int code);
            69
        | Ok (_, body) -> (
            match Output.Json.parse body with
            | Error message ->
                Output.Stderr.error message;
                70
            | Ok (Output.Json.Object _ as value) -> (
                match Health.decode_instance_status value with
                | Error message ->
                    Output.Stderr.error
                      ("invalid service health response: " ^ message);
                    70
                | Ok (pid, id, _ready)
                  when Service_state.identity_matches instance ~instance_id:id
                         ~pid ->
                    render ~json ~pretty (Health.compact_json value);
                    0
                | Ok _ ->
                    Output.Stderr.error
                      "running service identity does not match the registry";
                    69)
            | Ok _ ->
                Output.Stderr.error "invalid service health response";
                70))
  in
  Cmd.v
    (Cmd.info "status" ~doc:"Show compact service health." ~exits:exit_infos)
    Term.(const run $ json $ pretty)

let doctor_cmd =
  let run json pretty = client_get ~json ~pretty "/health" in
  Cmd.v
    (Cmd.info "doctor" ~doc:"Show full service health checks." ~exits:exit_infos)
    Term.(const run $ json $ pretty)

let stop_cmd =
  let run () =
    match Service_state.load () with
    | Error message ->
        Output.Stderr.error message;
        70
    | Ok { instance = None; _ } ->
        Output.Stderr.error "no running service is registered";
        64
    | Ok { instance = Some instance; _ } -> (
        match http_get_allow_error (instance.base_url ^ "/health") with
        | Ok (200, body) -> (
            match Output.Json.parse body with
            | Error message ->
                Output.Stderr.error
                  ("invalid health response during stop: " ^ message);
                70
            | Ok health -> (
                match Health.decode_instance_status health with
                | Error message ->
                    Output.Stderr.error
                      ("invalid health response during stop: " ^ message);
                    70
                | Ok (pid, id, _ready)
                  when Service_state.identity_matches instance ~instance_id:id
                         ~pid -> (
                    try
                      Unix.kill pid Sys.sigterm;
                      0
                    with Unix.Unix_error (_, _, message) ->
                      Output.Stderr.error message;
                      70)
                | Ok _ ->
                    Output.Stderr.error
                      "refusing to stop process that failed identity verification";
                    64))
        | _ ->
            Output.Stderr.error
              "service health check failed; refusing to signal stale pid";
            69)
  in
  Cmd.v (Cmd.info "stop" ~doc:"Stop the identity-verified service." ~exits:exit_infos)
    Term.(const run $ const ())

let restart_cmd =
  let verified_stop (instance : Service_state.instance) =
    match http_get_allow_error (instance.Service_state.base_url ^ "/health") with
    | Error _ ->
        Error
          (Readiness_unavailable
             "service health check failed; refusing to signal stale pid")
    | Ok (code, _) when code <> 200 ->
        Error
          (Readiness_unavailable
             "service health check failed; refusing to signal stale pid")
    | Ok (_, body) -> (
        match Output.Json.parse body with
        | Error message ->
            Error
              (Invalid_readiness_state
                 ("invalid health response during restart: " ^ message))
        | Ok health -> (
            match Health.decode_instance_status health with
            | Error message ->
                Error
                  (Invalid_readiness_state
                     ("invalid health response during restart: " ^ message))
            | Ok (pid, id, _ready)
              when Service_state.identity_matches instance ~instance_id:id ~pid ->
              (
                match
                  try Ok (Unix.kill pid Sys.sigterm) with
                  | Unix.Unix_error (_, _, message) -> Error message
                with
                | Error message -> Error (Readiness_unavailable message)
                | Ok () -> (
                    match wait_for_process_exit pid 50 with
                    | Ok () -> Ok ()
                    | Error message -> Error (Readiness_unavailable message)))
            | Ok _ ->
                Error
                  (Identity_verification_failed
                     "refusing to restart process that failed identity verification")))
  in
  let start_and_wait () =
    match Config.load () with
    | Error error ->
        Error (Invalid_readiness_state (Config.show_error error))
    | Ok config ->
        let self =
          if Array.length Sys.argv > 0 then Sys.argv.(0) else "nema"
        in
        let log_path = Paths.daemon_log_path () in
        ignore (Paths.ensure_state_dir ());
        let cmd =
          Printf.sprintf "nohup %s serve >>%s 2>&1 & echo $!"
            (Filename.quote self) (Filename.quote log_path)
        in
        let ic = Unix.open_process_in cmd in
        let pid_text = String.trim (In_channel.input_all ic) in
        ignore (Unix.close_process_in ic);
        let expected = int_of_string_opt pid_text in
        let base_url = Config.base_url config in
        (match expected with
        | None ->
            Error
              (Invalid_readiness_state
                 "restarted service did not return a valid process id")
        | Some expected_pid -> (
            match
              wait_for_ready_instance ~base_url ~expected_pid
                ~timeout_seconds:5.
            with
            | Ok () -> Ok pid_text
            | Error error -> Error error))
  in
  let run () =
    match Service_state.load () with
    | Error message ->
        Output.Stderr.error message;
        70
    | Ok { instance = None; _ } ->
        Output.Stderr.error "no running service is registered";
        64
    | Ok { instance = Some instance; _ } -> (
        match verified_stop instance with
        | Error error ->
            Output.Stderr.error (readiness_error_message error);
            (match error with
            | Identity_verification_failed _ -> 64
            | Readiness_unavailable _ -> 69
            | Invalid_readiness_state _ -> 70)
        | Ok () -> (
            match start_and_wait () with
            | Error error ->
                Output.Stderr.error (readiness_error_message error);
                (match error with
                | Readiness_unavailable _ -> 69
                | Invalid_readiness_state _ -> 70
                | Identity_verification_failed _ -> 64)
            | Ok pid_text ->
                print_endline pid_text;
                0))
  in
  Cmd.v
    (Cmd.info "restart" ~doc:"Restart the background service." ~exits:exit_infos)
    Term.(const run $ const ())

let id_arg =

  let doc = "Job id." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"ID" ~doc)

let sync_status_cmd =
  let run json pretty id = client_get ~json ~pretty ("/sync/" ^ id) in
  Cmd.v
    (Cmd.info "status" ~doc:"Show Sync job status.")
    Term.(const run $ json $ pretty $ id_arg)

(* `nema sync` posts; `nema sync status ID` inspects. *)
let sync_top =
  let default json pretty = client_post ~json ~pretty "/sync" "{}" in
  let status json pretty id = client_get ~json ~pretty ("/sync/" ^ id) in
  let status_cmd =
    Cmd.v (Cmd.info "status") Term.(const status $ json $ pretty $ id_arg)
  in
  Cmd.group
    ~default:Term.(const default $ json $ pretty)
    (Cmd.info "sync" ~doc:"Submit or inspect Sync." ~exits:exit_infos)
    [ status_cmd ]

let rebuild_top =
  let default json pretty = client_post ~json ~pretty "/rebuild" "{}" in
  let status json pretty id = client_get ~json ~pretty ("/rebuild/" ^ id) in
  let status_cmd =
    Cmd.v (Cmd.info "status") Term.(const status $ json $ pretty $ id_arg)
  in
  Cmd.group
    ~default:Term.(const default $ json $ pretty)
    (Cmd.info "rebuild" ~doc:"Submit or inspect Rebuild." ~exits:exit_infos)
    [ status_cmd ]

let query_arg =
  let doc = "Query string." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY" ~doc)

let top_arg =
  let doc = "Maximum hits." in
  Arg.(value & opt (some int) None & info [ "top" ] ~docv:"N" ~doc)

let search_body query top =
  let fields =
    [ ("query", Output.Json.String query) ]
    @
    match top with
    | None -> []
    | Some n -> [ ("top", Output.Json.Int n) ]
  in
  Output.Json.to_string (Output.Json.Object fields)

let search_cmd =
  let run json pretty query top =
    client_post ~json ~pretty "/search" (search_body query top)
  in
  Cmd.v (Cmd.info "search" ~doc:"BM25 search." ~exits:exit_infos)
    Term.(const run $ json $ pretty $ query_arg $ top_arg)

let vsearch_cmd =
  let run json pretty query top =
    client_post ~json ~pretty "/vsearch" (search_body query top)
  in
  Cmd.v (Cmd.info "vsearch" ~doc:"Vector search." ~exits:exit_infos)
    Term.(const run $ json $ pretty $ query_arg $ top_arg)

let query_cmd =
  let run json pretty query top =
    client_post ~json ~pretty "/query" (search_body query top)
  in
  Cmd.v (Cmd.info "query" ~doc:"Hybrid search." ~exits:exit_infos)
    Term.(const run $ json $ pretty $ query_arg $ top_arg)

let note_ref =
  Arg.(required & pos 0 (some string) None & info [] ~docv:"REF" ~doc:"Note ref.")

let note_show_cmd =
  let run json pretty ref_ =
    let body =
      Output.Json.to_string
        (Output.Json.Object [ ("ref", Output.Json.String ref_) ])
    in
    client_post ~json ~pretty "/note/show" body
  in
  Cmd.v (Cmd.info "show" ~doc:"Show a note.") Term.(const run $ json $ pretty $ note_ref)

let note_cmd =
  Cmd.group (Cmd.info "note" ~doc:"Note operations." ~exits:exit_infos)
    [ note_show_cmd ]

let cypher_arg =
  Arg.(required & pos 0 (some string) None & info [] ~docv:"CYPHER" ~doc:"Read-only Cypher.")

let cypher_cmd =
  let run json pretty query =
    let body =
      Output.Json.to_string
        (Output.Json.Object [ ("query", Output.Json.String query) ])
    in
    client_post ~json ~pretty "/cypher" body
  in
  Cmd.v (Cmd.info "cypher" ~doc:"Run read-only Cypher." ~exits:exit_infos)
    Term.(const run $ json $ pretty $ cypher_arg)

let graph_ref =
  Arg.(required & pos 0 (some string) None & info [] ~docv:"REF" ~doc:"Document ref.")

let graph_links_cmd =
  let run json pretty ref_ =
    let body =
      Output.Json.to_string
        (Output.Json.Object [ ("ref", Output.Json.String ref_) ])
    in
    client_post ~json ~pretty "/graph/links" body
  in
  Cmd.v (Cmd.info "links") Term.(const run $ json $ pretty $ graph_ref)

let graph_backlinks_cmd =
  let run json pretty ref_ =
    let body =
      Output.Json.to_string
        (Output.Json.Object [ ("ref", Output.Json.String ref_) ])
    in
    client_post ~json ~pretty "/graph/backlinks" body
  in
  Cmd.v (Cmd.info "backlinks") Term.(const run $ json $ pretty $ graph_ref)

let graph_tag =
  Arg.(required & pos 0 (some string) None & info [] ~docv:"TAG" ~doc:"Tag.")

let graph_tagged_cmd =
  let run json pretty tag =
    let body =
      Output.Json.to_string
        (Output.Json.Object [ ("tag", Output.Json.String tag) ])
    in
    client_post ~json ~pretty "/graph/tagged" body
  in
  Cmd.v (Cmd.info "tagged") Term.(const run $ json $ pretty $ graph_tag)

let graph_orphans_cmd =
  let run json pretty =
    client_post ~json ~pretty "/graph/orphans" "{}"
  in
  Cmd.v (Cmd.info "orphans") Term.(const run $ json $ pretty)

let graph_neighborhood_cmd =
  let depth =
    Arg.(value & opt int 1 & info [ "depth" ] ~docv:"N" ~doc:"Neighborhood depth.")
  in
  let run json pretty ref_ depth =
    let body =
      Output.Json.to_string
        (Output.Json.Object
           [
             ("ref", Output.Json.String ref_);
             ("depth", Output.Json.Int depth);
           ])
    in
    client_post ~json ~pretty "/graph/neighborhood" body
  in
  Cmd.v (Cmd.info "neighborhood") Term.(const run $ json $ pretty $ graph_ref $ depth)

let graph_cmd =
  Cmd.group (Cmd.info "graph" ~doc:"Graph operations." ~exits:exit_infos)
    [
      graph_links_cmd;
      graph_backlinks_cmd;
      graph_tagged_cmd;
      graph_orphans_cmd;
      graph_neighborhood_cmd;
    ]

let () =
  Random.self_init ();
  let cmds =
    [
      init_cmd;
      parse_cmd;
      serve_cmd;
      daemon_cmd;
      status_cmd;
      doctor_cmd;
      stop_cmd;
      restart_cmd;
      sync_top;
      rebuild_top;
      search_cmd;
      vsearch_cmd;
      query_cmd;
      note_cmd;
      cypher_cmd;
      graph_cmd;
    ]
  in
  let info = Cmd.info "nema" ~doc:"Obsidian as a service." ~exits:exit_infos in
  exit (Cmd.eval' (Cmd.group ~default:help_default info cmds))
