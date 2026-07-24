open Nema
module Paths = Nema__Paths
module Service_state = Nema__Service_state

let run_eta_effect : type value error.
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

let config_load_file path = run_eta_effect (Config.load_file path)
let config_load () = run_eta_effect (Config.load ())
let config_init ~absolute_vault_path =
  run_eta_effect (Config.init ~absolute_vault_path)
let vault_read_file vault ~vault_path =
  run_eta_effect (Vault.read_file vault ~vault_path)
let vault_walk vault = run_eta_effect (Vault.walk vault)

let test_filter_path_and_tag () =
  let json =
    Output.Json.Object
      [
        ( "all",
          Output.Json.List
            [
              Output.Json.Object
                [
                  ( "path",
                    Output.Json.Object
                      [
                        ("op", Output.Json.String "eq");
                        ("value", Output.Json.String "notes/a.md");
                      ] );
                ];
              Output.Json.Object [ ("tag", Output.Json.String "inbox") ];
            ] );
      ]
  in
  match Filter.parse (Some json) with
  | Error message -> Alcotest.fail message
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_all [ path; tag ] -> (
          match (Filter.view path, Filter.view tag) with
          | V_path _, V_tag "inbox" -> ()
          | _ -> Alcotest.fail "unexpected filter children")
      | _ -> Alcotest.fail "unexpected filter shape")
  | Ok _ -> Alcotest.fail "unexpected filter shape"

let test_filter_path_and_tag_validation () =
  let bad_paths =
    [
      "/abs.md";
      "a//b.md";
      "a/../b.md";
      "a/./b.md";
      "trailing/";
    ]
  in
  List.iter
    (fun value ->
      match
        Filter.parse
          (Some
             (Output.Json.Object
                [
                  ( "path",
                    Output.Json.Object
                      [
                        ("op", Output.Json.String "eq");
                        ("value", Output.Json.String value);
                      ] );
                ]))
      with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail ("expected reject path " ^ value))
    bad_paths;
  (match
     Filter.parse
       (Some (Output.Json.Object [ ("tag", Output.Json.String "#inbox") ]))
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected reject leading #");
  match
    Filter.parse (Some (Output.Json.Object [ ("tag", Output.Json.String "") ]))
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected reject empty tag"

let test_filter_singleton_all_and_any () =
  let all_one =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "all",
                Output.Json.List
                  [ Output.Json.Object [ ("tag", Output.Json.String "solo") ] ] );
            ]))
  in
  (match all_one with
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_all [ tag ] when Filter.view tag = V_tag "solo" -> ()
      | _ -> Alcotest.fail "unexpected singleton all")
  | Ok _ -> Alcotest.fail "unexpected singleton all"
  | Error e -> Alcotest.fail e);
  let any_one =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "any",
                Output.Json.List
                  [
                    Output.Json.Object
                      [
                        ( "path",
                          Output.Json.Object
                            [
                              ("op", Output.Json.String "eq");
                              ("value", Output.Json.String "a.md");
                            ] );
                      ];
                  ] );
            ]))
  in
  match any_one with
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_any [ path ] -> (
          match Filter.view path with
          | V_path _ -> ()
          | _ -> Alcotest.fail "unexpected singleton any child")
      | _ -> Alcotest.fail "unexpected singleton any")
  | Ok _ -> Alcotest.fail "unexpected singleton any"
  | Error e -> Alcotest.fail e

let test_filter_not_and_any () =
  let nested =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "not",
                Output.Json.Object
                  [
                    ( "any",
                      Output.Json.List
                        [
                          Output.Json.Object
                            [ ("tag", Output.Json.String "a") ];
                          Output.Json.Object
                            [ ("tag", Output.Json.String "b") ];
                        ] );
                  ] );
            ]))
  in
  (match nested with
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_not child -> (
          match Filter.view child with
          | V_any [ a; b ]
            when Filter.view a = V_tag "a" && Filter.view b = V_tag "b" ->
              ()
          | _ -> Alcotest.fail "unexpected not child")
      | _ -> Alcotest.fail "unexpected not/any shape")
  | Ok _ -> Alcotest.fail "unexpected not/any shape"
  | Error e -> Alcotest.fail e);
  let empty_any =
    Filter.parse
      (Some (Output.Json.Object [ ("any", Output.Json.List []) ]))
  in
  match empty_any with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected empty any rejected"

let test_service_state_identity_matches () =
  let instance =
    {
      Service_state.id = "abc";
      pid = 99;
      base_url = "http://127.0.0.1:1";
      started_at = 1.;
    }
  in
  Alcotest.(check bool)
    "match" true
    (Service_state.identity_matches instance ~instance_id:"abc" ~pid:99);
  Alcotest.(check bool)
    "id mismatch" true
    (not (Service_state.identity_matches instance ~instance_id:"nope" ~pid:99));
  Alcotest.(check bool)
    "pid mismatch" true
    (not (Service_state.identity_matches instance ~instance_id:"abc" ~pid:1))

let test_health_decodes_instance_status () =
  let health ~pid ~instance_id ~ready =
    Output.Json.Object
      [
        ("pid", Output.Json.Int pid);
        ("instance_id", Output.Json.String instance_id);
        ("ready", Output.Json.Bool ready);
      ]
  in
  (match
     Health.decode_instance_status
       (health ~pid:42 ~instance_id:"svc-1" ~ready:true)
   with
  | Ok (pid, instance_id, ready) ->
      Alcotest.(check int) "pid" 42 pid;
      Alcotest.(check string) "instance id" "svc-1" instance_id;
      Alcotest.(check bool) "ready" true ready
  | Error message -> Alcotest.fail message);
  (match Health.decode_instance_status Output.Json.Null with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "non-object readiness must fail decoding");
  (match
     Health.decode_instance_status
       (Output.Json.Object
          [
            ("pid", Output.Json.Int 42);
            ("instance_id", Output.Json.String "svc-1");
            ("ready", Output.Json.String "true");
          ])
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "malformed readiness must fail decoding")

let valid_service_state = function
  | Ok state -> state
  | Error message -> Alcotest.fail message

let install_active state kind = function
  | None -> state
  | Some job ->
      Service_state.install_active ~kind ~job state |> valid_service_state

let test_service_state_next_job_order () =
  let job kind state id accepted_at =
    let accepted = Service_state.accepted_job ~kind ~id ~accepted_at in
    match state with
    | Service_state.Accepted -> accepted
    | Running -> (
        match Service_state.start_job ~started_at:(accepted_at +. 1.) accepted with
        | Ok job -> job
        | Error message -> Alcotest.fail message)
    | Completed | Failed -> Alcotest.fail "unsupported next-job fixture state"
  in
  let select sync rebuild =
    Service_state.empty
    |> fun state -> install_active state Service_state.Sync sync
    |> fun state -> install_active state Service_state.Rebuild rebuild
    |> Service_state.next_job
  in
  let sync_running = job Service_state.Sync Service_state.Running "sr" 20. in
  let rebuild_accepted =
    job Service_state.Rebuild Service_state.Accepted "ra" 10.
  in
  (match select (Some sync_running) (Some rebuild_accepted) with
  | Some (Service_state.Sync, selected) ->
      Alcotest.(check string) "running wins" "sr" (Service_state.id selected)
  | _ -> Alcotest.fail "expected running Sync");
  let sync_early = job Service_state.Sync Service_state.Accepted "se" 1. in
  let rebuild_late = job Service_state.Rebuild Service_state.Accepted "rl" 2. in
  (match select (Some sync_early) (Some rebuild_late) with
  | Some (Service_state.Sync, selected) ->
      Alcotest.(check string) "earliest accepted wins" "se"
        (Service_state.id selected)
  | _ -> Alcotest.fail "expected earliest Sync");
  let sync_tied = job Service_state.Sync Service_state.Accepted "st" 3. in
  let rebuild_tied = job Service_state.Rebuild Service_state.Accepted "rt" 3. in
  match select (Some sync_tied) (Some rebuild_tied) with
  | Some (Service_state.Rebuild, selected) ->
      Alcotest.(check string) "rebuild wins tie" "rt"
        (Service_state.id selected)
  | _ -> Alcotest.fail "expected tied Rebuild"

let test_service_state_save_load_roundtrip () =
  let state_home = Filename.temp_file "nema-ss-home" "" in
  Sys.remove state_home;
  Unix.mkdir state_home 0o755;
  Unix.putenv "XDG_STATE_HOME" state_home;
  let now = 1_700_000_000. in
  let summary =
    Service_state.Sync_summary
      {
        generation = 3L;
        documents_added = 1;
        documents_updated = 0;
        documents_deleted = 0;
        documents_failed = 0;
        embedded_chunks = 0;
        total_chunks = 1;
      }
  in
  let completed =
    let accepted =
      Service_state.accepted_job ~kind:Service_state.Sync ~id:"s-old"
        ~accepted_at:now
    in
    match
      Result.bind (Service_state.start_job ~started_at:now accepted) (fun running ->
          Service_state.complete_job ~finished_at:(now +. 1.) ~generation:3L
            ~summary running)
    with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  let state =
    Service_state.empty
    |> Service_state.with_instance
         (Some
            {
              id = "inst-1";
              pid = 4242;
              base_url = "http://127.0.0.1:6362";
              started_at = now;
            })
    |> valid_service_state
    |> Service_state.with_history ~kind:Service_state.Sync [ completed ]
    |> valid_service_state
  in
  (match Service_state.save state with
  | Error e -> Alcotest.fail e
  | Ok () -> ());
  let state_path = Paths.service_state_path () in
  Alcotest.(check int)
    "state file mode" 0o600 ((Unix.stat state_path).st_perm land 0o777);
  Alcotest.(check (list string))
    "atomic save leaves no temporary file" []
    (Sys.readdir (Filename.dirname state_path) |> Array.to_list
    |> List.filter (String.starts_with ~prefix:"service-state.json.tmp."));
  match Service_state.load () with
  | Error e -> Alcotest.fail e
  | Ok loaded -> (
      (match loaded.instance with
      | Some inst ->
          Alcotest.(check string) "id" "inst-1" inst.id;
          Alcotest.(check int) "pid" 4242 inst.pid;
          Alcotest.(check string) "url" "http://127.0.0.1:6362" inst.base_url
      | None -> Alcotest.fail "missing instance");
      match loaded.sync.history with
      | [ job ] ->
          Alcotest.(check string) "job id" "s-old" (Service_state.id job);
          Alcotest.(check bool)
            "completed" true
            (match Service_state.state job with
            | Service_state.Completed -> true
            | _ -> false)
      | _ -> Alcotest.fail "history");
  match Service_state.to_json state with
  | Output.Json.Object fields ->
      let names = List.map fst fields |> List.sort String.compare in
      Alcotest.(check (list string))
        "root keys"
        [ "instance"; "rebuild"; "sync" ]
        names
  | _ -> Alcotest.fail "state json"

let expect_service_state_error label = function
  | Error _ -> ()
  | Ok _ -> Alcotest.fail (label ^ ": expected service-state error")

let test_service_state_rejects_invalid_json_shape () =
  let state_home = Filename.temp_file "nema-ss-invalid" "" in
  Sys.remove state_home;
  Unix.mkdir state_home 0o755;
  Unix.putenv "XDG_STATE_HOME" state_home;
  (match Paths.ensure_state_dir () with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  let path = Paths.service_state_path () in
  let reject label json =
    Out_channel.with_open_bin path (fun channel -> output_string channel json);
    expect_service_state_error label (Service_state.load ())
  in
  reject "missing slot history"
    {|{"instance":null,"sync":{"active":null},"rebuild":{"active":null,"history":[]}}|};
  reject "unknown root field"
    {|{"legacy":true,"instance":null,"sync":{"active":null,"history":[]},"rebuild":{"active":null,"history":[]}}|};
  reject "duplicate root field"
    {|{"instance":null,"instance":null,"sync":{"active":null,"history":[]},"rebuild":{"active":null,"history":[]}}|};
  reject "wrong instance type"
    {|{"instance":1,"sync":{"active":null,"history":[]},"rebuild":{"active":null,"history":[]}}|};
  reject "non-loopback service URL"
    {|{"instance":{"id":"evil","pid":1,"base_url":"http://example.com:80","started_at":"2024-01-01T00:00:00Z"},"sync":{"active":null,"history":[]},"rebuild":{"active":null,"history":[]}}|};
  Sys.remove path

let test_service_state_rejects_impossible_jobs () =
  let set_field name value = function
    | Output.Json.Object fields ->
        Output.Json.Object ((name, value) :: List.remove_assoc name fields)
    | _ -> assert false
  in
  let expect_job_error label job =
    expect_service_state_error label (Service_state.job_of_json job)
  in
  let running kind id =
    let accepted = Service_state.accepted_job ~kind ~id ~accepted_at:1. in
    match Service_state.start_job ~started_at:2. accepted with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  let sync = running Service_state.Sync "sync-running" in
  let rebuild = running Service_state.Rebuild "rebuild-running" in
  let malformed_retry =
    Service_state.job_to_json sync
    |> set_field "error"
         (Output.Json.Object
            [
              ("code", Output.Json.String "embedding_provider_unavailable");
              ("message", Output.Json.String "retry later");
              ("details", Output.Json.Object []);
            ])
  in
  expect_job_error "malformed running Sync retry details" malformed_retry;
  let marked_rebuild =
    match Service_state.with_rebuild_mutation_started rebuild with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  (match Service_state.job_of_json (Service_state.job_to_json marked_rebuild) with
  | Ok restored ->
      Alcotest.(check bool)
        "running Rebuild marker roundtrips" true
        (Service_state.rebuild_mutation_started restored)
  | Error message -> Alcotest.fail message);
  let malformed_marker =
    Service_state.job_to_json marked_rebuild
    |> set_field "error"
         (Output.Json.Object
            [
              ("code", Output.Json.String "rebuild_in_progress");
              ("message", Output.Json.String "mutation started");
              ( "details",
                Output.Json.Object [ ("phase", Output.Json.String "planning") ] );
            ])
  in
  expect_job_error "malformed running Rebuild mutation marker" malformed_marker;
  let sync_state =
    Service_state.install_active ~kind:Service_state.Sync ~job:sync
      Service_state.empty
    |> valid_service_state
  in
  expect_service_state_error "two running jobs"
    (Service_state.install_active ~kind:Service_state.Rebuild ~job:rebuild
       sync_state);
  expect_service_state_error "wrong slot kind"
    (Service_state.install_active ~kind:Service_state.Sync ~job:rebuild
       Service_state.empty);
  let incomplete =
    Service_state.job_to_json sync
    |> set_field "state" (Output.Json.String "completed")
    |> set_field "finished_at" (Output.Json.String (Time_util.to_rfc3339 3.))
  in
  expect_job_error "completed job without summary" incomplete;
  let valid_summary =
    Service_state.Sync_summary
      {
        generation = 1L;
        documents_added = 0;
        documents_updated = 0;
        documents_deleted = 0;
        documents_failed = 0;
        embedded_chunks = 0;
        total_chunks = 0;
      }
  in
  let valid_completed =
    match
      Service_state.complete_job ~finished_at:3. ~generation:1L
        ~summary:valid_summary sync
    with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  let negative_summary =
    match Service_state.job_to_json valid_completed with
    | Output.Json.Object fields ->
        let summary =
          match List.assoc "summary" fields with
          | Output.Json.Object summary_fields ->
              Output.Json.Object
                (("documents_added", Output.Json.Int (-1))
                :: List.remove_assoc "documents_added" summary_fields)
          | _ -> assert false
        in
        Output.Json.Object
          (("summary", summary) :: List.remove_assoc "summary" fields)
    | _ -> assert false
  in
  expect_job_error "negative summary count" negative_summary;
  expect_service_state_error "duplicate job id"
    (Service_state.with_history ~kind:Service_state.Sync
       [ valid_completed; valid_completed ] Service_state.empty);
  let mismatched_generation =
    Service_state.job_to_json valid_completed
    |> set_field "generation" (Output.Json.Int 2)
  in
  expect_job_error "mismatched generation" mismatched_generation

let test_service_state_typed_transitions () =
  let accepted =
    Service_state.accepted_job ~kind:Service_state.Sync ~id:"sync-transition"
      ~accepted_at:1.
  in
  (match Service_state.complete_job ~finished_at:2. ~generation:1L
           ~summary:
             (Service_state.Sync_summary
                {
                  generation = 1L;
                  documents_added = 0;
                  documents_updated = 0;
                  documents_deleted = 0;
                  documents_failed = 0;
                  embedded_chunks = 0;
                  total_chunks = 0;
                })
           accepted
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "accepted job completed without starting");
  (match
     Service_state.fail_job ~finished_at:2. ~generation:None ~summary:None
       ~error:{ code = "internal_error"; message = "failed"; details = Output.Json.Null }
       ~operational:None accepted
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "accepted job failed without starting");
  let running =
    match Service_state.start_job ~started_at:2. accepted with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  (match
     Service_state.with_sync_retry accepted
       {
         attempts_in_cycle = 1;
         not_before = 3.;
         retry_after_until = None;
         bypass_quiet = false;
         message = "wait";
       }
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "accepted job acquired running retry state");
  (match Service_state.with_rebuild_mutation_started running with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "Sync acquired Rebuild mutation state");
  let summary =
    Service_state.Sync_summary
      {
        generation = 3L;
        documents_added = 1;
        documents_updated = 0;
        documents_deleted = 0;
        documents_failed = 0;
        embedded_chunks = 2;
        total_chunks = 2;
      }
  in
  let checkpointed =
    match Service_state.checkpoint_job ~generation:3L ~summary running with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  (match Service_state.checkpoint_job ~generation:4L ~summary running with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "generation-summary disagreement was accepted");
  let completed =
    match
      Service_state.complete_job ~finished_at:4. ~generation:3L ~summary
        checkpointed
    with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  Alcotest.(check bool) "completed" true
    (Service_state.state completed = Service_state.Completed);
  match Service_state.start_job ~started_at:5. completed with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "completed job restarted"

let test_job_store_transaction_validation () =
  let state_home = Filename.temp_file "nema-job-store" "" in
  Sys.remove state_home;
  Unix.mkdir state_home 0o755;
  Unix.putenv "XDG_STATE_HOME" state_home;
  (match Paths.ensure_state_dir () with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  (match Service_state.save Service_state.empty with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  let store = Nema__Job_store.create () in
  let accept_effect =
    Nema__Job_store.accept store ~kind:Service_state.Sync
      ~id:"transactional-sync" ~accepted_at:1.
  in
  (match Service_state.load () with
  | Error message -> Alcotest.fail message
  | Ok state ->
      Alcotest.(check bool)
        "effect assembly does not persist acceptance" true
        (Service_state.active_job state ~kind:Service_state.Sync = None));
  (match
     run_eta_effect accept_effect
   with
  | Ok (_, true) -> ()
  | Ok (_, false) -> Alcotest.fail "new job was not accepted"
  | Error error -> Alcotest.fail error.Error.message);
  let summary =
    Service_state.Sync_summary
      {
        generation = 1L;
        documents_added = 0;
        documents_updated = 0;
        documents_deleted = 0;
        documents_failed = 0;
        embedded_chunks = 0;
        total_chunks = 0;
      }
  in
  (match
     run_eta_effect
       (Nema__Job_store.complete store ~kind:Service_state.Sync
          ~id:"transactional-sync" ~finished_at:2. ~generation:1L
          ~summary:(fun _ -> summary))
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "accepted job completed without starting");
  match
    run_eta_effect
      (Nema__Job_store.find_job store ~kind:Service_state.Sync
         ~id:"transactional-sync")
  with
  | Error error -> Alcotest.fail error.Error.message
  | Ok (Some job) ->
      Alcotest.(check bool) "last valid state remains" true
        (Service_state.state job = Service_state.Accepted);
      (match
         run_eta_effect
           (Nema__Job_store.start store ~kind:Service_state.Sync
              ~id:"transactional-sync" ~started_at:3.)
       with
      | Ok _ -> ()
      | Error error -> Alcotest.fail error.Error.message);
      (match
         run_eta_effect
           (Nema__Job_store.complete store ~kind:Service_state.Sync
              ~id:"transactional-sync" ~finished_at:4. ~generation:1L
              ~summary:(fun _ -> summary))
       with
      | Ok completed ->
          Alcotest.(check bool) "typed transaction completes" true
            (Service_state.state completed = Service_state.Completed)
      | Error error -> Alcotest.fail error.Error.message)
  | Ok None -> Alcotest.fail "accepted job disappeared"

let test_job_store_publishes_durable_snapshot () =
  let state_home = Filename.temp_file "nema-job-snapshot" "" in
  Sys.remove state_home;
  Unix.mkdir state_home 0o755;
  Unix.putenv "XDG_STATE_HOME" state_home;
  (match Paths.ensure_state_dir () with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  (match Service_state.save Service_state.empty with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  let store = Nema__Job_store.create () in
  (match
     run_eta_effect
       (Nema__Job_store.accept store ~kind:Service_state.Sync ~id:"snapshot-sync"
          ~accepted_at:1.)
   with
  | Ok (_, true) -> ()
  | Ok (_, false) -> Alcotest.fail "new snapshot job was not accepted"
  | Error error -> Alcotest.fail error.Error.message);
  let path = Paths.service_state_path () in
  let moved = path ^ ".moved" in
  Unix.rename path moved;
  Fun.protect
    ~finally:(fun () -> Unix.rename moved path)
    (fun () ->
      match
        run_eta_effect
          (Nema__Job_store.find_job store ~kind:Service_state.Sync
             ~id:"snapshot-sync")
      with
      | Ok (Some job) ->
          Alcotest.(check bool)
            "published snapshot remains readable" true
            (Service_state.state job = Service_state.Accepted)
      | Ok None -> Alcotest.fail "snapshot job disappeared"
      | Error error -> Alcotest.fail error.Error.message)

let test_lifecycle_owns_lazy_registration_and_inspection () =
  let state_home = Filename.temp_file "nema-startup-state" "" in
  Sys.remove state_home;
  Unix.mkdir state_home 0o755;
  Unix.putenv "XDG_STATE_HOME" state_home;
  (match Paths.ensure_state_dir () with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  Out_channel.with_open_bin (Paths.service_state_path ()) (fun channel ->
      output_string channel "{not-json");
  let register =
    Lifecycle.register_current_instance ~instance_id:"public-instance"
      ~base_url:"http://127.0.0.1:6362"
  in
  (match Service_state.save Service_state.empty with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  (match run_eta_effect register with
  | Ok (_, false) -> ()
  | Ok (_, true) -> Alcotest.fail "empty state unexpectedly resumes Rebuild"
  | Error message -> Alcotest.fail ("registration loaded state eagerly: " ^ message));
  let requested = ref false in
  let get_health ~base_url ~max_time:_ =
    requested := true;
    Alcotest.(check string)
      "registered URL" "http://127.0.0.1:6362" base_url;
    Ok
      ( 200,
        Printf.sprintf
          {|{"pid":%d,"instance_id":"public-instance","ready":true,"corpus":{"status":"healthy","generation":0,"current_documents":0,"stale_documents":0,"unindexed_documents":0},"watcher":{"status":"healthy"},"embedding":{"status":"ready","covered_chunks":0,"total_chunks":0,"queue_size":0,"worker_state":"idle"},"checks":[]}|}
          (Unix.getpid ()) )
  in
  let inspection = Lifecycle.inspect_registered ~get_health in
  Alcotest.(check bool) "inspection is lazy" false !requested;
  (match run_eta_effect inspection with
  | Error error ->
      Alcotest.fail (Lifecycle.readiness_error_message error)
  | Ok inspection ->
      Alcotest.(check bool) "health requested" true !requested;
      Alcotest.(check bool) "process alive" true inspection.process_alive;
      Alcotest.(check bool) "HTTP healthy" true inspection.http_healthy;
      Alcotest.(check bool) "identity matches" true inspection.identity_matches;
      Alcotest.(check bool) "no status problem" true
        (inspection.problem = None));
  let job =
    Service_state.accepted_job ~kind:Service_state.Sync ~id:"public-job"
      ~accepted_at:1.
  in
  Alcotest.(check string) "public job id" "public-job" (Service.Job.id job);
  Alcotest.(check bool)
    "public job state" true
    (Service.Job.state job = Service.Job.Accepted);
  match Service.Job.to_json job with
  | Output.Json.Object _ -> ()
  | _ -> Alcotest.fail "public job JSON must be an object"

let test_lifecycle_refuses_identity_mismatched_stop () =
  let state_home = Filename.temp_file "nema-lifecycle-stop" "" in
  Sys.remove state_home;
  Unix.mkdir state_home 0o755;
  Unix.putenv "XDG_STATE_HOME" state_home;
  (match Paths.ensure_state_dir () with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  (match Service_state.save Service_state.empty with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  (match
     run_eta_effect
       (Lifecycle.register_current_instance ~instance_id:"expected-instance"
          ~base_url:"http://127.0.0.1:6362")
   with
  | Ok _ -> ()
  | Error message -> Alcotest.fail message);
  let requested = ref false in
  let get_health ~base_url:_ ~max_time:_ =
    requested := true;
    Ok
      ( 200,
        Printf.sprintf
          {|{"pid":%d,"instance_id":"different-instance","ready":true,"corpus":{"status":"healthy","generation":0,"current_documents":0,"stale_documents":0,"unindexed_documents":0},"watcher":{"status":"healthy"},"embedding":{"status":"ready","covered_chunks":0,"total_chunks":0,"queue_size":0,"worker_state":"idle"},"checks":[]}|}
          (Unix.getpid ()) )
  in
  let stop =
    Lifecycle.stop_registered ~get_health ~wait_for_exit:false
  in
  Alcotest.(check bool) "stop is lazy" false !requested;
  match run_eta_effect stop with
  | Error (Lifecycle.Identity_verification_failed _) ->
      Alcotest.(check bool) "health requested" true !requested
  | Error error ->
      Alcotest.fail (Lifecycle.readiness_error_message error)
  | Ok () -> Alcotest.fail "identity-mismatched process was accepted for stop"

let test_lifecycle_spawn_is_lazy_and_exec_failure_exits_child () =
  let log_path = Filename.temp_file "nema-lifecycle-spawn" ".log" in
  Sys.remove log_path;
  let spawn =
    Lifecycle.spawn_daemon ~executable:"/nema/does/not/exist" ~log_path
  in
  Alcotest.(check bool) "log absent before interpretation" false
    (Sys.file_exists log_path);
  match run_eta_effect spawn with
  | Error message -> Alcotest.fail message
  | Ok pid ->
      let waited, status = Unix.waitpid [] pid in
      Alcotest.(check int) "direct child" pid waited;
      (match status with
      | Unix.WEXITED 127 -> ()
      | Unix.WEXITED code ->
          Alcotest.failf "failed exec child exited with status %d" code
      | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
          Alcotest.failf "failed exec child ended with signal %d" signal);
      Alcotest.(check bool) "log created during interpretation" true
        (Sys.file_exists log_path)

let test_maintenance_owns_jobs_and_wake_generation () =
  (match Service_state.save Service_state.empty with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  let maintenance =
    Nema__Maintenance.create
      ~runner:{ Nema__Maintenance.run = (fun effect -> run_eta_effect effect) }
  in
  let observed = Nema__Maintenance.observed_generation maintenance in
  Nema__Maintenance.signal maintenance;
  Nema__Maintenance.wait_for_signal maintenance ~observed_generation:observed;
  Alcotest.(check int)
    "wake generation" (observed + 1)
    (Nema__Maintenance.observed_generation maintenance);
  match
    Nema__Maintenance.accept maintenance ~kind:Service_state.Sync
      ~id:"maintenance-owned" ~accepted_at:1.
  with
  | Error error -> Alcotest.fail error.Error.message
  | Ok (job, accepted) ->
      Alcotest.(check bool) "accepted" true accepted;
      Alcotest.(check string)
        "owned job" "maintenance-owned" (Service_state.id job)

let test_corpus_state_owns_availability_and_diagnostics () =
  let state =
    Nema__Corpus_state.create ~rebuild_required:"schema mismatch"
      ~resolve_index:(Error "not loaded") ()
  in
  Alcotest.(check (option string))
    "rebuild reason" (Some "schema mismatch")
    (Nema__Corpus_state.rebuild_required_reason state);
  Nema__Corpus_state.mark_corpus_unavailable state "db unavailable";
  Alcotest.(check (option string))
    "rebuild remains authoritative" (Some "schema mismatch")
    (Nema__Corpus_state.rebuild_required_reason state);
  Nema__Corpus_state.set_availability state Nema__Corpus_state.Serving;
  Nema__Corpus_state.mark_vault_unavailable state "vault missing";
  Nema__Corpus_state.clear_vault_unavailable state;
  Alcotest.(check bool) "restores serving" true (Nema__Corpus_state.ready state);
  Nema__Corpus_state.record_unindexed state ~path:"b.md" ~message:"bad b";
  Nema__Corpus_state.record_stale state ~path:"a.md" ~message:"bad a";
  Alcotest.(check int) "one unindexed" 1 (Nema__Corpus_state.unindexed_count state);
  Alcotest.(check (option string))
    "first diagnostic is deterministic" (Some "a.md: bad a")
    (Nema__Corpus_state.last_error state);
  Nema__Corpus_state.clear_path state "a.md";
  Alcotest.(check (option string))
    "clearing path refreshes diagnostic" (Some "b.md: bad b")
    (Nema__Corpus_state.last_error state);
  Nema__Corpus_state.clear_errors state;
  Alcotest.(check (option string))
    "clearing diagnostics clears snapshot" None
    (Nema__Corpus_state.last_error state)

let test_time_util_strict_rfc3339 () =
  let parse text =
    match Time_util.of_rfc3339 text with
    | Ok value -> value
    | Error message -> Alcotest.fail message
  in
  Alcotest.(check (float 0.000_001))
    "epoch" 0. (parse "1970-01-01T00:00:00Z");
  Alcotest.(check (float 0.000_001))
    "milliseconds" 0.123 (parse "1970-01-01T00:00:00.123Z");
  Alcotest.(check (float 0.000_001))
    "before epoch" (-1.) (parse "1969-12-31T23:59:59.000Z");
  Alcotest.(check (float 0.000_001))
    "arbitrary fraction" 0.12 (parse "1970-01-01T00:00:00.12Z");
  Alcotest.(check (float 0.000_001))
    "zero offset" 0. (parse "1970-01-01T00:00:00+00:00");
  Alcotest.(check (float 0.000_001))
    "lowercase UTC" 0. (parse "1970-01-01t00:00:00z");
  Alcotest.(check (float 0.000_001))
    "leap second" 1_483_228_800.
    (parse "2016-12-31T23:59:60Z");
  Alcotest.(check string)
    "microsecond format" "1970-01-01T00:00:00.123456Z"
    (Time_util.to_rfc3339_micros 123_456L);
  Alcotest.(check string)
    "negative microsecond format" "1969-12-31T23:59:59.999999Z"
    (Time_util.to_rfc3339_micros (-1L));
  let modern = "2026-07-23T14:50:51.646Z" in
  Alcotest.(check string)
    "millisecond parse-format is idempotent" modern
    (Time_util.to_rfc3339 (parse modern));
  List.iter
    (fun text ->
      match Time_util.of_rfc3339 text with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail ("accepted invalid timestamp: " ^ text))
    [
      "2025-01-01T00:00:00.000Ztrailing";
      "2025-01-01T00:00:00-00:00";
      "2025-01-01T00:00:00+01:00";
      "2025-01-01T24:00:00.000Z";
      "2025-01-01T00:60:00.000Z";
      "2025-01-01T00:00:60.000Z";
      "2025-01-01T23:59:60.000Z";
      "2025-02-29T00:00:00.000Z";
      "2024-02-29T00:00:00.Z";
    ]

let test_service_state_history_trim () =
  Alcotest.(check int) "history limit" 100 Service_state.history_limit;
  let make i =
    Service_state.accepted_job ~kind:Service_state.Sync ~id:(string_of_int i)
      ~accepted_at:(float_of_int i)
  in
  let jobs = List.init 150 make in
  let trimmed = Service_state.trim_history jobs in
  Alcotest.(check int) "trimmed length" 100 (List.length trimmed);
  Alcotest.(check string) "keeps newest first" "0"
    (Service_state.id (List.hd trimmed))

let test_search_payload_version_constant () =
  Alcotest.(check string)
    "payload version" "search-payload-v1" Nema__Schema.search_payload_version;
  let cfg = Embedding_config.openrouter ~model:"m" ~dimensions:8 in
  Alcotest.(check string)
    "config payload version" Nema__Schema.search_payload_version cfg.payload_version;
  let key =
    Nema__Ids.embedding_key ~embedding_config_hash:cfg.hash
      ~payload_version:cfg.payload_version ~search_text:"hello"
  in
  (* Version is hashed into the key, so changing it must change the key. *)
  let key2 =
    Nema__Ids.embedding_key ~embedding_config_hash:cfg.hash ~payload_version:"other"
      ~search_text:"hello"
  in
  Alcotest.(check bool) "version changes key" true (not (String.equal key key2))

let test_embedding_key_includes_payload_version () =
  let key1 =
    Nema__Ids.embedding_key ~embedding_config_hash:"cfg" ~payload_version:"v1"
      ~search_text:"hello"
  in
  let key2 =
    Nema__Ids.embedding_key ~embedding_config_hash:"cfg" ~payload_version:"v2"
      ~search_text:"hello"
  in
  let key3 =
    Nema__Ids.embedding_key ~embedding_config_hash:"cfg" ~payload_version:"v1"
      ~search_text:"hello"
  in
  Alcotest.(check bool) "stable" true (String.equal key1 key3);
  Alcotest.(check bool) "version changes key" true (not (String.equal key1 key2))

let test_ids_length_prefix_external_parts () =
  let separator = "\x1f" in
  let left =
    Nema__Ids.block ~document_path:("a" ^ separator ^ "b") ~block_id:"c"
  in
  let right =
    Nema__Ids.block ~document_path:"a" ~block_id:("b" ^ separator ^ "c")
  in
  Alcotest.(check bool)
    "separator placement cannot collide" true (not (String.equal left right))

let test_operational_ids_use_eta_entropy () =
  let generate effect =
    match run_eta_effect effect with
    | Ok id -> id
    | Error message -> Alcotest.fail message
  in
  let first = generate (Nema__Ids.job ~kind:Nema__Ids.Sync) in
  let second = generate (Nema__Ids.job ~kind:Nema__Ids.Sync) in
  let rebuild = generate (Nema__Ids.job ~kind:Nema__Ids.Rebuild) in
  let instance = generate (Nema__Ids.instance ()) in
  Alcotest.(check bool) "Sync prefix" true
    (String.starts_with ~prefix:"sync-" first);
  Alcotest.(check bool) "Rebuild prefix" true
    (String.starts_with ~prefix:"rebuild-" rebuild);
  Alcotest.(check bool) "instance prefix" true
    (String.starts_with ~prefix:"nema-" instance);
  Alcotest.(check int) "128-bit Sync nonce" 37 (String.length first);
  Alcotest.(check int) "128-bit instance nonce" 37 (String.length instance);
  Alcotest.(check bool) "fresh entropy" true (not (String.equal first second))

let test_filter_path_under () =
  let filter =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "path",
                Output.Json.Object
                  [
                    ("op", Output.Json.String "under");
                    ("value", Output.Json.String "notes");
                  ] );
            ]))
  in
  match filter with
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_path { op = Path_under; value = "notes" } -> ()
      | _ -> Alcotest.fail "unexpected path under filter")
  | Ok _ -> Alcotest.fail "unexpected path under filter"
  | Error e -> Alcotest.fail e

let test_filter_property_and_reference () =
  let property =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "property",
                Output.Json.Object
                  [
                    ("origin", Output.Json.String "frontmatter");
                    ("path", Output.Json.String "/status");
                    ("op", Output.Json.String "eq");
                    ("value_type", Output.Json.String "string");
                    ("value", Output.Json.String "open");
                  ] );
            ]))
  in
  (match property with
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_property
          {
            origin = Frontmatter;
            path = "/status";
            op = Eq (String, Output.Json.String "open");
          } ->
          ()
      | _ -> Alcotest.fail "unexpected property filter")
  | Ok _ -> Alcotest.fail "unexpected property filter"
  | Error e -> Alcotest.fail e);
  let bad_date =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "property",
                Output.Json.Object
                  [
                    ("origin", Output.Json.String "any");
                    ("path", Output.Json.String "/due");
                    ("op", Output.Json.String "eq");
                    ("value_type", Output.Json.String "date");
                    ("value", Output.Json.String "2024-13-40");
                  ] );
            ]))
  in
  (match bad_date with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected invalid date rejected");
  let reference =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "reference",
                Output.Json.Object
                  [
                    ("direction", Output.Json.String "outgoing");
                    ("document_path", Output.Json.String "spoke.md");
                  ] );
            ]))
  in
  match reference with
  | Ok (Some filter) -> (
      match Filter.view filter with
      | V_reference { direction = Outgoing; document_path = "spoke.md" } -> ()
      | _ -> Alcotest.fail "unexpected reference filter")
  | Ok _ -> Alcotest.fail "unexpected reference filter"
  | Error e -> Alcotest.fail e

let test_filter_dates_use_gregorian_validation () =
  let parse value =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "property",
                Output.Json.Object
                  [
                    ("origin", Output.Json.String "frontmatter");
                    ("path", Output.Json.String "/due");
                    ("op", Output.Json.String "eq");
                    ("value_type", Output.Json.String "date");
                    ("value", Output.Json.String value);
                  ] );
            ]))
  in
  List.iter
    (fun value ->
      match parse value with
      | Ok (Some _) -> ()
      | Ok None -> Alcotest.fail (value ^ " produced no filter")
      | Error message -> Alcotest.fail (value ^ " rejected: " ^ message))
    [ "2024-02-29"; "9999-12-31" ];
  List.iter
    (fun value ->
      match parse value with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail (value ^ " is not a valid Gregorian date"))
    [ "0000-01-01"; "2023-02-29"; "2024-04-31" ]

let test_filter_property_json_pointer_validation () =
  let property pointer =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "property",
                Output.Json.Object
                  [
                    ("origin", Output.Json.String "any");
                    ("path", Output.Json.String pointer);
                    ("op", Output.Json.String "exists");
                  ] );
            ]))
  in
  List.iter
    (fun pointer ->
      match property pointer with
      | Ok (Some filter) -> (
          match Filter.view filter with
          | V_property { path; _ } ->
              Alcotest.(check string) "accepted pointer" pointer path
          | _ -> Alcotest.fail (pointer ^ " produced unexpected filter"))
      | Ok _ -> Alcotest.fail (pointer ^ " produced unexpected filter")
      | Error error -> Alcotest.fail (pointer ^ ": " ^ error))
    [ ""; "/status"; "/a~0b~1c"; "/" ];
  List.iter
    (fun pointer ->
      match property pointer with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail (pointer ^ " should be rejected"))
    [ "status"; "~0"; "/bad~"; "/bad~2"; "/bad~~0" ]

let test_filter_rejects_empty_all () =
  let json = Output.Json.Object [ ("all", Output.Json.List []) ] in
  match Filter.parse (Some json) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected invalid empty all"

let test_search_payload_clip_and_chunk () =
  let title = String.make 2000 'a' in
  let text = String.make 40_000 'b' in
  let chunks =
    Search_payload.chunk_section ~section_id:"s1" ~title ~breadcrumb:"" ~text
      ~byte_start:0 ()
  in
  Alcotest.(check bool) "multiple chunks" true (List.length chunks > 1);
  List.iter
    (fun (_id, _s, _e, _text, search_text) ->
      Alcotest.(check bool)
        "payload bound"
        true
        (String.length search_text <= Search_payload.max_payload_bytes))
    chunks

let test_search_payload_never_truncates_boundary_bytes () =
  let budget = Search_payload.max_payload_bytes - 2 in
  let text = String.make (budget - 1) 'x' ^ "\n\nrest" in
  let chunks =
    Search_payload.chunk_section ~section_id:"boundary" ~title:""
      ~breadcrumb:"" ~text ~byte_start:0 ()
  in
  let reconstructed =
    chunks
    |> List.map (fun (_id, _start, _end, chunk, _search_text) -> chunk)
    |> String.concat ""
  in
  Alcotest.(check string) "complete source coverage" text reconstructed;
  List.iter
    (fun (_id, _start, _end, chunk, search_text) ->
      Alcotest.(check string) "exact payload" ("\n\n" ^ chunk) search_text;
      Alcotest.(check bool)
        "payload bound" true
        (String.length search_text <= Search_payload.max_payload_bytes))
    chunks

let test_search_payload_prefers_markdown_block_boundary () =
  let text = String.make 40_000 'x' in
  let chunks =
    Search_payload.chunk_section ~block_boundaries:[ 20_000 ]
      ~section_id:"blocks" ~title:"" ~breadcrumb:"" ~text ~byte_start:0 ()
  in
  match chunks with
  | (_id, _start, byte_end, _text, _search_text) :: _ ->
      Alcotest.(check int) "first block boundary" 20_000 byte_end
  | [] -> Alcotest.fail "expected chunks"

let test_search_payload_prefers_latest_blank_boundary () =
  let text = Bytes.make 40_000 'x' in
  Bytes.set text 10_000 '\n';
  Bytes.set text 10_001 '\n';
  Bytes.set text 30_000 '\n';
  Bytes.set text 30_001 '\n';
  match
    Search_payload.chunk_section ~section_id:"blank-boundary" ~title:""
      ~breadcrumb:"" ~text:(Bytes.unsafe_to_string text) ~byte_start:0 ()
  with
  | _ :: (_, byte_start, _, _, _) :: _ ->
      Alcotest.(check int) "latest blank line" 30_002 byte_start
  | _ -> Alcotest.fail "expected multiple chunks"

let test_resolve_does_not_invent_timestamp_alias () =
  let path = "202606191451-nbis.md" in
  let index =
    Nema__Resolve.build
      [ { Nema__Resolve.path; title = "Timestamp"; aliases = [] } ]
  in
  (match Nema__Resolve.resolve_ref index "nbis" with
  | Error `Not_found -> ()
  | Error `Ambiguous -> Alcotest.fail "unexpected ambiguous timestamp alias"
  | Ok resolved -> Alcotest.fail ("invented timestamp alias: " ^ resolved));
  match Nema__Resolve.resolve_ref index "202606191451-nbis" with
  | Ok resolved -> Alcotest.(check string) "actual stem" path resolved
  | Error _ -> Alcotest.fail "actual filename stem did not resolve"

let test_resolve_prefers_source_directory () =
  let document path =
    ({ Nema__Resolve.path; title = path; aliases = [] }
      : Nema__Resolve.document)
  in
  let index =
    Nema__Resolve.build [ document "target.md"; document "dir/target.md" ]
  in
  match
    Nema__Resolve.resolve_document index ~source_path:"dir/source.md" "target"
  with
  | Some path -> Alcotest.(check string) "same directory" "dir/target.md" path
  | None -> Alcotest.fail "source-relative basename did not resolve"

let test_json_number_canonical_equality () =
  let canonical value =
    match Output.Json.Number.canonical value with
    | Ok value -> value
    | Error message -> Alcotest.fail message
  in
  Alcotest.(check string) "integer float" "1" (canonical "1.0");
  Alcotest.(check string) "exponent" "1" (canonical "10e-1");
  Alcotest.(check string) "trailing zeroes" "1e2" (canonical "100");
  Alcotest.(check string) "fraction" "1e-2" (canonical "0.0100");
  Alcotest.(check string)
    "large exponent" "1e100000000000000000001"
    (canonical "10e100000000000000000000")

let test_json_rejects_invalid_numbers () =
  List.iter
    (fun text ->
      match Output.Json.parse text with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail ("accepted invalid JSON number: " ^ text))
    [ "NaN"; "Infinity"; "-Infinity"; "+1"; ".5"; "01" ]

let test_config_load_file_defers_io_until_run () =
  let dir = Filename.temp_file "nema-cfg-effect" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let path = Filename.concat dir "config.toml" in
  let effect = Config.load_file path in
  Alcotest.(check bool) "config absent after effect assembly" false
    (Sys.file_exists path);
  Out_channel.with_open_bin path (fun oc ->
      output_string oc (Printf.sprintf "vault = %S\n" vault));
  match run_eta_effect effect with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check string) "late config vault" vault config.vault

let test_config_rejects_non_loopback_bind () =
  let dir = Filename.temp_file "nema-cfgb" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let path = Filename.concat dir "config.toml" in
  Out_channel.with_open_bin path (fun oc ->
      output_string oc
        (Printf.sprintf
           "vault = %S\nbind = \"0.0.0.0:6362\"\n" vault));
  match config_load_file path with
  | Error (Config.Invalid_value { key = "bind"; _ }) -> ()
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "expected non-loopback bind rejected"

let test_config_rejects_malformed_loopback_bind () =
  let dir = Filename.temp_file "nema-cfg-malformed-bind" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let path = Filename.concat dir "config.toml" in
  let check bind =
    Out_channel.with_open_bin path (fun oc ->
        output_string oc
          (Printf.sprintf "vault = %S\nbind = %S\n" vault bind));
    match config_load_file path with
    | Error (Config.Invalid_value { key = "bind"; _ }) -> ()
    | Error e -> Alcotest.fail (Config.show_error e)
    | Ok _ -> Alcotest.fail ("expected malformed bind rejected: " ^ bind)
  in
  check "127.invalid:6362";
  check "127.0.0.1:+6362";
  check "127.0.0.1:0x18da";
  check "127.0.0.1:6_362"

let test_config_accepts_loopback_bind_addresses () =
  let dir = Filename.temp_file "nema-cfg-loopback" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let path = Filename.concat dir "config.toml" in
  let check bind expected_host expected_url =
    Out_channel.with_open_bin path (fun oc ->
        output_string oc
          (Printf.sprintf "vault = %S\nbind = %S\n" vault bind));
    match config_load_file path with
    | Error e -> Alcotest.fail (Config.show_error e)
    | Ok config ->
        Alcotest.(check string) "host" expected_host config.bind.host;
        Alcotest.(check string) "base URL" expected_url (Config.base_url config)
  in
  check "127.0.0.2:6362" "127.0.0.2" "http://127.0.0.2:6362";
  check "[::1]:6362" "::1" "http://[::1]:6362"

let test_config_rejects_unknown_key () =
  let dir = Filename.temp_file "nema-cfg" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let path = Filename.concat dir "config.toml" in
  Out_channel.with_open_bin path (fun oc ->
      output_string oc
        (Printf.sprintf "vault = %S\nunknown_root = true\n" vault));
  match config_load_file path with
  | Error (Config.Unknown_key key) ->
      Alcotest.(check string) "key" "unknown_root" key
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "expected unknown key rejected"

let test_config_rejects_duplicate_definitions () =
  let dir = Filename.temp_file "nema-cfg-duplicate" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let path = Filename.concat dir "config.toml" in
  let check body expected_key =
    Out_channel.with_open_bin path (fun oc ->
        output_string oc (Printf.sprintf body vault));
    match config_load_file path with
    | Error error ->
        let message = Config.show_error error in
        Alcotest.(check bool) "names duplicate" true
          (String.starts_with ~prefix:("config key " ^ expected_key ^ ":")
             message);
        Alcotest.(check bool) "actionable" true
          (String.ends_with
             ~suffix:"expected one key assignment or table header, not both"
             message)
    | Ok _ -> Alcotest.fail ("duplicate accepted: " ^ expected_key)
  in
  check "vault = %S\nvault = \"duplicate\"\n" "vault";
  check "vault = %S\n[embedding]\nmodel = \"a\"\n[embedding]\n" "embedding";
  check
    "vault = %S\n[embedding]\nmodel = \"a\"\n[\"embedding\"]\n"
    "embedding";
  check
    "vault = %S\n[embedding]\ndimensions = 8\ndimensions = 16\n"
    "embedding.dimensions";
  Out_channel.with_open_bin path (fun oc ->
      output_string oc
        (Printf.sprintf
           "vault = %S\n[embedding]\nmodel = \"\"\"\ndimensions = 1\n\"\"\"\ndimensions = 8\n"
           vault));
  match config_load_file path with
  | Ok config ->
      Alcotest.(check int)
        "assignment-looking multiline content is not a definition" 8
        config.embedding.dimensions
  | Error error -> Alcotest.fail (Config.show_error error)

let json text =
  match Output.Json.parse text with
  | Ok value -> value
  | Error message -> Alcotest.fail message

let test_cli_response_contracts () =
  let valid path status body =
    match Response_contract.validate ~path ~status (json body) with
    | Ok () -> ()
    | Error message -> Alcotest.fail (path ^ ": " ^ message)
  in
  let invalid path status body =
    match Response_contract.validate ~path ~status (json body) with
    | Error _ -> ()
    | Ok () -> Alcotest.fail (path ^ " accepted malformed response")
  in
  let hit rank =
    Printf.sprintf
      {|[{"search_chunk_id":"c","section_id":"s","document_path":"a.md","document_title":"A","stale":false,"heading":"A","heading_breadcrumb":"A","byte_start":0,"byte_end":1,"text":"x","backlinks":[{"document_path":"b.md","document_title":"B"}],%s:1.0}]|}
      rank
  in
  valid "/search" 200 (hit "score");
  invalid "/search" 201 (hit "score");
  valid "/vsearch" 200 (hit "distance");
  valid "/query" 200 (hit "score");
  invalid "/search" 200 {|{"arbitrary":true}|};
  invalid "/search" 200 (hit "distance");
  valid "/cypher" 200 {|[{"anything":null}]|};
  invalid "/cypher" 200 {|[1]|};
  valid "/graph/orphans" 200 {|[{"document_path":"a.md"}]|};
  invalid "/graph/orphans" 200 {|[{"document_path":1}]|};
  valid "/graph/links" 200
    {|[{"reference_id":"r","kind":"link","raw_target":"A","resolved":true,"target":{"document_path":"a.md","section_id":"s"}}]|};
  valid "/graph/backlinks" 200
    {|[{"reference_id":"r","kind":"link","source_document_path":"a.md"}]|};
  valid "/graph/tagged" 200 {|[{"document_path":"a.md","tag":"x"}]|};
  valid "/graph/neighborhood" 200
    {|[{"document_path":"a.md","distance":0}]|};
  valid "/note/show" 200
    {|{"path":"a.md","frontmatter":null,"body":"# A"}|};
  invalid "/note/show" 200 {|{"path":"a.md","body":"# A"}|};
  valid "/sync" 202 {|{"kind":"sync","id":"s1","state":"accepted"}|};
  invalid "/sync" 202 {|{"kind":"rebuild","id":"s1","state":"accepted"}|};
  valid "/rebuild" 202
    {|{"kind":"rebuild","id":"r1","state":"running"}|};
  valid "/sync/s1" 200
    {|{"kind":"sync","id":"s1","state":"accepted","accepted_at":"2025-01-01T00:00:00Z"}|};
  invalid "/sync/s1" 200
    {|{"kind":"sync","id":"s1","state":"unknown","accepted_at":"2025-01-01T00:00:00Z"}|};
  valid "/rebuild/r1" 200
    {|{"kind":"rebuild","id":"r1","state":"accepted","accepted_at":"2025-01-01T00:00:00Z"}|};
  let health =
    {|{"pid":1,"instance_id":"i","ready":true,"corpus":{"status":"healthy","generation":1,"current_documents":1,"stale_documents":0,"unindexed_documents":0},"watcher":{"status":"healthy"},"embedding":{"status":"ready","covered_chunks":1,"total_chunks":1,"queue_size":0,"worker_state":"idle"},"checks":[{"id":"db","status":"healthy","severity":"error","message":"ok","remediation":"none"}]}|}
  in
  valid "/health" 200 health;
  invalid "/health" 200 {|{"pid":1,"instance_id":"i","ready":true}|};
  invalid "/unknown" 200 {|{}|}

let test_lifecycle_health_response_contract () =
  let malformed_identity =
    json {|{"pid":42,"instance_id":"service-1","ready":true}|}
  in
  (match
     Response_contract.decode_health_response ~status:200 malformed_identity
   with
  | Error (Response_contract.Invalid_response _) -> ()
  | Error (Response_contract.Http_error _) ->
      Alcotest.fail "malformed HTTP 200 decoded as a service error"
  | Ok _ ->
      Alcotest.fail
        "malformed three-field health response exposed lifecycle identity");
  let check_http_error ~status ~code ~exit =
    let body =
      json
        (Printf.sprintf
           {|{"error":{"code":%S,"message":"health failed","details":null}}|}
           code)
    in
    match Response_contract.decode_health_response ~status body with
    | Error (Response_contract.Http_error error) ->
        Alcotest.(check int) (code ^ " exit") exit (Error.cli_exit error.code)
    | Error (Response_contract.Invalid_response message) -> Alcotest.fail message
    | Ok _ -> Alcotest.fail (Printf.sprintf "HTTP %d decoded as successful health" status)
  in
  check_http_error ~status:500 ~code:"internal_error" ~exit:70;
  check_http_error ~status:503 ~code:"service_unavailable" ~exit:69;
  (match
    Response_contract.decode_health_response ~status:503
      (json {|{"message":"not an error envelope"}|})
  with
  | Error (Response_contract.Invalid_response _) -> ()
  | Error (Response_contract.Http_error _) ->
      Alcotest.fail "malformed HTTP 503 decoded as a service error"
  | Ok _ -> Alcotest.fail "malformed HTTP 503 decoded as successful health");
  match Response_contract.decode_health_response_body ~status:503 "not-json" with
  | Error (Response_contract.Invalid_response _) -> ()
  | Error (Response_contract.Http_error _) ->
      Alcotest.fail "invalid JSON decoded as a service error"
  | Ok _ -> Alcotest.fail "invalid JSON decoded as successful health"

let test_config_rejects_invalid_embedding () =
  let dir = Filename.temp_file "nema-cfgemb" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let vault = Filename.concat dir "vault" in
  Unix.mkdir vault 0o755;
  let write body =
    let path = Filename.concat dir "config.toml" in
    Out_channel.with_open_bin path (fun oc -> output_string oc body);
    path
  in
  let path =
    write
      (Printf.sprintf
         "vault = %S\n[embedding]\nmodel = \"\"\ndimensions = 8\n" vault)
  in
  (match config_load_file path with
  | Error (Config.Invalid_value { key = "embedding.model"; _ }) -> ()
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "empty model should fail");
  let path =
    write
      (Printf.sprintf
         "vault = %S\n[embedding]\ndimensions = 0\n" vault)
  in
  (match config_load_file path with
  | Error (Config.Invalid_value { key = "embedding.dimensions"; _ }) -> ()
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "non-positive dims should fail");
  let path =
    write
      (Printf.sprintf
         "vault = %S\n[embedding]\nquiet_period_seconds = -1\n" vault)
  in
  (match config_load_file path with
  | Error
      (Config.Invalid_value { key = "embedding.quiet_period_seconds"; _ }) ->
      ()
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "negative quiet period should fail");
  (match Config.make_bind ~host:"127.0.0.1" ~port:0 with
  | Error (Config.Invalid_value { key = "bind"; _ }) -> ()
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok _ -> Alcotest.fail "bind constructor accepted an invalid port");
  (match Config.make_bind ~host:"0.0.0.0" ~port:6362 with
  | Error (Config.Invalid_value { key = "bind"; _ }) -> ()
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok _ -> Alcotest.fail "bind constructor accepted a non-loopback host");
  let reject_embedding label ~model ~dimensions ~quiet_period_seconds expected_key =
    match Config.make_embedding ~model ~dimensions ~quiet_period_seconds with
    | Error (Config.Invalid_value { key; _ }) ->
        Alcotest.(check string) label expected_key key
    | Error error -> Alcotest.fail (Config.show_error error)
    | Ok _ -> Alcotest.fail (label ^ ": embedding constructor accepted invalid input")
  in
  reject_embedding "empty model" ~model:"" ~dimensions:8
    ~quiet_period_seconds:0 "embedding.model";
  reject_embedding "zero dimensions" ~model:"model" ~dimensions:0
    ~quiet_period_seconds:0 "embedding.dimensions";
  reject_embedding "negative quiet period" ~model:"model" ~dimensions:8
    ~quiet_period_seconds:(-1) "embedding.quiet_period_seconds"

let test_service_state_instance_shape () =
  let now = 1_700_000_000. in
  let state =
    Service_state.with_instance
      (Some
         {
           id = "abc";
           pid = 123;
           base_url = "http://127.0.0.1:6362";
           started_at = now;
         })
      Service_state.empty
    |> valid_service_state
  in
  (* Round-trip through save/load requires XDG paths; check job_to_json shape. *)
  let summary =
    Service_state.Sync_summary
      {
        generation = 2L;
        documents_added = 1;
        documents_updated = 0;
        documents_deleted = 0;
        documents_failed = 0;
        embedded_chunks = 0;
        total_chunks = 1;
      }
  in
  let job =
    let accepted =
      Service_state.accepted_job ~kind:Service_state.Sync ~id:"s1"
        ~accepted_at:now
    in
    match
      Result.bind (Service_state.start_job ~started_at:now accepted) (fun running ->
          Service_state.complete_job ~finished_at:(now +. 1.) ~generation:2L
            ~summary running)
    with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  match Service_state.job_to_json job with
  | Output.Json.Object fields ->
      let req =
        [
          "kind";
          "id";
          "state";
          "accepted_at";
          "started_at";
          "finished_at";
          "generation";
          "summary";
        ]
      in
      List.iter
        (fun key ->
          match List.assoc_opt key fields with
          | None -> Alcotest.fail ("missing " ^ key)
          | Some _ -> ())
        req;
      (match List.assoc_opt "summary" fields with
      | Some (Output.Json.Object s) ->
          Alcotest.(check bool)
            "documents_added" true
            (match List.assoc_opt "documents_added" s with
            | Some (Output.Json.Int 1) -> true
            | _ -> false)
      | _ -> Alcotest.fail "summary object");
      ignore state
  | _ -> Alcotest.fail "job json"

let test_config_init_absolute_only () =
  let config_home = Filename.temp_file "nema-cfghome" "" in
  Sys.remove config_home;
  Unix.mkdir config_home 0o755;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  let vault = Filename.temp_file "nema-init-vault" "" in
  Sys.remove vault;
  Unix.mkdir vault 0o755;
  (match config_init ~absolute_vault_path:"relative/vault" with
  | Error (Config.Invalid_value { key = "vault"; _ }) -> ()
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "relative path should fail");
  let missing = Filename.concat vault "does-not-exist" in
  (match config_init ~absolute_vault_path:missing with
  | Error (Config.Invalid_value { key = "vault"; _ }) -> ()
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok _ -> Alcotest.fail "missing dir should fail");
  match config_init ~absolute_vault_path:vault with
  | Error e -> Alcotest.fail (Config.show_error e)
  | Ok path -> (
      Alcotest.(check bool) "config written" true (Sys.file_exists path);
      (match config_init ~absolute_vault_path:vault with
      | Error (Config.Already_initialized _) -> ()
      | Error e -> Alcotest.fail (Config.show_error e)
      | Ok _ -> Alcotest.fail "second init should fail");
      match config_load () with
      | Error e -> Alcotest.fail (Config.show_error e)
      | Ok cfg -> Alcotest.(check string) "vault" vault cfg.vault)

let test_state_dir_rejects_regular_file_parent () =
  let state_home = Filename.temp_file "nema-state-file" "" in
  Unix.putenv "XDG_STATE_HOME" state_home;
  match Paths.prepare_daemon_log_path () with
  | Error message ->
      Alcotest.(check string)
        "daemon preparation reports actionable path error"
        (state_home ^ " exists but is not a directory") message
  | Ok _ -> Alcotest.fail "regular file accepted as daemon state directory parent"

let test_config_init_is_atomic_and_exclusive () =
  let config_home = Filename.temp_file "nema-atomic-cfghome" "" in
  Sys.remove config_home;
  Unix.mkdir config_home 0o755;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  let vault = Filename.temp_file "nema-atomic-vault" "" in
  Sys.remove vault;
  Unix.mkdir vault 0o755;
  let child () =
    match config_init ~absolute_vault_path:vault with
    | Ok _ -> exit 0
    | Error (Config.Already_initialized _) -> exit 10
    | Error _ -> exit 20
  in
  let first = match Unix.fork () with 0 -> child () | pid -> pid in
  let second = match Unix.fork () with 0 -> child () | pid -> pid in
  let code pid =
    match snd (Unix.waitpid [] pid) with
    | Unix.WEXITED code -> code
    | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> 128 + signal
  in
  let outcomes = List.sort compare [ code first; code second ] in
  Alcotest.(check (list int)) "one writer wins" [ 0; 10 ] outcomes;
  match config_load () with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config -> Alcotest.(check string) "complete config" vault config.vault

let test_config_default_toml_roundtrip () =
  let root = Filename.temp_file "nema-vault" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let toml = Config.default_config_toml ~vault:root in
  let path = Filename.temp_file "nema-config" ".toml" in
  Out_channel.with_open_bin path (fun oc -> output_string oc toml);
  match config_load_file path with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check string) "vault" root config.vault;
      Alcotest.(check int) "port" 6362 config.bind.port;
      Alcotest.(check int) "dims" 2560 config.embedding.dimensions;
      Alcotest.(check string)
        "default model" "qwen/qwen3-embedding-4b" config.embedding.model;
      Alcotest.(check int)
        "default quiet 300s" 300 config.embedding.quiet_period_seconds

let test_output_mode_resolve () =
  (* Force JSON overrides TTY preference when pretty is not forced. *)
  Alcotest.(check bool)
    "json compact" true
    (Output.Mode.resolve ~json:(Some true) ~pretty:None () = Output.Mode.Compact);
  Alcotest.(check bool)
    "pretty flag" true
    (Output.Mode.resolve ~json:None ~pretty:(Some true) () = Output.Mode.Pretty);
  Alcotest.(check bool)
    "json+pretty" true
    (Output.Mode.resolve ~json:(Some true) ~pretty:(Some true) ()
    = Output.Mode.Pretty);
  Alcotest.(check bool)
    "pretty wins over json false" true
    (Output.Mode.resolve ~json:(Some false) ~pretty:(Some true) ()
    = Output.Mode.Pretty)

let test_error_contract () =
  let error =
    Error.make ~code:Embedding_incomplete ~message:"incomplete"
      ~details:
        (Output.Json.Object
           [
             ("covered_chunks", Output.Json.Int 1);
             ("total_chunks", Output.Json.Int 2);
           ])
      ()
  in
  Alcotest.(check int) "http" 409 (Error.http_status error.code);
  Alcotest.(check int) "cli" 65 (Error.cli_exit error.code);
  match Error.of_json (match Error.envelope error with Object [ ("error", e) ] -> e | _ -> Null)
  with
  | Error message -> Alcotest.fail message
  | Ok decoded -> Alcotest.(check string) "message" "incomplete" decoded.message

let test_vault_errors_include_os_cause () =
  let missing = Filename.temp_file "nema-missing-vault" "" in
  Sys.remove missing;
  match vault_walk (Vault.make missing) with
  | Ok _ -> Alcotest.fail "missing Vault unexpectedly walked"
  | Error error ->
      let message = Vault.show_error error in
      Alcotest.(check bool)
        "operation is reported" true
        (String.starts_with ~prefix:"realpath " message);
      Alcotest.(check bool)
        "OS cause is reported" true
        (String.ends_with ~suffix:(Unix.error_message Unix.ENOENT) message)

let test_vault_read_rejects_malformed_utf8 () =
  let root = Filename.temp_file "nema-vault-utf8" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let path = Filename.concat root "bad.md" in
  Out_channel.with_open_bin path (fun channel ->
      output_bytes channel (Bytes.of_string "\xc3\x28"));
  match vault_read_file (Vault.make root) ~vault_path:"bad.md" with
  | Error (Vault.Io_error message) ->
      Alcotest.(check string)
        "malformed source diagnostic" "bad.md: file is not valid UTF-8" message
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok _ -> Alcotest.fail "malformed UTF-8 source was accepted"

let test_vault_read_defers_io_until_run () =
  let root = Filename.temp_file "nema-vault-read-effect" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let vault = Vault.make root in
  let effect = Vault.read_file vault ~vault_path:"late.md" in
  let path = Filename.concat root "late.md" in
  Out_channel.with_open_bin path (fun channel -> output_string channel "late body");
  match run_eta_effect effect with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok source -> Alcotest.(check string) "late source" "late body" source

let test_vault_walk_defers_io_until_run () =
  let root = Filename.temp_file "nema-vault-walk-effect" "" in
  Sys.remove root;
  let effect = Vault.walk (Vault.make root) in
  Unix.mkdir root 0o755;
  Out_channel.with_open_bin (Filename.concat root "late.md") (fun channel ->
      output_string channel "# Late\n");
  match run_eta_effect effect with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok ([ file ], []) ->
      Alcotest.(check string) "late enumerated path" "late.md" file.vault_path
  | Ok (files, diagnostics) ->
      Alcotest.failf "expected one clean Vault file, got %d files and %d diagnostics"
        (List.length files) (List.length diagnostics)

let test_error_exit_and_http_matrix () =
  let cases =
    [
      (Error.Invalid_request, 400, 64);
      (Error.Not_found, 404, 64);
      (Error.Ambiguous_reference, 400, 64);
      (Error.Cypher_not_read_only, 400, 64);
      (Error.Embedding_incomplete, 409, 65);
      (Error.Rebuild_required, 409, 65);
      (Error.Embedding_provider_unavailable, 503, 69);
      (Error.Rebuild_in_progress, 503, 69);
      (Error.Service_unavailable, 503, 69);
      (Error.Cypher_timeout, 504, 69);
      (Error.Internal_error, 500, 70);
    ]
  in
  List.iter
    (fun (code, http, cli) ->
      Alcotest.(check int)
        (Error.code_to_string code ^ " http")
        http (Error.http_status code);
      Alcotest.(check int)
        (Error.code_to_string code ^ " cli")
        cli (Error.cli_exit code))
    cases

let test_http_response_contract () =
  let expect_invalid name result =
    match result with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " should be invalid")
  in
  let error =
    Error.make ~code:Error.Embedding_incomplete ~message:"incomplete" ()
  in
  (match
     Error.decode_http_response ~status:200
       (Output.Json.List [ Output.Json.String "ok" ])
   with
  | Ok (Error.Http_success _) -> ()
  | Error message -> Alcotest.fail message
  | Ok (Error.Http_error _) -> Alcotest.fail "success decoded as error");
  (match Error.decode_http_response ~status:409 (Error.envelope error) with
  | Ok (Error.Http_error decoded) ->
      Alcotest.(check string) "decoded error" "incomplete" decoded.message
  | Error message -> Alcotest.fail message
  | Ok (Error.Http_success _) -> Alcotest.fail "error decoded as success");
  expect_invalid "error/status mismatch"
    (Error.decode_http_response ~status:200 (Error.envelope error));
  expect_invalid "non-error failure status"
    (Error.decode_http_response ~status:500
       (Output.Json.Object [ ("ready", Output.Json.Bool false) ]));
  expect_invalid "missing details"
    (Error.decode_http_response ~status:409
       (Output.Json.Object
          [
            ( "error",
              Output.Json.Object
                [
                  ("code", Output.Json.String "embedding_incomplete");
                  ("message", Output.Json.String "incomplete");
                ] );
          ]));
  expect_invalid "extra envelope member"
    (Error.decode_http_response ~status:409
       (Output.Json.Object
          [
            ("error", Error.to_json error);
            ("extra", Output.Json.Bool true);
          ]))

let test_request_contract_rejects_invalid_members () =
  let reject expected = function
    | Error error -> Alcotest.(check string) "request error" expected error.Error.message
    | Ok _ -> Alcotest.fail ("invalid request accepted: " ^ expected)
  in
  reject "duplicate request member: query"
    (Nema__Request_contract.validate_object_members ~allowed:[ "query" ]
       (Output.Json.Object
          [
            ("query", Output.Json.String "one");
            ("query", Output.Json.String "two");
          ]));
  reject "unknown request member: extra"
    (Nema__Request_contract.validate_object_members ~allowed:[ "query" ]
       (Output.Json.Object [ ("extra", Output.Json.Bool true) ]));
  reject "query is required"
    (Nema__Request_contract.require_string (Output.Json.Object []) "query");
  reject "top must be a positive integer"
    (Nema__Request_contract.optional_positive_int
       (Output.Json.Object [ ("top", Output.Json.Int 0) ])
       "top" ~default:20);
  reject "request body must be an empty object"
    (Nema__Request_contract.require_empty_object
       (Output.Json.Object [ ("extra", Output.Json.Null) ]));
  reject "duplicate Cypher parameter: path"
    (Nema__Request_contract.cypher_params
       (Output.Json.Object
          [
            ( "params",
              Output.Json.Object
                [
                  ("path", Output.Json.String "one.md");
                  ("path", Output.Json.String "two.md");
                ] );
          ]))

let test_schema_fixed_tables () =
  let nodes =
    Nema__Schema.node_tables ~embedding_dimensions:8
    |> List.map (fun (t : Nema__Schema.node_table) -> t.name)
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "node tables"
    [
      "Block";
      "Document";
      "EmbeddingCache";
      "Meta";
      "OpaqueContent";
      "Property";
      "Reference";
      "SearchChunk";
      "Section";
      "Tag";
    ]
    nodes;
  let rels =
    Nema__Schema.rel_tables ()
    |> List.map (fun (t : Nema__Schema.rel_table) -> t.name)
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "rel tables"
    [
      "HasBlock";
      "HasOpaqueContent";
      "HasProperty";
      "HasReference";
      "HasSearchChunk";
      "HasSection";
      "ParentSection";
      "ParentTag";
      "ResolvesToBlock";
      "ResolvesToDocument";
      "ResolvesToSection";
      "Tagged";
    ]
    rels;
  let tagged =
    List.find (fun (t : Nema__Schema.rel_table) -> t.name = "Tagged") (Nema__Schema.rel_tables ())
  in
  Alcotest.(check (list string))
    "Tagged props" [ "origin" ] (List.map fst tagged.properties)

let test_candidate_depth_bounds () =
  (match Search.candidate_depth ~top:1 ~eligible:1000 with
  | Ok d -> Alcotest.(check int) "min requested 100" 100 d
  | Error e -> Alcotest.fail (Search.show_error e));
  (match Search.candidate_depth ~top:30 ~eligible:1000 with
  | Ok d -> Alcotest.(check int) "5*top" 150 d
  | Error e -> Alcotest.fail (Search.show_error e));
  (match Search.candidate_depth ~top:30 ~eligible:40 with
  | Ok d -> Alcotest.(check int) "eligible cap" 40 d
  | Error e -> Alcotest.fail (Search.show_error e));
  (match Search.candidate_depth ~top:0 ~eligible:10 with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "top 0 should fail");
  match Search.candidate_depth ~top:((max_int / 5) + 1) ~eligible:1000 with
  | Error (Search.Api err) ->
      Alcotest.(check string)
        "invalid_request" "invalid_request" (Error.code_to_string err.code)
  | Error e -> Alcotest.fail (Search.show_error e)
  | Ok _ -> Alcotest.fail "overflow top should fail"

let test_embedding_retry_policy () =
  let random = Eta.Capabilities.random_of_seed 42 in
  let provider_error =
    Eta_ai.Provider_error
      {
        provider = "openrouter";
        status = Some 429;
        code = Some "rate_limit";
        message = "slow down";
        raw = None;
        retry_after_s = Some 45;
      }
    |> Query_embed.error_of_ai_error
  in
  Alcotest.(check (option (float 0.)))
    "structured Retry-After survives provider projection" (Some 45.)
    (Query_embed.retry_after_s provider_error);
  let transport_message =
    Eta_http.Error.make ~method_:"POST"
      ~uri:"https://openrouter.ai/api/v1/embeddings"
      (Eta_http.Error.Body_too_large { limit = 1_048_576; length = 1_048_577 })
    |> fun error -> Embedding.error_to_string (Eta_ai.Eta_http_error error)
  in
  let contains needle text =
    let needle_length = String.length needle in
    let rec loop offset =
      offset + needle_length <= String.length text
      &&
      (String.sub text offset needle_length = needle || loop (offset + 1))
    in
    loop 0
  in
  Alcotest.(check bool)
    "HTTP diagnostics retain failure kind" true
    (contains "Body_too_large" transport_message);
  let d1, a1 =
    Embedding_retry.next_delay ~random ~attempts:1 ~retry_after_s:None
  in
  Alcotest.(check bool) "first jittered delay" true (d1 >= 1. && d1 <= 2.);
  Alcotest.(check int) "attempts stay" 1 a1;
  let d2, a2 =
    Embedding_retry.next_delay ~random ~attempts:2 ~retry_after_s:None
  in
  Alcotest.(check bool) "second jittered delay" true (d2 >= 2. && d2 <= 4.);
  Alcotest.(check int) "attempts2" 2 a2;
  let d3, a3 =
    Embedding_retry.next_delay ~random ~attempts:3 ~retry_after_s:None
  in
  Alcotest.(check (float 1e-6)) "third becomes cooldown" 300. d3;
  Alcotest.(check int) "reset attempts" 0 a3;
  let d_ra, a_ra =
    Embedding_retry.next_delay ~random ~attempts:3 ~retry_after_s:(Some 45.)
  in
  Alcotest.(check (float 1e-6)) "honor retry-after" 45. d_ra;
  Alcotest.(check int) "keep attempts with retry-after" 3 a_ra;
  let _, a_ra4 =
    Embedding_retry.next_delay ~random ~attempts:4 ~retry_after_s:(Some 45.)
  in
  Alcotest.(check int) "saturate retry-after attempts" 3 a_ra4

let test_query_embedding_retries_transient_provider_error () =
  let calls = ref 0 in
  let response ~status body =
    Eta_http.Response.make ~status
      ~body:(Eta_http.Body.Stream.of_bytes [ Bytes.of_string body ]) ()
  in
  let request _request =
    incr calls;
    Eta.Effect.pure
      (if !calls = 1 then
         response ~status:429
           {|{"error":{"message":"Model busy, retry later","code":"engine_overloaded"}}|}
       else
         response ~status:200
           {|{"data":[{"object":"embedding","embedding":[0.25,0.75],"index":0}],"model":"test","object":"list","usage":{"prompt_tokens":1,"total_tokens":1}}|})
  in
  let client =
    Eta_http.Client.make_custom ~protocol:Eta_http.Client.H1 ~request
      ~stats:(fun () -> Eta.Effect.pure None)
      ~shutdown:(fun () -> Eta.Effect.pure ())
  in
  let config = Embedding_config.openrouter ~model:"test" ~dimensions:2 in
  match
    run_eta_effect
      (Query_embed.embed ~http:client ~api_key:(Eta_ai.api_key "test") config
         "query")
  with
  | Error error -> Alcotest.fail (Query_embed.message error)
  | Ok vector ->
      Alcotest.(check int) "transient failure retried once" 2 !calls;
      Alcotest.(check (float 0.)) "first coordinate" 0.25 vector.(0);
      Alcotest.(check (float 0.)) "second coordinate" 0.75 vector.(1)

let test_embedding_worker_owns_scheduling_state () =
  let worker =
    Nema__Embedding_worker.create ~compatible:true ~state:Health.Idle
      ~next_batch_at:None
      ~last_error:None ~bypass_quiet:false ~attempts:0 ~dirty:true
      ~deadline_mono:None ~random:(Eta.Capabilities.random_default ())
  in
  Nema__Embedding_worker.set_deadline worker ~wall:20. ~monotonic:10.;
  Alcotest.(check (option (float 0.)))
    "wall deadline" (Some 20.) (Nema__Embedding_worker.next_batch_at worker);
  Alcotest.(check (option (float 0.)))
    "monotonic deadline" (Some 10.)
    (Nema__Embedding_worker.deadline_mono worker);
  Alcotest.(check int)
    "incremented attempts" 1
    (Nema__Embedding_worker.increment_attempts worker);
  Nema__Embedding_worker.set_availability worker ~state:Health.Backoff
    ~last_error:(Some "provider unavailable");
  Nema__Embedding_worker.set_compatible worker false;
  Alcotest.(check bool)
    "compatibility owned" false (Nema__Embedding_worker.compatible worker);
  Alcotest.(check string)
    "backoff state" "backoff"
    (Health.worker_state_to_string (Nema__Embedding_worker.state worker));
  Alcotest.(check (option string))
    "worker error" (Some "provider unavailable")
    (Nema__Embedding_worker.last_error worker);
  Nema__Embedding_worker.clear_deadline worker;
  Alcotest.(check (option (float 0.)))
    "wall deadline cleared" None
    (Nema__Embedding_worker.next_batch_at worker);
  Alcotest.(check (option (float 0.)))
    "monotonic deadline cleared" None
    (Nema__Embedding_worker.deadline_mono worker)

let test_embedding_batch_validation () =
  let ok =
    Query_embed.validate_batch_vectors ~dimensions:2 ~expected_count:2
      [ [ 0.1; 0.2 ]; [ 0.3; 0.4 ] ]
  in
  (match ok with
  | Ok _ -> ()
  | Error error -> Alcotest.fail (Query_embed.message error));
  let wrong_count =
    Query_embed.validate_batch_vectors ~dimensions:2 ~expected_count:2
      [ [ 0.1; 0.2 ] ]
  in
  (match wrong_count with
  | Error error ->
      Alcotest.(check bool)
        "count" true (String.length (Query_embed.message error) > 0)
  | Ok _ -> Alcotest.fail "expected count error");
  let wrong_dims =
    Query_embed.validate_batch_vectors ~dimensions:2 ~expected_count:1
      [ [ 0.1; 0.2; 0.3 ] ]
  in
  (match wrong_dims with
  | Error (Query_embed.Embedding_error _) -> ()
  | Ok _ -> Alcotest.fail "expected dims error");
  let non_finite =
    Query_embed.validate_batch_vectors ~dimensions:2 ~expected_count:1
      [ [ 0.1; Float.nan ] ]
  in
  (match non_finite with
  | Error (Query_embed.Embedding_error _) -> ()
  | Ok _ -> Alcotest.fail "expected non-finite error");
  let first = [ 1.; 0. ] in
  let second = [ 0.; 1. ] in
  (match
     Query_embed.validate_batch_items ~dimensions:2 ~expected_count:2
       [ (Some 1, second); (Some 0, first) ]
   with
  | Error error -> Alcotest.fail (Query_embed.message error)
  | Ok vectors ->
      Alcotest.(check (list (list (float 0.))))
        "provider indices restore request order" [ first; second ] vectors);
  let expect_invalid name items =
    match
      Query_embed.validate_batch_items ~dimensions:2 ~expected_count:2 items
    with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " should fail")
  in
  expect_invalid "missing index" [ (None, first); (Some 1, second) ];
  expect_invalid "duplicate index" [ (Some 0, first); (Some 0, second) ];
  expect_invalid "out-of-range index"
    [ (Some 0, first); (Some 2, second) ]

let test_frontmatter_flow_plain_scalars_allow_apostrophes () =
  let source =
    "---\ntags: [zettel, moore's-law]\nalias: [AI vs Moore's Law, Seven Times Faster]\n---\n\nBody.\n"
  in
  match Parser.parse source with
  | Ok _ -> ()
  | Error error ->
      Alcotest.fail
        ("valid flow plain scalar rejected: "
       ^ Format.asprintf "%a" Parse_error.pp error)

let test_frontmatter_structure_scanner () =
  let valid =
    "---\nflow: {message: \"a,b:c#d\", values: [1, 2]} # ] ignored\n---\n"
  in
  (match Parser.parse valid with
  | Ok _ -> ()
  | Error error ->
      Alcotest.fail
        ("quoted flow separators were misclassified: "
        ^ Format.asprintf "%a" Parse_error.pp error));
  let malformed = "---\nflow: {message: value]]}\n---\n" in
  match Parser.parse malformed with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "unbalanced flow delimiters were accepted"

let test_frontmatter_decodes_mapping_keys () =
  let source =
    "---\n\"line\\nkey\": block\n'single''quote': single\nflow: {\"tab\\tkey\": flow}\nitems:\n  - \"snowman\\u2603\": list\n---\n"
  in
  let fields =
    match Parser.parse source with
    | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
    | Ok { Ast.frontmatter = Some frontmatter; _ } -> frontmatter.fields
    | Ok _ -> Alcotest.fail "missing frontmatter"
  in
  Alcotest.(check bool) "double-quoted block key" true
    (List.mem_assoc "line\nkey" fields);
  Alcotest.(check bool) "single-quoted block key" true
    (List.mem_assoc "single'quote" fields);
  (match List.assoc_opt "flow" fields with
  | Some { Ast.value = Ast.Yaml_object flow; _ } ->
      Alcotest.(check bool) "double-quoted flow key" true
        (List.mem_assoc "tab\tkey" flow)
  | _ -> Alcotest.fail "missing flow object");
  (match List.assoc_opt "items" fields with
  | Some { Ast.value = Ast.Yaml_list [ { value = Yaml_object item; _ } ]; _ } ->
      Alcotest.(check bool) "unicode list mapping key" true
        (List.mem_assoc "snowman☃" item)
  | _ -> Alcotest.fail "missing list mapping");
  match Parser.parse "---\n\"bad\\q\": value\n---\n" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "invalid mapping-key escape was accepted"

let test_frontmatter_rejects_duplicate_mapping_keys () =
  let cases =
    [
      ("block mapping", "---\nname: first\nname: second\n---\n");
      ("decoded block key", "---\nname: first\n\"name\": second\n---\n");
      ("nested mapping", "---\nouter:\n  name: first\n  name: second\n---\n");
      ("flow mapping", "---\nvalue: {name: first, \"name\": second}\n---\n");
      ( "list-item mapping",
        "---\nitems:\n  - name: first\n    name: second\n---\n" );
    ]
  in
  List.iter
    (fun (name, source) ->
      match Parser.parse source with
      | Error error ->
          Alcotest.(check string)
            (name ^ " diagnostic")
            "frontmatter mapping key \"name\" is duplicated"
            (Parse_error.message error)
      | Ok _ -> Alcotest.fail (name ^ " duplicate was accepted"))
    cases

let test_parse_json_preserves_large_numbers () =
  let source =
    "---\nlarge_integer: 123456789012345678901234567890\nlarge_exponent: 1e1000\n---\n"
  in
  match Parser.parse source with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok document ->
      let json = Ast_json.of_document document in
      let encoded = Output.Json.to_string json in
      (match Output.Json.parse encoded with
      | Error error -> Alcotest.fail ("parse JSON is invalid: " ^ error)
      | Ok _ -> ());
      match json with
      | Output.Json.Object fields -> (
          match List.assoc_opt "frontmatter" fields with
          | Some (Output.Json.Object frontmatter) -> (
              match List.assoc_opt "fields" frontmatter with
              | Some (Output.Json.Object yaml) ->
                  Alcotest.(check bool)
                    "large integer remains an exact JSON number" true
                    (List.assoc_opt "large_integer" yaml
                    = Some
                        (Output.Json.Number
                           "123456789012345678901234567890"));
                  Alcotest.(check bool)
                    "large exponent remains a finite JSON lexeme" true
                    (List.assoc_opt "large_exponent" yaml
                    = Some (Output.Json.Number "1e1000"))
              | _ -> Alcotest.fail "missing frontmatter fields")
          | _ -> Alcotest.fail "missing frontmatter object")
      | _ -> Alcotest.fail "parse view must be an object"

let test_ordered_list_marker_is_bounded () =
  let source = String.make 100 '9' ^ ". item\n" in
  match Parser.parse source with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok { blocks = [ { value = Ast.Paragraph _; _ } ]; _ } -> ()
  | Ok _ -> Alcotest.fail "an overlong CommonMark list marker must remain text"

let test_plain_inline_parse_is_linear () =
  let source = String.make (80 * 1024) 'a' in
  let started_at = Unix.gettimeofday () in
  let parsed = Parser.parse source in
  let elapsed = Unix.gettimeofday () -. started_at in
  (match parsed with
  | Ok
      {
        blocks = [ { Ast.value = Paragraph [ { Ast.value = Text text; _ } ]; _ } ];
        _;
      } ->
      Alcotest.(check string) "plain text preserved" source text
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | _ -> Alcotest.fail "plain text must produce one text inline");
  Alcotest.(check bool)
    "80 KiB plain inline parse completes without quadratic rescanning" true
    (elapsed < 1.0)

let test_project_title_and_chunks () =
  let source = "---\ntitle: Hello\n---\n\n# Heading\n\nBody text.\n" in
  let embedding_config =
    Embedding_config.openrouter ~model:"test" ~dimensions:8
  in
  match Project.of_source ~path:"notes/a.md" ~source ~embedding_config with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok doc ->
      Alcotest.(check string) "title" "Hello" doc.title;
      Alcotest.(check bool) "has sections" true (doc.sections <> []);
      Alcotest.(check bool) "has chunks" true (doc.search_chunks <> [])

let test_project_omits_whitespace_only_heading_preamble () =
  let source = "---\ntitle: OpenAI advances large\n---\n\n# OpenAI\n\nBody text.\n" in
  let embedding_config =
    Embedding_config.openrouter ~model:"test" ~dimensions:2
  in
  match Project.of_source ~path:"openai.md" ~source ~embedding_config with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok document -> (
      match document.sections with
      | [ section ] ->
          Alcotest.(check string) "first heading" "OpenAI" section.heading;
          Alcotest.(check (option string)) "top heading has no parent" None
            section.parent_id;
          Alcotest.(check bool) "section contains body" true
            (String.length section.text > String.length "# OpenAI")
      | sections ->
          Alcotest.failf "expected one content section, got %d"
            (List.length sections));
  let source = "Introduction.\n\n# Details\n\nBody.\n" in
  match Project.of_source ~path:"intro.md" ~source ~embedding_config with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok document -> (
      match document.sections with
      | [ preamble; heading ] ->
          Alcotest.(check string) "preamble retained" "Introduction.\n\n"
            preamble.text;
          Alcotest.(check (option string)) "heading parent" (Some preamble.id)
            heading.parent_id
      | sections ->
          Alcotest.failf "expected preamble and heading, got %d"
            (List.length sections))

let test_project_title_precedence () =
  let embedding_config =
    Embedding_config.openrouter ~model:"test" ~dimensions:8
  in
  let check path source expected =
    match Project.of_source ~path ~source ~embedding_config with
    | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
    | Ok doc -> Alcotest.(check string) path expected doc.title
  in
  check "stem-only.md" "no heading here\n" "stem-only";
  check "h1.md" "# From H1\n\nbody\n" "From H1";
  check "fm.md" "---\ntitle: From Frontmatter\n---\n# From H1\n\nbody\n"
    "From Frontmatter"

let test_project_collects_nested_tags_and_block_ids () =
  let source =
    "# Root #root-tag ^root-block\n\n> Quoted #quote-tag ^quote-block\n\n- Item #item-tag\n"
  in
  let embedding_config =
    Embedding_config.openrouter ~model:"test" ~dimensions:8
  in
  match Project.of_source ~path:"nested.md" ~source ~embedding_config with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok document ->
      let tags = List.map (fun (tag : Project.tag) -> tag.display) document.tags in
      List.iter
        (fun tag ->
          Alcotest.(check bool) ("tag " ^ tag) true (List.mem tag tags))
        [ "root-tag"; "quote-tag"; "item-tag" ];
      let block_ids =
        List.map (fun (block : Project.block) -> block.block_id) document.blocks
      in
      List.iter
        (fun block_id ->
          Alcotest.(check bool)
            ("block " ^ block_id) true (List.mem block_id block_ids))
        [ "root-block"; "quote-block" ]

let test_property_yaml_numbers_are_validated () =
  let yaml value : Ast.yaml =
    {
      position = Position.unsafe_make ~start_offset:0 ~end_offset:(String.length value);
      value = Ast.Yaml_number value;
    }
  in
  Alcotest.(check bool)
    "valid frontmatter number preserves its lexeme" true
    (Output.Json.equal
       (Property.yaml_to_json (yaml "1.00e2"))
       (Output.Json.Number "1.00e2"));
  (match
     Property.project_frontmatter ~document_path:"number.md"
       [ ("number", yaml "1.00e2") ]
   with
  | [ property ] ->
      Alcotest.(check bool)
        "projected Property number is canonical" true
        (Output.Json.equal property.Property.value (Output.Json.Number "1e2"))
  | _ -> Alcotest.fail "one scalar must project to one Property");
  Alcotest.check_raises "malformed number fails loudly"
    (Invalid_argument
       "invalid YAML number \"--1\" in projected AST: invalid JSON number")
    (fun () -> ignore (Property.yaml_to_json (yaml "--1")))

let test_opaque_raw_source_matches_source_range () =
  let source =
    String.concat ""
      [
        "# Opaque\n\n";
        "```mermaid\nflowchart LR\n  A-->B\n```\n\n";
        "~~~math\nx + y\n~~~\n\n";
        "$$\nz = 1\n$$\n\n";
        "```excalidraw\nopaque drawing payload\n```\n\n";
        "<div>\nopaque html\n</div>\n";
      ]
  in
  let embedding_config =
    Embedding_config.openrouter ~model:"test" ~dimensions:8
  in
  match Project.of_source ~path:"opaque.md" ~source ~embedding_config with
  | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
  | Ok doc ->
      Alcotest.(check bool) "has opaque records" true (doc.opaque <> []);
      List.iter
        (fun (opaque : Project.opaque) ->
          let expected =
            String.sub source opaque.byte_start
              (opaque.byte_end - opaque.byte_start)
          in
          Alcotest.(check string)
            (opaque.syntax_hint ^ " exact source slice") expected opaque.raw_source)
        doc.opaque

let test_health_status_serialization () =
  Alcotest.(check (list string))
    "corpus statuses" [ "healthy"; "degraded"; "unavailable" ]
    (List.map Health.corpus_status_to_string
       [ Health.Corpus_healthy; Health.Corpus_degraded; Health.Corpus_unavailable ]);
  Alcotest.(check (list string))
    "watcher statuses" [ "healthy"; "degraded" ]
    (List.map Health.watcher_status_to_string
       [ Health.Watcher_healthy; Health.Watcher_degraded ]);
  Alcotest.(check (list string))
    "embedding statuses" [ "ready"; "incomplete"; "unavailable" ]
    (List.map Health.embedding_status_to_string
       [
         Health.Embedding_ready;
         Health.Embedding_incomplete;
         Health.Embedding_unavailable;
       ]);
  Alcotest.(check (list string))
    "check statuses" [ "healthy"; "unhealthy"; "skipped" ]
    (List.map Health.check_status_to_string
       [ Health.Check_healthy; Health.Check_unhealthy; Health.Check_skipped ]);
  Alcotest.(check (list string))
    "check severities" [ "error"; "warning"; "info" ]
    (List.map Health.check_severity_to_string
       [
         Health.Severity_error;
         Health.Severity_warning;
         Health.Severity_info;
       ])

let test_closed_markdown_link_targets () =
  let destination target = Ast.link_destination target in
  Alcotest.(check (option string))
    "direct destination" (Some "direct.md")
    (destination (Ast.Direct { destination = "direct.md"; title = None }));
  Alcotest.(check (option string))
    "resolved reference destination" (Some "resolved.md")
    (destination
       (Ast.Resolved_reference
          { label = "ref"; destination = "resolved.md"; title = Some "Title" }));
  Alcotest.(check (option string))
    "unresolved reference has no destination" None
    (destination (Ast.Unresolved_reference "missing"));
  Alcotest.(check (option string))
    "unresolved inline has no title" None
    (Ast.link_title Ast.Unresolved_inline);
  let position = Position.unsafe_make ~start_offset:0 ~end_offset:1 in
  let block definition : Ast.block =
    {
      position;
      block_id = None;
      value = Ast.Link_reference_definition definition;
    }
  in
  Alcotest.(check bool)
    "malformed definitions are a distinct state" false
    (Ast.equal_block
       (block Ast.Malformed_link_reference)
       (block
          (Ast.Defined_link_reference
             { label = "ref"; destination = "note.md"; title = None })))

let () =
  Alcotest.run "nema"
    [
      ( "filter",
        [
          Alcotest.test_case "path and tag" `Quick test_filter_path_and_tag;
          Alcotest.test_case "rejects empty all" `Quick
            test_filter_rejects_empty_all;
          Alcotest.test_case "property and reference" `Quick
            test_filter_property_and_reference;
          Alcotest.test_case "Gregorian date validation" `Quick
            test_filter_dates_use_gregorian_validation;
          Alcotest.test_case "property JSON pointer validation" `Quick
            test_filter_property_json_pointer_validation;
          Alcotest.test_case "path under" `Quick test_filter_path_under;
          Alcotest.test_case "not and any" `Quick test_filter_not_and_any;
          Alcotest.test_case "singleton all and any" `Quick
            test_filter_singleton_all_and_any;
          Alcotest.test_case "path and tag validation" `Quick
            test_filter_path_and_tag_validation;
        ] );
      ( "ids",
        [
          Alcotest.test_case "embedding key payload version" `Quick
            test_embedding_key_includes_payload_version;
          Alcotest.test_case "search payload version constant" `Quick
            test_search_payload_version_constant;
          Alcotest.test_case "length prefixes external parts" `Quick
            test_ids_length_prefix_external_parts;
          Alcotest.test_case "operational IDs use Eta entropy" `Quick
            test_operational_ids_use_eta_entropy;
        ] );
      ( "service_state",
        [
          Alcotest.test_case "history trim" `Quick
            test_service_state_history_trim;
          Alcotest.test_case "job summary shape" `Quick
            test_service_state_instance_shape;
          Alcotest.test_case "save load roundtrip" `Quick
            test_service_state_save_load_roundtrip;
          Alcotest.test_case "rejects invalid JSON shape" `Quick
            test_service_state_rejects_invalid_json_shape;
          Alcotest.test_case "rejects impossible jobs" `Quick
            test_service_state_rejects_impossible_jobs;
          Alcotest.test_case "typed job transitions" `Quick
            test_service_state_typed_transitions;
          Alcotest.test_case "transaction validation" `Quick
            test_job_store_transaction_validation;
          Alcotest.test_case "durable snapshot publication" `Quick
            test_job_store_publishes_durable_snapshot;
          Alcotest.test_case "Lifecycle owns registration and inspection" `Quick
            test_lifecycle_owns_lazy_registration_and_inspection;
          Alcotest.test_case "Lifecycle refuses mismatched stop" `Quick
            test_lifecycle_refuses_identity_mismatched_stop;
          Alcotest.test_case "Lifecycle spawn is lazy and exec-safe" `Quick
            test_lifecycle_spawn_is_lazy_and_exec_failure_exits_child;
          Alcotest.test_case "maintenance owns jobs and wake generation" `Quick
            test_maintenance_owns_jobs_and_wake_generation;
          Alcotest.test_case "corpus owns availability and diagnostics" `Quick
            test_corpus_state_owns_availability_and_diagnostics;
          Alcotest.test_case "identity matches" `Quick
            test_service_state_identity_matches;
          Alcotest.test_case "decode health identity" `Quick
            test_health_decodes_instance_status;
          Alcotest.test_case "next job order" `Quick
            test_service_state_next_job_order;
          Alcotest.test_case "typed health statuses" `Quick
            test_health_status_serialization;
        ] );
      ( "search_payload",
        [
          Alcotest.test_case "clip and chunk" `Quick
            test_search_payload_clip_and_chunk;
          Alcotest.test_case "boundary bytes are not truncated" `Quick
            test_search_payload_never_truncates_boundary_bytes;
          Alcotest.test_case "prefers Markdown block boundary" `Quick
            test_search_payload_prefers_markdown_block_boundary;
          Alcotest.test_case "prefers latest blank boundary" `Quick
            test_search_payload_prefers_latest_blank_boundary;
          Alcotest.test_case "no invented timestamp alias" `Quick
            test_resolve_does_not_invent_timestamp_alias;
          Alcotest.test_case "source-directory resolution" `Quick
            test_resolve_prefers_source_directory;
          Alcotest.test_case "exact number canonicalization" `Quick
            test_json_number_canonical_equality;
          Alcotest.test_case "rejects invalid JSON numbers" `Quick
            test_json_rejects_invalid_numbers;
        ] );
      ( "time",
        [ Alcotest.test_case "strict RFC 3339" `Quick test_time_util_strict_rfc3339 ] );
      ( "config",
        [
          Alcotest.test_case "load file is a lazy Eta effect" `Quick
            test_config_load_file_defers_io_until_run;
          Alcotest.test_case "default toml" `Quick
            test_config_default_toml_roundtrip;
          Alcotest.test_case "rejects unknown key" `Quick
            test_config_rejects_unknown_key;
          Alcotest.test_case "rejects duplicate definitions" `Quick
            test_config_rejects_duplicate_definitions;
          Alcotest.test_case "rejects non-loopback bind" `Quick
            test_config_rejects_non_loopback_bind;
          Alcotest.test_case "rejects malformed loopback bind" `Quick
            test_config_rejects_malformed_loopback_bind;
          Alcotest.test_case "accepts loopback bind addresses" `Quick
            test_config_accepts_loopback_bind_addresses;
          Alcotest.test_case "init absolute only" `Quick
            test_config_init_absolute_only;
          Alcotest.test_case "state dir rejects file parent" `Quick
            test_state_dir_rejects_regular_file_parent;
          Alcotest.test_case "init is atomic and exclusive" `Quick
            test_config_init_is_atomic_and_exclusive;
          Alcotest.test_case "rejects invalid embedding" `Quick
            test_config_rejects_invalid_embedding;
        ] );
      ( "error",
        [
          Alcotest.test_case "contract" `Quick test_error_contract;
          Alcotest.test_case "filesystem diagnostics include OS cause" `Quick
            test_vault_errors_include_os_cause;
          Alcotest.test_case "Vault read rejects malformed UTF-8" `Quick
            test_vault_read_rejects_malformed_utf8;
          Alcotest.test_case "Vault read is a lazy Eta effect" `Quick
            test_vault_read_defers_io_until_run;
          Alcotest.test_case "Vault walk is a lazy Eta effect" `Quick
            test_vault_walk_defers_io_until_run;
          Alcotest.test_case "exit and http matrix" `Quick
            test_error_exit_and_http_matrix;
          Alcotest.test_case "HTTP response contract" `Quick
            test_http_response_contract;
          Alcotest.test_case "strict request contract" `Quick
            test_request_contract_rejects_invalid_members;
        ] );
      ( "output",
        [
          Alcotest.test_case "mode resolve" `Quick test_output_mode_resolve;
          Alcotest.test_case "CLI response contracts" `Quick
            test_cli_response_contracts;
          Alcotest.test_case "lifecycle health response contract" `Quick
            test_lifecycle_health_response_contract;
        ] );
      ( "embedding",
        [
          Alcotest.test_case "batch validation" `Quick
            test_embedding_batch_validation;
          Alcotest.test_case "retry policy" `Quick test_embedding_retry_policy;
          Alcotest.test_case "query retries transient provider error" `Quick
            test_query_embedding_retries_transient_provider_error;
          Alcotest.test_case "worker owns scheduling state" `Quick
            test_embedding_worker_owns_scheduling_state;
        ] );
      ( "search",
        [
          Alcotest.test_case "candidate depth bounds" `Quick
            test_candidate_depth_bounds;
        ] );
      ( "schema",
        [
          Alcotest.test_case "fixed tables" `Quick test_schema_fixed_tables;
        ] );
      ( "project",
        [
          Alcotest.test_case "title and chunks" `Quick
            test_project_title_and_chunks;
          Alcotest.test_case "omit whitespace heading preamble" `Quick
            test_project_omits_whitespace_only_heading_preamble;
          Alcotest.test_case "title precedence" `Quick
            test_project_title_precedence;
          Alcotest.test_case "collect nested tags and block ids" `Quick
            test_project_collects_nested_tags_and_block_ids;
          Alcotest.test_case "validate projected YAML numbers" `Quick
            test_property_yaml_numbers_are_validated;
          Alcotest.test_case "opaque raw source is exact source slice" `Quick
            test_opaque_raw_source_matches_source_range;
        ] );
      ( "parser",
        [
          Alcotest.test_case "flow plain scalar apostrophes" `Quick
            test_frontmatter_flow_plain_scalars_allow_apostrophes;
          Alcotest.test_case "frontmatter structure scanner" `Quick
            test_frontmatter_structure_scanner;
          Alcotest.test_case "frontmatter mapping keys" `Quick
            test_frontmatter_decodes_mapping_keys;
          Alcotest.test_case "frontmatter duplicate mapping keys" `Quick
            test_frontmatter_rejects_duplicate_mapping_keys;
          Alcotest.test_case "JSON preserves large numbers" `Quick
            test_parse_json_preserves_large_numbers;
          Alcotest.test_case "ordered list marker is bounded" `Quick
            test_ordered_list_marker_is_bounded;
          Alcotest.test_case "plain inline parse is linear" `Quick
            test_plain_inline_parse_is_linear;
          Alcotest.test_case "closed Markdown link targets" `Quick
            test_closed_markdown_link_targets;
        ] );
    ]
