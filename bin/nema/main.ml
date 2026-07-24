open Cmdliner
open Nema
[@@@alert "-unsafe_multidomain"]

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

let run_io_effect : type value error.
    (value, error) Eta.Effect.t -> (value, error) result =
 fun effect ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let runtime =
    Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) ()
  in
  match Eta.Runtime.run runtime effect with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error cause -> (
      match Eta.Exit.to_result (Eta.Exit.Error cause) with
      | Some result -> result
      | None -> failwith "I/O effect failed")

let report_release_lock lock =
  match run_io_effect (Lifecycle.release_database_lock lock) with
  | Ok () -> ()
  | Error message ->
      Output.Stderr.error ("database lock release failed: " ^ message)

let close_database conn =
  match run_io_effect (Lifecycle.close_database conn) with
  | Ok () -> ()
  | Error message ->
      Output.Stderr.error ("database close failed: " ^ message)

let read_local_file path =
  Eta.Effect.sync_result (fun () ->
      try Ok (In_channel.with_open_bin path In_channel.input_all)
      with Sys_error message -> Error message)
  |> Eta.Effect.named "nema.cli.read_local_file"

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

let friendly_http_error (error : Eta_http.Error.t) =
  match error.kind with
  | Connect_error _ -> "service is not running"
  | Dns_error _ -> "service address could not be resolved"
  | Connect_timeout _ | Pool_acquire_timeout _ | Response_header_timeout _
  | Response_body_idle_timeout _ | Total_request_timeout _ ->
      "service request timed out"
  | Connection_closed _ | Pool_shutdown ->
      "service connection closed unexpectedly"
  | Tls_handshake_error _ | Tls_certificate_error _ ->
      "secure service connection failed"
  | Decode_error _ -> "service returned an unreadable response"
  | Body_too_large _ -> "service response is too large"
  | Request_body_too_large _ -> "service request is too large"
  | HTTP_status _ | Unsupported_adapter_feature _ | Host_api_unavailable _
  | Host_api_error _ | Host_policy_error _ | Connection_protocol_violation _
  | Hpack_decode_overflow _ | Continuation_flood _
  | Stream_admission_rejected _ | Rst_count_exceeded _
  | Ping_count_exceeded _ | Empty_data_frame_count_exceeded _
  | Window_update_count_exceeded _ | Settings_count_exceeded _
  | Response_header_count_exceeded _ | Header_invalid _ ->
      "service request failed"

let max_response_body_bytes = 64 * 1024 * 1024
let max_embedding_response_body_bytes = 8 * 1024 * 1024

let http_request ?body ?(max_time = 30.) ~method_ url =
  try
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock max_time @@ fun () ->
    let client =
      Eta_http_eio.Client.make_h1_direct ~sw ~net:(Eio.Stdenv.net env)
        ~max_response_body_bytes ()
    in
    let headers, request_body =
      match body with
      | None -> (Eta_http.Core.Header.empty, Eta_http.Request.Empty)
      | Some body ->
          ( Eta_http.Core.Header.unsafe_of_list
              [ ("content-type", "application/json") ],
            Eta_http.Request.Fixed [ Bytes.of_string body ] )
    in
    let request =
      Eta_http.Request.make ~headers ~body:request_body method_ url
    in
    let effect =
      Eta_http.Client.request client request
      |> Eta.Effect.bind (fun (response : Eta_http.Response.t) ->
             Eta_http.Body.Stream.read_all ~max_bytes:max_response_body_bytes
               response.body
             |> Eta.Effect.map (fun body ->
                    (response.status, Bytes.to_string body)))
    in
    let runtime = Eta_eio.Runtime.create ~sw ~clock () in
    match Eta.Runtime.run runtime effect with
    | Eta.Exit.Ok response -> Ok response
    | Eta.Exit.Error cause -> (
        match Eta.Exit.to_result (Eta.Exit.Error cause) with
        | Some (Error error) -> Error (friendly_http_error error)
        | Some (Ok _) -> Error "unexpected HTTP runtime result"
        | None -> Error "HTTP request failed")
  with
  | Eio.Time.Timeout -> Error "connection timed out"
  | Eio.Io _ -> Error "connection failed"
  | Sys_error message -> Error message

let http_post_allow_error url body =
  http_request ~body ~method_:"POST" url

let http_get_allow_error ?(max_time = 30.) url =
  http_request ~max_time ~method_:"GET" url

let get_health ~base_url ~max_time =
  http_get_allow_error ~max_time (base_url ^ "/health")

let handle_response ~json ~pretty ~path ~status body =
  match Output.Json.parse body with
  | Error message ->
      Output.Stderr.error ("invalid service response: " ^ message);
      Output.Exit.code Internal_error
  | Ok value -> (
      match Error.decode_http_response ~status value with
      | Error message ->
          Output.Stderr.error ("invalid service response: " ^ message);
          Output.Exit.code Internal_error
      | Ok (Error.Http_error error) ->
          let rendered =
            if json then Output.Json.to_string (Error.envelope error)
            else
              let code = Error.code_to_string error.code in
              match error.details with
              | Output.Json.Null -> Printf.sprintf "%s: %s" code error.message
              | details ->
                  Printf.sprintf "%s: %s; details=%s" code error.message
                    (Output.Json.to_string details)
          in
          Output.Stderr.error rendered;
          Error.cli_exit error.code
      | Ok (Error.Http_success value) ->
          (match Response_contract.validate ~path ~status value with
          | Error message ->
              Output.Stderr.error ("invalid service response: " ^ message);
              Output.Exit.code Internal_error
          | Ok () ->
              render ~json ~pretty value;
              0))

let with_service f =
  match run_io_effect (Lifecycle.load_base_url ()) with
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
      | Ok (status, response_body) ->
          handle_response ~json ~pretty ~path ~status response_body)

let client_get ~json ~pretty path =
  with_service (fun base_url ->
      match http_get_allow_error (base_url ^ path) with
      | Error message ->
          Output.Stderr.error
            (message ^ "; start the service with `nema serve` or `nema daemon`");
          69
      | Ok (status, response_body) ->
          handle_response ~json ~pretty ~path ~status response_body)

let init_path =
  let doc = "Absolute path to the Obsidian Vault." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"ABSOLUTE_VAULT_PATH" ~doc)

let init_cmd =
  let run path =
    match run_io_effect (Config.init ~absolute_vault_path:path) with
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
    match run_io_effect (read_local_file path) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok source -> (
        match Parser.parse source with
        | Error error ->
            Output.Stderr.error (Format.asprintf "%a" Parse_error.pp error);
            Output.Exit.code Usage_error
        | Ok document ->
            render ~json ~pretty (Ast_json.of_document document);
            0)
  in
  let term = Term.(const run $ json $ pretty $ file) in
  Cmd.v (Cmd.info "parse" ~doc:"Parse a markdown file locally." ~exits:exit_infos) term

let resolve_once resolver =
  let resolved = Atomic.make false in
  fun () ->
    if Atomic.compare_and_set resolved false true then Eio.Promise.resolve resolver ()

let run_service () =
  match run_io_effect (Config.load ()) with
  | Error error ->
      Output.Stderr.error (Config.show_error error);
      Output.Exit.code Usage_error
  | Ok config -> (
      match run_io_effect (Lifecycle.acquire_database_lock ()) with
      | Error message ->
          Output.Stderr.error message;
          Output.Exit.code Usage_error
      | Ok lock_fd ->
          (match run_io_effect (Lifecycle.open_database config) with
          | Error error ->
              report_release_lock lock_fd;
              Output.Stderr.error (Db.show_error error);
              Output.Exit.code Internal_error
          | Ok { conn; embedding_compatible; rebuild_required } ->
              let instance_id = run_io_effect (Service.new_instance_id ()) in
              let base_url = Config.base_url config in
              (match instance_id with
              | Error message ->
                  close_database conn;
                  report_release_lock lock_fd;
                  Output.Stderr.error ("instance id generation failed: " ^ message);
                  Output.Exit.code Internal_error
              | Ok instance_id ->
                  (match
                     run_io_effect
                       (Lifecycle.register_current_instance ~instance_id ~base_url)
                   with
              | Error message ->
                  close_database conn;
                  report_release_lock lock_fd;
                  Output.Stderr.error ("service-state persistence failed: " ^ message);
                  Output.Exit.code Internal_error
              | Ok (persisted_state, rebuild_resumes_first) ->
              let service_ref = ref None in
              let exit_code =
                try
                  Eio_main.run (fun env ->
                      Eio.Switch.run (fun sw ->
                          let net = Eio.Stdenv.net env in
                          let clock = Eio.Stdenv.clock env in
                          let mono_clock = Eio.Stdenv.mono_clock env in
                          let client =
                            Eta_http_eio.Client.make_h1 ~sw ~net
                              ~max_response_body_bytes:
                                max_embedding_response_body_bytes
                              ()
                          in
                          let domain_mgr = Eio.Stdenv.domain_mgr env in
                          let eta_runtime =
                            Eta_eio.Runtime.create ~sw ~clock ()
                          in
                          let maintenance_runtime =
                            Eta_eio.Runtime.create ~sw ~clock ()
                          in
                          let work_observer : Service.work_observer =
                            {
                              run =
                                (fun ~name ~attrs f ->
                                  let effect =
                                    Eta.Effect.sync f
                                    |> Eta.Effect.annotate_all attrs
                                    |> Eta.Effect.named name
                                  in
                                  match Eta.Runtime.run maintenance_runtime effect with
                                  | Eta.Exit.Ok value -> value
                                  | Eta.Exit.Error cause ->
                                      raise
                                        (Eta.Cause.squash
                                           (fun _ ->
                                             Failure
                                               ("maintenance span failed: " ^ name))
                                           cause));
                            }
                          in
                          let run_effect effect =
                            match Eta.Runtime.run eta_runtime effect with
                            | Eta.Exit.Ok value -> Ok value
                            | Eta.Exit.Error cause -> (
                                match Eta.Exit.to_result (Eta.Exit.Error cause) with
                                | Some result -> result
                                | None -> failwith "effect failed")
                          in
                          let run_io : type a error.
                              (a, error) Eta.Effect.t -> (a, error) result =
                           fun effect ->
                            let runtime = Eta_eio.Runtime.create ~sw ~clock () in
                            match Eta.Runtime.run runtime effect with
                            | Eta.Exit.Ok value -> Ok value
                            | Eta.Exit.Error cause -> (
                                match Eta.Exit.to_result (Eta.Exit.Error cause) with
                                | Some result -> result
                                | None -> failwith "I/O effect failed")
                          in
                          let runtime : Service.runtime =
                            {
                              effects =
                                { Service.run = run_effect; run_io };
                              planner =
                                {
                                  Service.run =
                                    (fun f -> Eio.Domain_manager.run domain_mgr f);
                                };
                              now_mono =
                                (fun () ->
                                  Eio.Time.Mono.now mono_clock
                                  |> Mtime.to_uint64_ns |> Int64.to_float
                                  |> fun nanoseconds ->
                                  nanoseconds /. 1_000_000_000.);
                              embedding_provider =
                                (match Sys.getenv_opt "OPENROUTER_API_KEY" with
                                | None | Some "" ->
                                    Service.Provider_unavailable
                                      "OPENROUTER_API_KEY is not set"
                                | Some key ->
                                    Service.Openrouter
                                      {
                                        api_key = Eta_ai.api_key key;
                                        http = client;
                                      });
                            }
                          in
                          let service =
                            Service.create ~config ~conn ~embedding_compatible
                              ~persisted_state ?rebuild_required ~instance_id ~base_url
                              ~runtime ~work_observer ()
                          in
                          service_ref := Some service;
                              let addr =
                                match String.lowercase_ascii config.bind.host with
                                | "localhost" ->
                                    `Tcp
                                      ( Eio.Net.Ipaddr.V4.loopback,
                                        config.bind.port )
                                | host ->
                                    `Tcp
                                      ( Eio_unix.Net.Ipaddr.of_unix
                                          (Unix.inet_addr_of_string host),
                                        config.bind.port )
                              in
                              let handler =
                                Eta_http.Server.Handler.with_default_error_response
                                  (Service.handler service)
                              in
                              let socket =
                                Eio.Net.listen ~sw ~reuse_addr:true ~backlog:128 net
                                  addr
                              in
                              let stop, stop_resolver = Eio.Promise.create () in
                              let resolve_stop = resolve_once stop_resolver in
                              let previous_sigterm =
                                Sys.signal Sys.sigterm
                                  (Sys.Signal_handle (fun _ -> resolve_stop ()))
                                [@alert.unsafe_multidomain ""]
                              in
                              Fun.protect
                                ~finally:(fun () ->
                                  ignore
                                    (Sys.signal Sys.sigterm previous_sigterm
                                    [@alert.unsafe_multidomain ""]))
                                (fun () ->
                              Eio.Fiber.fork ~sw (fun () ->
                                  Eta_http_eio.Server.run_h1_on_socket ~sw ~clock
                                    ~stop ~socket handler);
                              let startup =
                                if rebuild_resumes_first then Ok ()
                                else
                                  match rebuild_required with
                                  | Some reason ->
                                      Output.Stderr.error reason;
                                      Ok ()
                                  | None -> Service.startup_reconcile service
                              in
                              match startup with
                              | Error message ->
                                  resolve_stop ();
                                  Output.Stderr.error message;
                                  70
                              | Ok () ->
                              (* The listening socket exists before every startup
                                 reconciliation and before a resumed in-place
                                 Rebuild performs its own pre-mutation plan. *)
                              Service.resume_pending_rebuild service;
                              Eio.Fiber.fork ~sw (fun () ->
                                  Eio.Fiber.first
                                    (fun () ->
                                      Service.run_background service ~mono_clock
                                        ~stop)
                                    (fun () -> Eio.Promise.await stop));
                              Eio.Promise.await stop;
                              Service.interrupt service;
                              0)))
                with exn ->
                  Output.Stderr.error ("service failed: " ^ Printexc.to_string exn);
                  70
              in
              Option.iter Service.close !service_ref;
              close_database conn;
              (match run_io_effect (Lifecycle.release_database_lock lock_fd) with
              | Ok () -> exit_code
              | Error message ->
                  Output.Stderr.error
                    ("database lock release failed: " ^ message);
                  Output.Exit.code Internal_error)))))

let serve_cmd =
  let run () = run_service () in
  Cmd.v
    (Cmd.info "serve" ~doc:"Run the Nema service in the foreground."
       ~exits:exit_infos)
    Term.(const run $ const ())

let daemon_cmd =
  let run () =
    match run_io_effect (Config.load ()) with
    | Error error ->
        Output.Stderr.error (Config.show_error error);
        Output.Exit.code Usage_error
    | Ok config ->
        let base_url = Config.base_url config in
        let executable =
          if Array.length Sys.argv > 0 then Sys.argv.(0) else "nema"
        in
        (match
          run_io_effect
            (Lifecycle.start_daemon ~get_health ~executable ~base_url)
        with
        | Ok pid ->
            print_endline (string_of_int pid);
            0
        | Error (Lifecycle.Readiness_rebuild_required message) ->
            Output.Stderr.error
              (message ^ "; the Service remains running for `nema rebuild`");
            65
        | Error error ->
            Output.Stderr.error
              (Lifecycle.readiness_error_message error
             ^ "; inspect `nema doctor` and run `nema rebuild` if required");
            Lifecycle.readiness_error_exit error)
  in
  Cmd.v
    (Cmd.info "daemon" ~doc:"Start the Nema service in the background."
       ~exits:exit_infos)
    Term.(const run $ const ())

let status_cmd =
  let run json pretty =
    match run_io_effect (Lifecycle.inspect_registered ~get_health) with
    | Error Lifecycle.No_registered_service ->
        Output.Stderr.error "no running service is registered";
        69
    | Error problem ->
        Output.Stderr.error (Lifecycle.readiness_error_message problem);
        Lifecycle.readiness_error_exit problem
    | Ok inspection ->
        render ~json ~pretty
          (Output.Json.Object
             [
               ("process_alive", Output.Json.Bool inspection.process_alive);
               ("http_healthy", Output.Json.Bool inspection.http_healthy);
               ("identity_matches", Output.Json.Bool inspection.identity_matches);
               ("health", inspection.health);
             ]);
        (match inspection.problem with
        | None -> 0
        | Some problem ->
            Output.Stderr.error (Lifecycle.readiness_error_message problem);
            Lifecycle.readiness_error_exit problem)
  in
  Cmd.v
    (Cmd.info "status" ~doc:"Show process, HTTP, and identity status."
       ~exits:exit_infos)
    Term.(const run $ json $ pretty)

let doctor_cmd =
  let run json pretty = client_get ~json ~pretty "/health" in
  Cmd.v
    (Cmd.info "doctor" ~doc:"Show full service health checks." ~exits:exit_infos)
    Term.(const run $ json $ pretty)

let stop_cmd =
  let run () =
    match
      run_io_effect
        (Lifecycle.stop_registered ~get_health ~wait_for_exit:false)
    with
    | Ok () -> 0
    | Error error ->
        Output.Stderr.error (Lifecycle.readiness_error_message error);
        Lifecycle.readiness_error_exit error
  in
  Cmd.v
    (Cmd.info "stop" ~doc:"Stop the identity-verified service."
       ~exits:exit_infos)
    Term.(const run $ const ())

let restart_cmd =
  let run () =
    match
      run_io_effect
        (Lifecycle.stop_registered ~get_health ~wait_for_exit:true)
    with
    | Error error ->
        Output.Stderr.error (Lifecycle.readiness_error_message error);
        Lifecycle.readiness_error_exit error
    | Ok () -> (
        match run_io_effect (Config.load ()) with
        | Error error ->
            Output.Stderr.error (Config.show_error error);
            Output.Exit.code Usage_error
        | Ok config ->
            let base_url = Config.base_url config in
            let executable =
              if Array.length Sys.argv > 0 then Sys.argv.(0) else "nema"
            in
            match
              run_io_effect
                (Lifecycle.start_daemon ~get_health ~executable ~base_url)
            with
            | Ok pid ->
                print_endline (string_of_int pid);
                0
            | Error error ->
                Output.Stderr.error (Lifecycle.readiness_error_message error);
                Lifecycle.readiness_error_exit error)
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
