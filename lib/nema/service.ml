type worker_snapshot = {
  mutable state : Health.worker_state;
  mutable next_batch_at : string option;
  mutable last_error : string option;
  mutable bypass_quiet : bool;
}

type effect_runner = {
  run : 'a. ('a, Query_embed.error) Eta.Effect.t -> ('a, Query_embed.error) result;
  run_cypher : 'a. ('a, Cypher.error) Eta.Effect.t -> ('a, Cypher.error) result;
}

type planner_runner = { run : 'a. (unit -> 'a) -> 'a }

type work_observer = {
  run : 'a. name:string -> attrs:(string * string) list -> (unit -> 'a) -> 'a;
}

type t = {
  config : Config.t;
  mutable conn : Db.Connection.t;
  embedding_config : Embedding_config.t;
  mutable embedding_compatible : bool;
  instance_id : string;
  base_url : string;
  pid : int;
  started_at : float;
  mutable ready : bool;
  mutable rebuild_in_progress : bool;
  mutable rebuild_health : Health.t option;
  mutable health_snapshot : Health.t option;
  unindexed : (string, string) Hashtbl.t;
  reconciliation_errors : (string, string) Hashtbl.t;
  mutable corpus_last_error : string option;
  mutable vault_unavailable : bool;
  mutable watcher_status : string;
  mutable watcher_last_event_at : string option;
  mutable watcher_last_error : string option;
  worker : worker_snapshot;
  mutable http_client : Eta_http.Client.t option;
  mutable effect_runner : effect_runner option;
  mutable planner_runner : planner_runner;
  mutable work_observer : work_observer;
  gate : Gate.t;
  jobs_mutex : Eio.Mutex.t;
  wake : Eio.Condition.t;
  mutable wake_generation : int;
  mutable embedding_attempts : int;
  retry_random : Eta.Capabilities.random;
  mutable embedding_dirty : bool;
  mutable worker_deadline_mono : float option;
  file_mtimes : (string, int64) Hashtbl.t;
  mutable rebuild_required_reason : string option;
  mutable watcher : Watcher.t option;
  pending_watch_paths : (string, bool) Hashtbl.t;
  mutable pending_watch_overflow : bool;
  mutable watch_last_event_mono : float option;
  mutable watch_retry_at_mono : float option;
  mutable now_mono : unit -> float;
  mutable monotonic_clock_set : bool;
  mutable buffering_startup_events : bool;
  mutable tag_catalog : Tag_catalog.t;
}

let worker_availability ~embedding_compatible =
  if not embedding_compatible then
    ( Health.Unavailable,
      Some
        "embedding configuration is incompatible with the active vector index; run `nema rebuild`" )
  else
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | None | Some "" ->
        (Health.Unavailable, Some "OPENROUTER_API_KEY is not set")
    | Some _ -> (Health.Idle, None)

let retry_of_error (error : Service_state.job_error) =
  if error.code <> "embedding_provider_unavailable" then None
  else
    match error.details with
      | Output.Json.Object fields -> (
          match
            ( List.assoc_opt "attempts_in_cycle" fields,
              List.assoc_opt "not_before" fields,
              List.assoc_opt "bypass_quiet" fields )
          with
          | ( Some (Output.Json.Int attempts),
              Some (Output.Json.String not_before),
              Some (Output.Json.Bool bypass_quiet) ) -> (
              match Time_util.of_rfc3339 not_before with
              | Ok deadline ->
                  Some
                    ( attempts,
                      deadline,
                      not_before,
                      bypass_quiet,
                      error.message )
              | Error _ -> None)
          | _ -> None)
      | _ -> None

let retry_of_state (state : Service_state.t) =
  match state.sync.active with
  | Some { state = Service_state.Running; error = Some error; _ } ->
      retry_of_error error
  | _ -> (
      match state.sync.history with
      | { state = Failed; error = Some error; _ } :: _ -> retry_of_error error
      | [] | _ :: _ -> None)

let create ~config ~conn ~embedding_compatible ~persisted_state ?rebuild_required
    ~instance_id ~base_url () =
  let worker_state, worker_error = worker_availability ~embedding_compatible in
  let persisted_retry = retry_of_state persisted_state in
  let now = Time_util.now_unix () in
  let worker_state, next_batch_at, worker_error, bypass_quiet, attempts =
    match (worker_state, persisted_retry) with
    | Health.Unavailable, _ ->
        (worker_state, None, worker_error, false, 0)
    | _, Some (attempts, deadline, not_before, bypass_quiet, message)
      when deadline > now ->
        ( Health.Backoff,
          Some not_before,
          Some message,
          bypass_quiet,
          attempts )
    | _, Some (attempts, _, _, bypass_quiet, message) when attempts > 0 ->
        (worker_state, None, Some message, bypass_quiet, attempts)
    | _, Some _ | _, None -> (worker_state, None, worker_error, false, 0)
  in
  {
    config;
    conn;
    embedding_config = Embedding_config.of_config config;
    embedding_compatible;
    instance_id;
    base_url;
    pid = Unix.getpid ();
    started_at = Time_util.now_unix ();
    ready = false;
    rebuild_in_progress = false;
    rebuild_health = None;
    health_snapshot = None;
    unindexed = Hashtbl.create 16;
    reconciliation_errors = Hashtbl.create 16;
    corpus_last_error = None;
    vault_unavailable = false;
    watcher_status = "healthy";
    watcher_last_event_at = None;
    watcher_last_error = None;
    worker =
      {
        state = worker_state;
        next_batch_at;
        last_error = worker_error;
        bypass_quiet;
      };
    http_client = None;
    effect_runner = None;
    planner_runner = { run = (fun f -> f ()) };
    work_observer = { run = (fun ~name:_ ~attrs:_ f -> f ()) };
    gate = Gate.create ();
    jobs_mutex = Eio.Mutex.create ();
    wake = Eio.Condition.create ();
    wake_generation = 0;
    embedding_attempts = attempts;
    retry_random = Eta.Capabilities.random_default ();
    embedding_dirty = true;
    worker_deadline_mono =
      Option.bind next_batch_at (fun timestamp ->
          match Time_util.of_rfc3339 timestamp with
          | Ok deadline -> Some deadline
          | Error _ -> None);
    file_mtimes = Hashtbl.create 256;
    rebuild_required_reason = rebuild_required;
    watcher = None;
    pending_watch_paths = Hashtbl.create 64;
    pending_watch_overflow = false;
    watch_last_event_mono = None;
    watch_retry_at_mono = None;
    now_mono = Unix.gettimeofday;
    monotonic_clock_set = false;
    buffering_startup_events = false;
    tag_catalog = Tag_catalog.empty ();
  }

let set_http_client t client = t.http_client <- Some client
let ready t = t.ready
let instance_id t = t.instance_id
let base_url t = t.base_url
let pid t = t.pid

let with_jobs t f =
  Eio.Mutex.lock t.jobs_mutex;
  Fun.protect ~finally:(fun () -> Eio.Mutex.unlock t.jobs_mutex) f

let set_effect_runner t runner = t.effect_runner <- Some runner
let set_planner_runner t runner = t.planner_runner <- runner
let set_work_observer t observer = t.work_observer <- observer

let monotonic_seconds clock =
  Eio.Time.Mono.now clock |> Mtime.to_uint64_ns |> Int64.to_float
  |> fun nanoseconds -> nanoseconds /. 1_000_000_000.

let set_monotonic_clock t clock =
  if not t.monotonic_clock_set then (
    let remaining =
      Option.bind t.worker.next_batch_at (fun timestamp ->
          match Time_util.of_rfc3339 timestamp with
          | Ok deadline -> Some (max 0. (deadline -. Time_util.now_unix ()))
          | Error _ -> None)
    in
    t.now_mono <- (fun () -> monotonic_seconds clock);
    t.worker_deadline_mono <-
      Option.map (fun delay -> t.now_mono () +. delay) remaining;
    if Option.is_some t.watch_last_event_mono then
      t.watch_last_event_mono <- Some (t.now_mono ());
    t.monotonic_clock_set <- true)

let clear_worker_deadline t =
  t.worker.next_batch_at <- None;
  t.worker_deadline_mono <- None

let set_worker_deadline t deadline =
  t.worker.next_batch_at <- Some (Time_util.to_rfc3339 deadline);
  let delay = max 0. (deadline -. Time_util.now_unix ()) in
  t.worker_deadline_mono <- Some (t.now_mono () +. delay)

let set_worker_delay t delay =
  let deadline = Time_util.now_unix () +. delay in
  t.worker.next_batch_at <- Some (Time_util.to_rfc3339 deadline);
  t.worker_deadline_mono <- Some (t.now_mono () +. delay);
  deadline

let signal_background t =
  t.wake_generation <- t.wake_generation + 1;
  Eio.Condition.broadcast t.wake

let api_key () =
  match Sys.getenv_opt "OPENROUTER_API_KEY" with
  | None | Some "" -> None
  | Some key -> Some (Eta_ai.api_key key)

let json_response ?(status = 200) json =
  let body = Output.Json.to_string json in
  let headers =
    match
      Eta_http.Core.Header.of_list
        [ ("content-type", "application/json; charset=utf-8") ]
    with
    | Ok headers -> headers
    | Error _ -> Eta_http.Core.Header.empty
  in
  Eta_http.Server.Response.make ~status ~headers
    ~body:(Eta_http.Server.Response.Body.string body)
    ()

let error_response error =
  json_response ~status:(Error.http_status error.Error.code)
    (Error.envelope error)

let note_internal_error_response t error =
  let message = Note.show_error error in
  t.corpus_last_error <- Some message;
  Output.Stderr.error message;
  error_response (Error.make ~code:Error.Internal_error ~message ())

let parse_json_body request =
  Eta_http.Server.Body.read_all (Eta_http.Server.Request.body request)
  |> Eta.Effect.map (fun bytes ->
         let text = String.trim (Bytes.to_string bytes) in
         if text = "" then
           Error
             (Error.make ~code:Error.Invalid_request
                ~message:"request body is required" ())
         else match Output.Json.parse text with
         | Ok json -> Ok json
         | Error message ->
             Error
               (Error.make ~code:Error.Invalid_request
                  ~message:("invalid JSON body: " ^ message)
                  ()))

let validate_object_members ~allowed = function
  | Output.Json.Object fields as body ->
      let seen = Hashtbl.create (List.length fields) in
      let rec loop = function
        | [] -> Ok body
        | (name, _) :: rest ->
            if Hashtbl.mem seen name then
              Error
                (Error.make ~code:Error.Invalid_request
                   ~message:("duplicate request member: " ^ name) ())
            else if not (List.mem name allowed) then
              Error
                (Error.make ~code:Error.Invalid_request
                   ~message:("unknown request member: " ^ name) ())
            else (
              Hashtbl.add seen name ();
              loop rest)
      in
      loop fields
  | _ ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:"request body must be an object" ())

let json_field name = function
  | Output.Json.Object fields ->
      List.find_map
        (fun (key, value) -> if key = name then Some value else None)
        fields
  | _ -> None

let require_string_field obj name =
  match json_field name obj with
  | Some (Output.Json.String value) -> Ok value
  | Some _ ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:(name ^ " must be a string")
           ())
  | None ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:(name ^ " is required")
           ())

let optional_positive_int obj name ~default =
  match json_field name obj with
  | None -> Ok default
  | Some (Output.Json.Int n) when n > 0 -> Ok n
  | Some _ ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:(name ^ " must be a positive integer")
           ())

let rec ladybug_value_of_json = function
  | Output.Json.Null -> Db.Value.Null
  | Bool value -> Db.Value.Bool value
  | Int value -> Db.Value.Int (Int64.of_int value)
  | Float value -> Db.Value.Float value
  | Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Value.Int value
      | None -> Db.Value.Float (float_of_string value))
  | String value -> Db.Value.String value
  | List values -> Db.Value.List (List.map ladybug_value_of_json values)
  | Object fields ->
      Db.Value.Map
        (List.map
           (fun (name, value) -> (name, ladybug_value_of_json value))
           fields)

let ladybug_param_of_json name = function
  | Output.Json.Null -> Db.Param.null name
  | Bool value -> Db.Param.bool name value
  | Int value -> Db.Param.int name (Int64.of_int value)
  | Float value -> Db.Param.float name value
  | Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Param.int name value
      | None -> Db.Param.float name (float_of_string value))
  | String value -> Db.Param.string name value
  | List values ->
      Db.Param.list name (List.map ladybug_value_of_json values)
  | Object fields ->
      Db.Param.map name
        (List.map
           (fun (field, value) -> (field, ladybug_value_of_json value))
           fields)

let cypher_params body =
  match json_field "params" body with
  | None -> Ok []
  | Some (Output.Json.Object fields) ->
      let seen = Hashtbl.create (List.length fields) in
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | (name, value) :: rest ->
            if Hashtbl.mem seen name then
              Error
                (Error.make ~code:Error.Invalid_request
                   ~message:("duplicate Cypher parameter: " ^ name) ())
            else (
              Hashtbl.add seen name ();
              loop (ladybug_param_of_json name value :: acc) rest)
      in
      loop [] fields
  | Some _ ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:"params must be an object" ())

let require_empty_object = function
  | Output.Json.Object [] -> Ok ()
  | Object _ ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:"request body must be an empty object" ())
  | _ ->
      Error
        (Error.make ~code:Error.Invalid_request
           ~message:"request body must be an object" ())

let unavailable_health t ?previous ?observation ~check_id reason =
  Health.unavailable ?previous ?observation ~pid:t.pid ~instance_id:t.instance_id
    ~unindexed_documents:(Hashtbl.length t.unindexed)
    ~watcher_status:t.watcher_status
    ~watcher_last_event_at:t.watcher_last_event_at
    ~watcher_last_error:t.watcher_last_error ~worker_state:t.worker.state
    ~next_batch_at:t.worker.next_batch_at
    ~embedding_last_error:t.worker.last_error ~check_id ~reason ()

let health t =
  if t.rebuild_in_progress then
    Ok
      (match t.rebuild_health with
      | Some snapshot -> snapshot
      | None ->
          unavailable_health t ?previous:t.health_snapshot ~check_id:"rebuild"
            "rebuild is in progress")
  else
    let reconciliation_errors =
      Hashtbl.to_seq t.reconciliation_errors |> List.of_seq
    in
    match
      Health.collect t.conn ~pid:t.pid ~instance_id:t.instance_id ~ready:t.ready
        ~watcher_status:t.watcher_status
        ~watcher_last_event_at:t.watcher_last_event_at
        ~watcher_last_error:t.watcher_last_error ~worker_state:t.worker.state
        ~next_batch_at:t.worker.next_batch_at
        ~embedding_last_error:t.worker.last_error
        ~embedding_compatible:t.embedding_compatible
        ~unindexed_documents:(Hashtbl.length t.unindexed) ~reconciliation_errors
        ~corpus_last_error:t.corpus_last_error
        ~vault_unavailable:t.vault_unavailable
        ?rebuild_required:t.rebuild_required_reason ()
    with
    | Ok snapshot ->
        t.health_snapshot <- Some snapshot;
        Ok snapshot
    | Error message ->
      let reason = Option.value t.rebuild_required_reason ~default:message in
      let observation, observation_errors = Health.observe t.conn in
      List.iter Output.Stderr.error observation_errors;
      Ok
          (unavailable_health t ?previous:t.health_snapshot ~observation
             ~check_id:"schema" reason)

let persistence_error operation message =
  Error.make ~code:Error.Internal_error
    ~message:(Printf.sprintf "service-state %s failed: %s" operation message) ()

let load_state () =
  Result.map_error (persistence_error "load") (Service_state.load ())

let save_state state =
  Result.map_error (persistence_error "save") (Service_state.save state)

let log_persistence_error error = Output.Stderr.error error.Error.message

let save_retry_error t ~message ?retry_after_until () =
  with_jobs t (fun () ->
      let ( let* ) = Result.bind in
      let* state = load_state () in
      let* not_before =
        match t.worker.next_batch_at with
        | Some timestamp -> Ok timestamp
        | None ->
            Error
              (persistence_error "save"
                 "embedding retry requires a not-before deadline")
      in
      let retry_after_until =
        match retry_after_until with
        | None -> Output.Json.Null
        | Some _ -> Output.Json.String not_before
      in
      let retry_fields =
        [
          ("attempts_in_cycle", Output.Json.Int t.embedding_attempts);
          ("not_before", Output.Json.String not_before);
          ("retry_after_until", retry_after_until);
          ("bypass_quiet", Output.Json.Bool t.worker.bypass_quiet);
        ]
      in
      let running_error =
        {
          Service_state.code = "embedding_provider_unavailable";
          message;
          details = Output.Json.Object retry_fields;
        }
      in
      match state.sync.active with
      | Some job when job.state = Service_state.Running ->
          save_state
            {
              state with
              sync =
                { state.sync with active = Some { job with error = Some running_error } };
            }
      | _ -> (
          match state.sync.history with
          | ({ state = Service_state.Failed; error = Some prior; _ } as job)
            :: rest
            when prior.code = "embedding_provider_unavailable" -> (
              match prior.details with
              | Output.Json.Object fields -> (
                  match
                    ( List.assoc_opt "covered_chunks" fields,
                      List.assoc_opt "total_chunks" fields )
                  with
                  | Some covered, Some total ->
                      let error =
                        {
                          running_error with
                          details =
                            Output.Json.Object
                              (("covered_chunks", covered)
                              :: ("total_chunks", total) :: retry_fields);
                        }
                      in
                      save_state
                        {
                          state with
                          sync =
                            {
                              state.sync with
                              history = { job with error = Some error } :: rest;
                            };
                        }
                  | _ -> Ok ())
              | _ -> Ok ())
          | _ -> Ok ()))

let clear_retry_error t =
  with_jobs t (fun () ->
      let ( let* ) = Result.bind in
      let* state = load_state () in
      match state.sync.active with
      | Some job when job.state = Service_state.Running && Option.is_some job.error ->
          save_state
            {
              state with
              sync = { state.sync with active = Some { job with error = None } };
            }
      | _ -> (
          match state.sync.history with
          | ({ state = Service_state.Failed; error = Some prior; _ } as job)
            :: rest
            when prior.code = "embedding_provider_unavailable" -> (
              match prior.details with
              | Output.Json.Object fields -> (
                  match
                    ( List.assoc_opt "covered_chunks" fields,
                      List.assoc_opt "total_chunks" fields )
                  with
                  | Some covered, Some total ->
                      let error =
                        {
                          prior with
                          details =
                            Output.Json.Object
                              [
                                ("covered_chunks", covered);
                                ("total_chunks", total);
                              ];
                        }
                      in
                      save_state
                        {
                          state with
                          sync =
                            {
                              state.sync with
                              history = { job with error = Some error } :: rest;
                            };
                        }
                  | _ -> Ok ())
              | _ -> Ok ())
          | _ -> Ok ()))

let update_slot (state : Service_state.t) kind f =
  match kind with
  | Service_state.Sync ->
      { state with sync = f state.sync }
  | Rebuild -> { state with rebuild = f state.rebuild }

let accept_job t kind =
  with_jobs t (fun () ->
      let ( let* ) = Result.bind in
      let* state = load_state () in
      let slot =
        match kind with
        | Service_state.Sync -> state.sync
        | Rebuild -> state.rebuild
      in
      match slot.active with
      | Some job
        when job.state = Service_state.Accepted || job.state = Service_state.Running
        ->
          Ok job
      | _ ->
          let job =
            {
              Service_state.kind;
              id =
                Ids.job
                  ~kind:
                    (match kind with Sync -> "sync" | Rebuild -> "rebuild")
                  ();
              state = Service_state.Accepted;
              accepted_at = Time_util.now_unix ();
              started_at = None;
              finished_at = None;
              generation = None;
              summary = None;
              error = None;
            }
          in
          let state =
            update_slot state kind (fun slot -> { slot with active = Some job })
          in
          let* () = save_state state in
          if kind = Service_state.Sync then t.embedding_dirty <- true;
          signal_background t;
          Ok job)

let accept_sync t = accept_job t Service_state.Sync
let accept_rebuild t = accept_job t Service_state.Rebuild

let job_status t ~kind ~id =
  match load_state () with
  | Error _ as error -> error
  | Ok state -> (
      match Service_state.find_job state ~kind ~id with
      | Some job -> Ok job
      | None ->
          Error
            (Error.make ~code:Error.Not_found ~message:("unknown job id: " ^ id) ()))


type pending_change =
  | Upsert of Project.t
  | Mark_stale of string * string
  | Delete of string
  | Unindexed of string * string
  | Clear_error of string

type structural_plan = {
  authoritative : bool;
  force_generation_bump : bool;
  changes : pending_change list;
  added : int;
  updated : int;
  deleted : int;
  failed : int;
  sections : int;
  chunks : int;
  failures : (string * string) list;
  mtimes : (string * int64) list;
}

type staged_tags = {
  catalog : Tag_catalog.t;
  displays : (string * string option) list;
}

let stage_tags ?base t changes =
  let catalog =
    match base with
    | Some catalog -> Tag_catalog.copy catalog
    | None -> Tag_catalog.copy t.tag_catalog
  in
  let affected =
    List.fold_left
      (fun affected -> function
        | Upsert doc ->
            Tag_catalog.replace catalog ~path:doc.path doc.tags @ affected
        | Delete path -> Tag_catalog.remove catalog ~path @ affected
        | Mark_stale _ | Unindexed _ | Clear_error _ -> affected)
      [] changes
  in
  { catalog; displays = Tag_catalog.displays catalog affected }

let plan_structural_changes ?(ignore_existing = false) t ~force_reparse =
  let vault = Vault.make t.config.vault in
  match t.planner_runner.run (fun () -> Vault.walk vault) with
  | Error error ->
      t.vault_unavailable <- true;
      t.corpus_last_error <- Some (Vault.show_error error);
      Error (Vault.show_error error)
  | Ok (files, diagnostics) ->
      t.vault_unavailable <- false;
      List.iter
        (fun diagnostic ->
          prerr_endline ("nema: " ^ Vault.show_error diagnostic))
        diagnostics;
      match
        if ignore_existing then Ok []
        else Gate.with_read t.gate (fun () -> Indexer.read_document_hashes t.conn)
      with
      | Error error -> Error (Indexer.show_error error)
      | Ok existing ->
          let existing_tbl = Hashtbl.create (List.length existing) in
          List.iter
            (fun (path, hash, state) ->
              Hashtbl.replace existing_tbl path (hash, state))
            existing;
          let seen = Hashtbl.create (List.length files) in
          let changes = ref [] in
          let failures = ref [] in
          let added = ref 0 in
          let updated = ref 0 in
          let failed = ref 0 in
          let sections = ref 0 in
          let chunks = ref 0 in
          List.iter
            (fun (file : Vault.file) ->
              Hashtbl.replace seen file.vault_path ();
              (* Full Vault enumeration (startup, Sync, and overflow recovery)
                 always content-hashes eligible files even when mtime is unchanged
                 (rcn-hash). Watcher path manifests use [plan_paths] instead. *)
              match
                t.planner_runner.run (fun () ->
                    Vault.read_file vault ~vault_path:file.vault_path)
              with
              | Error error ->
                  incr failed;
                  let message = Vault.show_error error in
                  failures := (file.vault_path, message) :: !failures;
                  (match Hashtbl.find_opt existing_tbl file.vault_path with
                  | Some _ ->
                      changes := Mark_stale (file.vault_path, message) :: !changes
                  | None ->
                      changes := Unindexed (file.vault_path, message) :: !changes)
              | Ok source -> (
                  let content_hash =
                    t.planner_runner.run (fun () -> Ids.content_hash source)
                  in
                  let previous = Hashtbl.find_opt existing_tbl file.vault_path in
                  let unchanged =
                    match previous with
                    | Some (hash, "current") when hash = content_hash -> true
                    | _ -> false
                  in
                  if unchanged && not force_reparse then ()
                  else
                    match
                      t.planner_runner.run (fun () ->
                          Project.of_source ~path:file.vault_path ~source
                            ~embedding_config:t.embedding_config)
                    with
                    | Error cause ->
                        incr failed;
                        let message = Format.asprintf "%a" Parse_error.pp cause in
                        failures := (file.vault_path, message) :: !failures;
                        prerr_endline
                          (Printf.sprintf "nema: parse error %s: %s"
                             file.vault_path message);
                        (match previous with
                        | Some _ ->
                            changes :=
                              Mark_stale (file.vault_path, message) :: !changes
                        | None ->
                            changes :=
                              Unindexed (file.vault_path, message) :: !changes)
                    | Ok doc ->
                        changes := Upsert doc :: !changes;
                        sections := !sections + List.length doc.sections;
                        chunks := !chunks + List.length doc.search_chunks;
                        match previous with
                        | None -> incr added
                        | Some _ -> incr updated))
            files;
          Hashtbl.iter
            (fun path _ ->
              if not (Hashtbl.mem seen path) then
                changes := Delete path :: !changes)
            existing_tbl;
          let deleted =
            List.fold_left
              (fun acc change -> match change with Delete _ -> acc + 1 | _ -> acc)
              0 !changes
          in
          let mtimes =
            files
            |> List.map (fun (f : Vault.file) -> (f.vault_path, f.mtime_ms))
          in
          Ok
            {
              authoritative = true;
              force_generation_bump = false;
              changes = List.rev !changes;
              added = !added;
              updated = !updated;
              deleted;
              failed = !failed;
              sections = !sections;
              chunks = !chunks;
              failures = List.rev !failures;
              mtimes;
            }

let publish_structural_plan t (plan : structural_plan) ~(tags : staged_tags) ~now =
  match
    Indexer.publish_with_transaction t.conn (fun conn ->
        let rec apply = function
          | [] -> Ok ()
          | Upsert doc :: rest -> (
              match
                Indexer.upsert_document conn ~embedding_config:t.embedding_config
                  ~now doc
              with
              | Error error ->
                  Error (Eta_ladybug.Invalid_value (Indexer.show_error error))
              | Ok () -> apply rest)
          | Mark_stale (path, _) :: rest -> (
              match Indexer.mark_stale conn ~path with
              | Error error ->
                  Error (Eta_ladybug.Invalid_value (Indexer.show_error error))
              | Ok () -> apply rest)
          | Delete path :: rest -> (
              match Indexer.delete_document conn ~path with
              | Error error ->
                  Error (Eta_ladybug.Invalid_value (Indexer.show_error error))
              | Ok () -> apply rest)
          | Unindexed _ :: rest | Clear_error _ :: rest -> apply rest
        in
        match apply plan.changes with
        | Error _ as error -> error
        | Ok () -> (
            match Indexer.reconcile_tag_displays conn tags.displays with
            | Error error ->
                Error (Eta_ladybug.Invalid_value (Indexer.show_error error))
            | Ok () -> (
                match Indexer.resolve_all_references conn with
                | Error error ->
                    Error (Eta_ladybug.Invalid_value (Indexer.show_error error))
                | Ok () -> (
                    match Indexer.read_generation conn with
                    | Error error ->
                        Error
                          (Eta_ladybug.Invalid_value (Indexer.show_error error))
                    | Ok generation ->
                        let corpus_changed =
                          plan.force_generation_bump
                          || List.exists
                            (function
                              | Upsert _ | Mark_stale _ | Delete _ -> true
                              | Unindexed _ | Clear_error _ -> false)
                            plan.changes
                        in
                        if not corpus_changed then Ok generation
                        else
                          match
                            Indexer.bump_generation conn
                              ~from_generation:generation
                          with
                          | Error error ->
                              Error
                                (Eta_ladybug.Invalid_value
                                   (Indexer.show_error error))
                          | Ok generation -> Ok generation))))
  with
  | Error
      (Indexer.Db_error
        ({ operation = "commit/checkpoint published transaction"; cause } as
         publication_error)) ->
      let message = Indexer.show_error (Indexer.Db_error publication_error) in
      t.ready <- false;
      t.corpus_last_error <- Some message;
      Output.Stderr.error message;
      Error (Eta_ladybug.show_error cause)
  | Error (Indexer.Db_error { cause; _ }) -> Error (Eta_ladybug.show_error cause)
  | Error error -> Error (Indexer.show_error error)
  | Ok generation ->
      t.tag_catalog <- tags.catalog;
      if plan.authoritative then (
        Hashtbl.clear t.unindexed;
        Hashtbl.clear t.reconciliation_errors);
      List.iter
        (function
          | Unindexed (path, message) ->
              Hashtbl.replace t.unindexed path message;
              Hashtbl.replace t.reconciliation_errors path message
          | Mark_stale (path, message) ->
              Hashtbl.remove t.unindexed path;
              Hashtbl.replace t.reconciliation_errors path message
          | Upsert doc ->
              Hashtbl.remove t.unindexed doc.path;
              Hashtbl.remove t.reconciliation_errors doc.path
          | Delete path ->
              Hashtbl.remove t.unindexed path;
              Hashtbl.remove t.reconciliation_errors path
          | Clear_error path ->
              Hashtbl.remove t.unindexed path;
              Hashtbl.remove t.reconciliation_errors path)
        plan.changes;
      List.iter
        (fun (path, mtime) -> Hashtbl.replace t.file_mtimes path mtime)
        plan.mtimes;
      List.iter
        (function
          | Delete path | Clear_error path -> Hashtbl.remove t.file_mtimes path
          | _ -> ())
        plan.changes;
      t.corpus_last_error <-
        (Hashtbl.to_seq t.reconciliation_errors |> List.of_seq
        |> List.sort (fun (path1, _) (path2, _) -> String.compare path1 path2)
        |> function
        | [] -> None
        | (path, message) :: _ -> Some (path ^ ": " ^ message));
      if
        plan.force_generation_bump
        || List.exists
             (function
               | Upsert _ | Mark_stale _ | Delete _ -> true
               | Unindexed _ | Clear_error _ -> false)
             plan.changes
      then (
        t.embedding_dirty <- true;
        signal_background t);
      Ok
        {
          Indexer.documents_added = plan.added;
          documents_updated = plan.updated;
          documents_deleted = plan.deleted;
          documents_failed = plan.failed;
          documents_indexed = plan.added + plan.updated;
          sections_indexed = plan.sections;
          search_chunks_indexed = plan.chunks;
          generation;
          failures = plan.failures;
        }

let structural_reconcile t ~force_reparse () =
  match plan_structural_changes t ~force_reparse with
  | Error _ as error -> error
  | Ok plan ->
      let now = Time_util.now_unix () in
      let tags = stage_tags t plan.changes in
      Gate.with_write t.gate (fun () -> publish_structural_plan t plan ~tags ~now)

let report_watcher_diagnostics t watcher =
  match Watcher.take_diagnostics watcher with
  | [] -> false
  | diagnostics ->
      List.iter Output.Stderr.error diagnostics;
      t.watcher_status <- "degraded";
      t.watcher_last_error <- Some (List.hd (List.rev diagnostics));
      true

let start_watcher t =
  match t.watcher with
  | Some _ -> Ok ()
  | None -> (
      try
        let w = Watcher.start ~vault_root:t.config.vault in
        t.watcher <- Some w;
        if not (report_watcher_diagnostics t w) then (
          t.watcher_status <- "healthy";
          t.watcher_last_error <- None);
        Ok ()
      with Unix.Unix_error (_, _, message) ->
        t.watcher_status <- "degraded";
        t.watcher_last_error <- Some ("inotify unavailable: " ^ message);
        Error ("inotify unavailable: " ^ message))

let is_obsidian_path path =
  path |> String.split_on_char '/'
  |> List.exists (String.equal ".obsidian")

let mark_watch_activity t =
  t.watcher_last_event_at <-
    Some (Time_util.to_rfc3339 (Time_util.now_unix ()));
  t.watch_last_event_mono <- Some (t.now_mono ())

let schedule_watch_retry t =
  t.watch_retry_at_mono <- Some (t.now_mono () +. 1.)

let note_watch_event t (ev : Watcher.event) =
  match ev.kind with
  | Watcher.Overflow ->
      mark_watch_activity t;
      t.pending_watch_overflow <- true;
      t.watch_retry_at_mono <- None;
      t.watcher_status <- "degraded";
      t.watcher_last_error <- Some "inotify queue overflow; running authoritative rescan"
  | _ -> (
      match ev.vault_path with
      | None -> ()
      | Some path ->
          if
            not (is_obsidian_path path)
            && (path = "" || String.ends_with ~suffix:".md" path
               || not (String.contains path '.'))
          then
            let force_delete = ev.kind = Watcher.Deleted in
            Hashtbl.replace t.pending_watch_paths path force_delete;
            mark_watch_activity t)

let drain_watcher t =
  match t.watcher with
  | None -> []
  | Some w -> (
      match Watcher.poll w with
      | events ->
          ignore (report_watcher_diagnostics t w);
          List.iter (note_watch_event t) events;
          events
      | exception Unix.Unix_error (error, operation, path) ->
          let message =
            Printf.sprintf "watcher read failed: %s (%s %s)"
              (Unix.error_message error) operation path
          in
          Output.Stderr.error message;
          t.watcher_status <- "degraded";
          t.watcher_last_error <- Some message;
          Watcher.close w;
          t.watcher <- None;
          t.pending_watch_overflow <- true;
          mark_watch_activity t;
          [])

let stop_watcher t =
  match t.watcher with
  | None -> ()
  | Some watcher ->
      Watcher.close watcher;
      t.watcher <- None

let plan_paths t (paths : (string * bool) list) =
  (* Content-hash only the named vault paths; detect deletes when missing. *)
  let vault = Vault.make t.config.vault in
  match
    Gate.with_read t.gate (fun () -> Indexer.read_document_hashes t.conn)
  with
  | Error error -> Error (Indexer.show_error error)
  | Ok existing ->
      let existing_tbl = Hashtbl.create (List.length existing) in
      List.iter
        (fun (path, hash, state) ->
          Hashtbl.replace existing_tbl path (hash, state))
        existing;
      let removal_change path =
        if Hashtbl.mem existing_tbl path then Some (Delete path)
        else if
          Hashtbl.mem t.unindexed path
          || Hashtbl.mem t.reconciliation_errors path
        then Some (Clear_error path)
        else None
      in
      let now = Time_util.now_unix () in
      ignore now;
      let changes = ref [] in
      let failures = ref [] in
      let added = ref 0 in
      let updated = ref 0 in
      let failed = ref 0 in
      let sections = ref 0 in
      let chunks = ref 0 in
      let mtimes = ref [] in
      let seen = Hashtbl.create 16 in
      List.iter
        (fun (vault_path, force_delete) ->
          if Hashtbl.mem seen vault_path then ()
          else (
            Hashtbl.add seen vault_path ();
            if not (Filename.check_suffix vault_path ".md") then ()
            else if force_delete then (
              match removal_change vault_path with
              | Some change -> changes := change :: !changes
              | None -> ())
            else
              let absolute = Filename.concat t.config.vault vault_path in
              let stat =
                t.planner_runner.run (fun () ->
                    try Ok (Unix.lstat absolute)
                    with Unix.Unix_error (error, _, message) ->
                      Error (error, message))
              in
              match stat with
              | Error ((Unix.ENOENT | Unix.ENOTDIR), _) ->
                  (match removal_change vault_path with
                  | Some change -> changes := change :: !changes
                  | None -> ())
              | Error (_, message) ->
                  incr failed;
                  failures := (vault_path, message) :: !failures;
                  if Hashtbl.mem existing_tbl vault_path then
                    changes := Mark_stale (vault_path, message) :: !changes
                  else changes := Unindexed (vault_path, message) :: !changes
              | Ok st when st.Unix.st_kind <> S_REG ->
                  (match removal_change vault_path with
                  | Some change -> changes := change :: !changes
                  | None -> ())
              | Ok st -> (
                  mtimes :=
                    (vault_path, Int64.of_float (st.Unix.st_mtime *. 1000.))
                    :: !mtimes;
                  match
                    t.planner_runner.run (fun () ->
                        Vault.read_file vault ~vault_path)
                  with
                  | Error error ->
                      incr failed;
                      let message = Vault.show_error error in
                      failures := (vault_path, message) :: !failures;
                      (match Hashtbl.find_opt existing_tbl vault_path with
                      | Some _ ->
                          changes := Mark_stale (vault_path, message) :: !changes
                      | None ->
                          changes := Unindexed (vault_path, message) :: !changes)
                  | Ok source -> (
                      let content_hash =
                        t.planner_runner.run (fun () -> Ids.content_hash source)
                      in
                      let previous = Hashtbl.find_opt existing_tbl vault_path in
                      let unchanged =
                        match previous with
                        | Some (hash, "current") when hash = content_hash -> true
                        | _ -> false
                      in
                      if unchanged then ()
                      else
                        match
                          t.planner_runner.run (fun () ->
                              Project.of_source ~path:vault_path ~source
                                ~embedding_config:t.embedding_config)
                        with
                        | Error cause ->
                            incr failed;
                            let message =
                              Format.asprintf "%a" Parse_error.pp cause
                            in
                            failures := (vault_path, message) :: !failures;
                            (match previous with
                            | Some _ ->
                                changes :=
                                  Mark_stale (vault_path, message) :: !changes
                            | None ->
                                changes :=
                                  Unindexed (vault_path, message) :: !changes)
                        | Ok doc ->
                            changes := Upsert doc :: !changes;
                            sections := !sections + List.length doc.sections;
                            chunks := !chunks + List.length doc.search_chunks;
                            match previous with
                            | None -> incr added
                            | Some _ -> incr updated))))
        paths;
      let deleted =
        List.fold_left
          (fun acc c -> match c with Delete _ -> acc + 1 | _ -> acc)
          0 !changes
      in
      Ok
        {
          authoritative = false;
          force_generation_bump = false;
          changes = List.rev !changes;
          added = !added;
          updated = !updated;
          deleted;
          failed = !failed;
          sections = !sections;
          chunks = !chunks;
          failures = List.rev !failures;
          mtimes = !mtimes;
        }

let merge_running_sync_reconcile t (summary : Indexer.structural_summary) =
  with_jobs t (fun () ->
      match load_state () with
      | Error error -> log_persistence_error error
      | Ok state -> (match state.sync.active with
      | Some job when job.state = Service_state.Running ->
          let prior =
            match job.summary with
            | Some (Service_state.Sync_summary prior) -> prior
            | _ ->
                {
                  Service_state.generation = summary.generation;
                  documents_added = 0;
                  documents_updated = 0;
                  documents_deleted = 0;
                  documents_failed = 0;
                  embedded_chunks = 0;
                  total_chunks = 0;
                }
          in
          let job =
            {
              job with
              generation = Some summary.generation;
              summary =
                Some
                  (Service_state.Sync_summary
                     {
                       prior with
                       generation = summary.generation;
                       documents_added =
                         prior.documents_added + summary.documents_added;
                       documents_updated =
                         prior.documents_updated + summary.documents_updated;
                       documents_deleted =
                         prior.documents_deleted + summary.documents_deleted;
                       documents_failed =
                         prior.documents_failed + summary.documents_failed;
                     });
            }
          in
          (match save_state { state with sync = { state.sync with active = Some job } } with
          | Ok () -> ()
          | Error error -> log_persistence_error error)
      | _ -> ()))

let flush_watch_manifest t =
  (* rcn-wsta / rcn-wbuf: hold path manifests until startup reconcile commits. *)
  if t.buffering_startup_events then false
  else if t.rebuild_in_progress then false
  else if t.pending_watch_overflow then (
    Hashtbl.clear t.pending_watch_paths;
    t.watcher_status <- "degraded";
    stop_watcher t;
    match start_watcher t with
    | Error message ->
        t.watcher_last_error <- Some message;
        schedule_watch_retry t;
        false
    | Ok () ->
        t.pending_watch_overflow <- false;
        t.buffering_startup_events <- true;
        ignore (drain_watcher t);
        (match structural_reconcile t ~force_reparse:false () with
        | Error message ->
            ignore (drain_watcher t);
            t.buffering_startup_events <- false;
            t.pending_watch_overflow <- true;
            Hashtbl.clear t.pending_watch_paths;
            t.watcher_status <- "degraded";
            t.watcher_last_error <- Some message;
            schedule_watch_retry t;
            false
        | Ok summary ->
            merge_running_sync_reconcile t summary;
            ignore (drain_watcher t);
            t.buffering_startup_events <- false;
            if t.pending_watch_overflow then (
              Hashtbl.clear t.pending_watch_paths;
              t.watcher_status <- "degraded";
              t.watcher_last_error <-
                Some "inotify queue overflowed again during recovery";
              schedule_watch_retry t;
              false)
            else (
              t.watcher_status <- "healthy";
              t.watcher_last_error <- None;
              t.watch_retry_at_mono <- None;
              if Hashtbl.length t.pending_watch_paths = 0 then
                t.watch_last_event_mono <- None;
              Hashtbl.length t.pending_watch_paths = 0)))
  else if Hashtbl.length t.pending_watch_paths = 0 then true
  else
    let paths =
      Hashtbl.fold
        (fun path force_delete acc -> (path, force_delete) :: acc)
        t.pending_watch_paths []
    in
    Hashtbl.clear t.pending_watch_paths;
    t.watch_last_event_mono <- None;
    match plan_paths t paths with
    | Error message ->
        t.pending_watch_overflow <- true;
        t.watcher_status <- "degraded";
        t.watcher_last_error <- Some message;
        schedule_watch_retry t;
        false
    | Ok plan when plan.changes = [] && plan.failures = [] ->
        t.watcher_status <- "healthy";
        t.watcher_last_error <- None;
        true
    | Ok plan ->
        let now = Time_util.now_unix () in
        let tags = stage_tags t plan.changes in
        (match
           Gate.with_write t.gate (fun () ->
               publish_structural_plan t plan ~tags ~now)
         with
        | Error message ->
            t.pending_watch_overflow <- true;
            t.watcher_status <- "degraded";
            t.watcher_last_error <- Some message;
            schedule_watch_retry t;
            false
        | Ok summary ->
            merge_running_sync_reconcile t summary;
            t.watcher_status <- "healthy";
            t.watcher_last_error <- None;
            t.watch_retry_at_mono <- None;
            true)

let flush_pending_paths_if_quiet t =
  match t.watch_last_event_mono with
  | None when Hashtbl.length t.pending_watch_paths = 0 -> true
  | None -> flush_watch_manifest t
  | Some last ->
      let quiet = t.now_mono () -. last in
      if quiet >= 0.5 then flush_watch_manifest t else false

let maybe_coalesce_watch t =
  (* Overflow loses event completeness and must rescan immediately. During
     startup buffering, keep draining into the pending manifest but do not
     publish. *)
  if t.buffering_startup_events then (
    ignore (drain_watcher t);
    false)
  else if t.pending_watch_overflow then
    (match t.watch_retry_at_mono with
    | Some retry_at when retry_at > t.now_mono () -> false
    | None | Some _ -> flush_watch_manifest t)
  else (
    (match t.watcher with
    | None -> ()
    | Some _ -> ignore (drain_watcher t));
    let reconciled =
      if Hashtbl.length t.pending_watch_paths > 0 then
        flush_pending_paths_if_quiet t
      else true
    in
    if reconciled then ignore (drain_watcher t);
    reconciled
    && not t.pending_watch_overflow
    && Hashtbl.length t.pending_watch_paths = 0)

let observe_watch_event t event =
  note_watch_event t event;
  signal_background t

let close t = stop_watcher t

let rec flush_startup_watch_manifest t attempts =
  if attempts <= 0 then Error "watch events did not quiesce during startup"
  else if not (flush_watch_manifest t) then
    match t.watcher_last_error with
    | Some message when t.watcher_status = "degraded" -> Error message
    | _ -> flush_startup_watch_manifest t (attempts - 1)
  else (
    ignore (drain_watcher t);
    if
      t.pending_watch_overflow || Hashtbl.length t.pending_watch_paths > 0
    then flush_startup_watch_manifest t (attempts - 1)
    else Ok ())

let bootstrap_tag_catalog t =
  match Indexer.read_document_sources t.conn with
  | Error error -> Error (Indexer.show_error error)
  | Ok documents ->
      let catalog = Tag_catalog.empty () in
      let rec add = function
        | [] ->
            t.tag_catalog <- catalog;
            Ok ()
        | (path, source) :: rest -> (
            match Project.tags_of_source source with
            | Error cause ->
                Error
                  (Format.asprintf
                     "stored Document %s cannot rebuild tag occurrences: %a; run `nema rebuild`"
                     path Parse_error.pp cause)
            | Ok tags ->
                ignore (Tag_catalog.replace catalog ~path tags);
                add rest)
      in
      add documents

let startup_reconcile t =
  match start_watcher t with
  | Error _ as error -> error
  | Ok () ->
      t.buffering_startup_events <- true;
      (* Drain any events that arrive during startup enumeration. *)
      ignore (drain_watcher t);
      match bootstrap_tag_catalog t with
      | Error _ as error ->
          t.buffering_startup_events <- false;
          error
      | Ok () -> (
          match structural_reconcile t ~force_reparse:false () with
          | Error _ as error ->
              t.buffering_startup_events <- false;
              error
          | Ok summary ->
          (* If a Sync crashed after entering Running but before recording its
             structural result, startup reconciliation is that resumed work. *)
              merge_running_sync_reconcile t summary;
              ignore (drain_watcher t);
              t.buffering_startup_events <- false;
              (match flush_startup_watch_manifest t 16 with
              | Error _ as error -> error
              | Ok () ->
                  (* Readiness is set only after resume_pending_jobs. *)
                  t.ready <- false;
                  Ok ()))


let finish_job state kind job =
  let slot =
    match kind with
    | Service_state.Sync -> state.Service_state.sync
    | Rebuild -> state.rebuild
  in
  let rec take n = function
    | [] -> []
    | _ when n <= 0 -> []
    | x :: xs -> x :: take (n - 1) xs
  in
  let history = take 100 (job :: slot.history) in
  update_slot state kind (fun _ -> { active = None; history })

let sync_summary_of_job (job : Service_state.job) ~covered ~total ~generation =
  match job.summary with
  | Some (Service_state.Sync_summary s) ->
      Service_state.Sync_summary
        {
          s with
          embedded_chunks = covered;
          total_chunks = total;
          generation = Option.value generation ~default:s.generation;
        }
  | _ ->
      Service_state.Sync_summary
        {
          generation = Option.value generation ~default:0L;
          documents_added = 0;
          documents_updated = 0;
          documents_deleted = 0;
          documents_failed = 0;
          embedded_chunks = covered;
          total_chunks = total;
        }

let job_embedding_coverage (job : Service_state.job) =
  match job.summary with
  | Some (Service_state.Sync_summary summary) ->
      (summary.embedded_chunks, summary.total_chunks)
  | _ -> (0, 0)

let fail_running_sync_unlocked t (job : Service_state.job) ~code ~message ~covered
    ~total =
  t.worker.bypass_quiet <- false;
  let details =
    match (code, t.worker.state, t.worker.next_batch_at) with
    | Error.Embedding_provider_unavailable, Health.Backoff, Some not_before ->
        Output.Json.Object
          [
            ("covered_chunks", Output.Json.Int covered);
            ("total_chunks", Output.Json.Int total);
            ("attempts_in_cycle", Output.Json.Int t.embedding_attempts);
            ("not_before", Output.Json.String not_before);
            ("retry_after_until", Output.Json.Null);
            ("bypass_quiet", Output.Json.Bool false);
          ]
    | _ ->
        Output.Json.Object
          [
            ("covered_chunks", Output.Json.Int covered);
            ("total_chunks", Output.Json.Int total);
          ]
  in
  let finished =
    {
      job with
      state = Service_state.Failed;
      finished_at = Some (Time_util.now_unix ());
      summary =
        Some (sync_summary_of_job job ~covered ~total ~generation:job.generation);
      error =
        Some
          {
            code = Error.code_to_string code;
            message;
            details;
          };
    }
  in
  t.worker.bypass_quiet <- false;
  match load_state () with
  | Error error -> log_persistence_error error
  | Ok state ->
      let state = finish_job state Service_state.Sync finished in
      (match save_state state with
      | Ok () -> ()
      | Error error -> log_persistence_error error)

let fail_running_sync t (job : Service_state.job) ~code ~message ~covered ~total =
  with_jobs t (fun () ->
      fail_running_sync_unlocked t job ~code ~message ~covered ~total)

let fail_active_sync_embedding t ~message =
  with_jobs t (fun () ->
      match load_state () with
      | Error error -> log_persistence_error error
      | Ok state -> (match state.sync.active with
      | Some job when job.state = Service_state.Running ->
          let coverage =
            match Indexer.embedding_coverage t.conn with
            | Ok value -> Ok value
            | Error error -> Error (Indexer.show_error error)
          in
          (match coverage with
          | Ok (covered, total) ->
              fail_running_sync_unlocked t job
                ~code:Error.Embedding_provider_unavailable ~message ~covered
                ~total
          | Error coverage_error ->
              t.worker.last_error <- Some coverage_error;
              Output.Stderr.error coverage_error;
              let covered, total = job_embedding_coverage job in
              fail_running_sync_unlocked t job ~code:Error.Internal_error
                ~message:coverage_error ~covered ~total)
      | _ -> ()))

let mark_embedding_idle_or_waiting t ~now =
  match
    Indexer.queued_embedding_demand t.conn
      ~quiet_period_seconds:t.config.embedding.quiet_period_seconds ~now
  with
  | Error error ->
      let message = Indexer.show_error error in
      t.worker.last_error <- Some message;
      t.worker.state <- Health.Backoff;
      ignore (set_worker_delay t 1.);
      t.embedding_dirty <- false;
      Error message
  | Ok (eligible, waiting, next_eligible_at)
    when eligible = 0 && waiting > 0 ->
      t.worker.state <- Health.Waiting;
      (match next_eligible_at with
      | Some deadline -> set_worker_deadline t deadline
      | None -> clear_worker_deadline t);
      t.embedding_dirty <- false;
      Ok ()
  | Ok (eligible, _waiting, _) when eligible > 0 ->
      (* More eligible demand remains for a later maintenance tick. *)
      t.worker.state <- Health.Idle;
      clear_worker_deadline t;
      t.embedding_dirty <- true;
      Ok ()
  | Ok _ ->
      t.worker.state <- Health.Idle;
      clear_worker_deadline t;
      t.embedding_dirty <- false;
      let readiness =
        Gate.with_write t.gate (fun () ->
            if not t.embedding_compatible then Ok ()
            else
              match
                Indexer.verify_embedding_ready t.conn
                  ~expected_config_hash:t.embedding_config.hash
              with
              | Error verification_error -> (
                  match
                    Indexer.set_embedding_publication t.conn Indexer.Incomplete
                  with
                  | Ok () -> Error (Indexer.show_error verification_error)
                  | Error publication_error ->
                      Error
                        (Indexer.show_error verification_error ^ "; "
                       ^ Indexer.show_error publication_error))
              | Ok generation -> (
                  match
                    Indexer.set_embedding_publication t.conn
                      (Indexer.Ready generation)
                  with
                  | Ok () -> Ok ()
                  | Error error -> Error (Indexer.show_error error)))
      in
      (match readiness with
      | Ok () -> (
          match clear_retry_error t with
          | Ok () -> Ok ()
          | Error error -> Error error.Error.message)
      | Error message ->
          t.worker.last_error <- Some message;
          Error message)

let materialize_cached_embeddings t =
  Gate.with_write t.gate (fun () ->
      Indexer.materialize_cached_embeddings t.conn)

let restore_intrinsic_worker_availability t =
  match api_key (), t.http_client, t.effect_runner with
  | None, _, _ ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "OPENROUTER_API_KEY is not set"
  | _, None, _ ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "HTTP client is not configured"
  | _, _, None ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "effect runtime is not configured"
  | Some _, Some _, Some _ -> ()

let rec process_embeddings_step_raw t ~bypass_quiet =
  t.embedding_dirty <- false;
  if not t.embedding_compatible then (
    let state, error = worker_availability ~embedding_compatible:false in
    t.worker.state <- state;
    t.worker.last_error <- error;
    clear_worker_deadline t;
    Ok ())
  else
    match materialize_cached_embeddings t with
    | Error error ->
        let message = Indexer.show_error error in
        t.worker.last_error <- Some message;
        Error message
    | Ok _ ->
        let explicit_bypass = bypass_quiet || t.worker.bypass_quiet in
        let now = Time_util.now_unix () in
        (match
           Indexer.pending_embeddings t.conn
             ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
             ~bypass_quiet:explicit_bypass ~now
         with
        | Error error ->
            let message = Indexer.show_error error in
            t.worker.last_error <- Some message;
            Error message
        | Ok [] -> (
            match
              Indexer.queued_embedding_demand t.conn
                ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
                ~now
            with
            | Error error ->
                let message = Indexer.show_error error in
                t.worker.last_error <- Some message;
                Error message
            | Ok (0, 0, _) ->
                t.worker.last_error <- None;
                clear_worker_deadline t;
                t.worker.bypass_quiet <- false;
                t.embedding_attempts <- 0;
                (match clear_retry_error t with
                | Error error -> Error error.Error.message
                | Ok () -> (
                    match mark_embedding_idle_or_waiting t ~now with
                    | Error _ as error -> error
                    | Ok () ->
                        restore_intrinsic_worker_availability t;
                        Ok ()))
            | Ok _ ->
                process_embeddings_with_provider t ~bypass_quiet:explicit_bypass
                  ~now ~pending:[])
        | Ok pending ->
            process_embeddings_with_provider t ~bypass_quiet:explicit_bypass ~now
              ~pending)

and process_embeddings_with_provider t ~bypass_quiet ~now ~pending =
  match api_key (), t.http_client, t.effect_runner with
  | None, _, _ ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "OPENROUTER_API_KEY is not set";
      clear_worker_deadline t;
      t.embedding_dirty <- false;
      Ok ()
  | _, None, _ ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "HTTP client is not configured";
      clear_worker_deadline t;
      t.embedding_dirty <- false;
      Ok ()
  | _, _, None ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "effect runtime is not configured";
      clear_worker_deadline t;
      t.embedding_dirty <- false;
      Ok ()
  | Some api_key, Some http, Some { run = runner } -> (
      let in_backoff =
        match (t.worker.state, t.worker_deadline_mono) with
        | Health.Backoff, Some deadline -> deadline > t.now_mono ()
        | _ -> false
      in
      (* Sync bypasses only the embedding quiet period. Provider Retry-After and
         bounded-cycle backoff remain authoritative. *)
      if in_backoff then
        (t.worker.state <- Health.Backoff;
         t.embedding_dirty <- false;
         Ok ())
      else if pending = [] then (
        mark_embedding_idle_or_waiting t ~now)
      else
        let rec take n = function
          | [] -> []
          | _ when n <= 0 -> []
          | x :: xs -> x :: take (n - 1) xs
        in
        let batch = take 32 pending in
        let texts = List.map (fun (_, _, text) -> text) batch in
        (* embd-l7v4: capture Corpus generation before the provider call so a
           superseded generation cannot publish this prepared embedding set. *)
        let generation_at_prepare = Indexer.read_generation t.conn in
        t.worker.state <- Health.Running;
        let effect = Query_embed.embed_many ~http ~api_key t.embedding_config texts in
        match runner effect with
          | Error error ->
              let message = Query_embed.message error in
              let retry_after_s = Query_embed.retry_after_s error in
              t.embedding_attempts <- t.embedding_attempts + 1;
              t.worker.last_error <- Some message;
              Output.Stderr.error message;
              t.worker.state <- Health.Backoff;
              let delay, attempts' =
                Embedding_retry.next_delay ~attempts:t.embedding_attempts
                  ~random:t.retry_random ~retry_after_s
              in
              t.embedding_attempts <- attempts';
              let retry_deadline = set_worker_delay t delay in
              t.embedding_dirty <- false;
              let retry_after_until =
                match retry_after_s with
                | Some seconds when seconds > 0. -> Some retry_deadline
                | _ -> None
              in
              (match
                 save_retry_error t ~message ?retry_after_until ()
               with
              | Error error -> Error error.Error.message
              | Ok () ->
                  (* sync-sjvr: after a bounded non-Retry-After cycle, fail active Sync
                     while leaving queued demand for the next automatic cycle. *)
                  if attempts' = 0 then fail_active_sync_embedding t ~message;
                  Ok ())
          | Ok vectors ->
              Eio.Fiber.check ();
              let items =
                List.map2
                  (fun (id, key, _) vector -> (id, key, vector))
                  batch vectors
              in
              (match
                 Gate.with_write t.gate (fun () ->
                     Indexer.publish_with_transaction t.conn (fun conn ->
                         match
                           (generation_at_prepare, Indexer.read_generation conn)
                         with
                         | Error error, _ | _, Error error ->
                             Error
                               (Eta_ladybug.Invalid_value
                                  (Indexer.show_error error))
                         | Ok generation_at_prepare, Ok generation_now ->
                           if
                             not
                               (Indexer.generation_still_current
                                  ~generation_at_prepare:
                                    (Some generation_at_prepare)
                                  ~generation_now:(Some generation_now))
                           then Ok () (* superseded; drop the batch *)
                           else (
                             match
                               Indexer.publish_embeddings conn
                                 ~embedding_config:t.embedding_config ~items
                             with
                             | Ok () -> Ok ()
                             | Error error ->
                                 Error
                                   (Eta_ladybug.Invalid_value
                                      (Indexer.show_error error)))))
               with
              | Error error ->
                  let message = Indexer.show_error error in
                  t.worker.state <- Health.Backoff;
                  t.worker.last_error <- Some message;
                  ignore (set_worker_delay t 1.);
                  t.embedding_dirty <- false;
                  Error message
              | Ok () ->
                  t.worker.last_error <- None;
                  clear_worker_deadline t;
                  t.embedding_attempts <- 0;
                  (match clear_retry_error t with
                  | Error error -> Error error.Error.message
                  | Ok () ->
                      t.worker.state <- Health.Idle;
                      t.embedding_dirty <- true;
                      Ok ())))

let process_embeddings_step t ~bypass_quiet =
  match process_embeddings_step_raw t ~bypass_quiet with
  | Ok () -> Ok ()
  | Error message ->
      let existing_backoff =
        match (t.worker.state, t.worker_deadline_mono) with
        | Health.Backoff, Some deadline -> deadline > t.now_mono ()
        | _ -> false
      in
      t.worker.state <- Health.Backoff;
      if not existing_backoff then ignore (set_worker_delay t 1.);
      t.worker.last_error <- Some message;
      t.embedding_dirty <- false;
      Error message

let process_embeddings_once t ~bypass_quiet =
  match process_embeddings_step t ~bypass_quiet with
  | Ok () -> ()
  | Error message ->
      Output.Stderr.error message


type sync_completion =
  | Sync_completed
  | Sync_embedding_incomplete of int * int
  | Sync_embedding_incompatible of string
  | Sync_publication_failed of string * (int * int) option

let complete_sync_if_embedding_ready t (job : Service_state.job) =
  (* The embedding proof and durable terminal transition share one exclusive
     gate, so no structural generation can publish between them. *)
  Gate.with_write t.gate (fun () ->
      if not t.embedding_compatible then
        Sync_embedding_incompatible
          "embedding configuration is incompatible; run `nema rebuild`"
      else
        match Indexer.read_meta t.conn with
        | Error error -> Sync_publication_failed (Indexer.show_error error, None)
        | Ok meta
          when not
                 (String.equal meta.embedding_config_hash
                    t.embedding_config.hash) ->
            Sync_embedding_incompatible
              "embedding configuration is incompatible; run `nema rebuild`"
        | Ok _ -> (
            match Indexer.embedding_coverage t.conn with
            | Error error ->
                Sync_publication_failed (Indexer.show_error error, None)
            | Ok (covered, total) when covered <> total ->
                Sync_embedding_incomplete (covered, total)
            | Ok (covered, total) -> (
                match
                  Indexer.verify_embedding_ready t.conn
                    ~expected_config_hash:t.embedding_config.hash
                with
                | Error error ->
                    Sync_publication_failed
                      (Indexer.show_error error, Some (covered, total))
                | Ok generation -> (
                    match
                      Indexer.set_embedding_publication t.conn
                        (Indexer.Ready generation)
                    with
                    | Error error ->
                        Sync_publication_failed
                          (Indexer.show_error error, Some (covered, total))
                    | Ok () ->
                        let persisted =
                          with_jobs t (fun () ->
                              match load_state () with
                              | Error error -> Error error.Error.message
                              | Ok state -> (
                                  match state.sync.active with
                                  | Some active
                                    when active.id = job.id
                                         && active.state = Service_state.Running ->
                                      let finished =
                                        {
                                          active with
                                          state = Service_state.Completed;
                                          finished_at = Some (Time_util.now_unix ());
                                          generation = Some generation;
                                          summary =
                                            Some
                                              (sync_summary_of_job active ~covered
                                                 ~total
                                                 ~generation:(Some generation));
                                          error = None;
                                        }
                                      in
                                      t.worker.bypass_quiet <- false;
                                      let state =
                                        finish_job state Service_state.Sync finished
                                      in
                                      (match save_state state with
                                      | Ok () -> Ok ()
                                      | Error error -> Error error.Error.message)
                                  | _ ->
                                      Error
                                        "running Sync changed during embedding publication"))
                        in
                        (match persisted with
                        | Ok () -> Sync_completed
                        | Error message -> Sync_publication_failed (message, Some (covered, total)))))))

let active_running_sync id =
  match load_state () with
  | Error error ->
      log_persistence_error error;
      None
  | Ok state -> (
      match state.sync.active with
      | Some job when job.id = id && job.state = Service_state.Running -> Some job
      | _ -> None)

let continue_running_sync t (job : Service_state.job) =
  t.worker.bypass_quiet <- true;
  match process_embeddings_step t ~bypass_quiet:true with
  | Error message -> (
      match active_running_sync job.id with
      | None -> ()
      | Some active ->
          let covered, total = job_embedding_coverage active in
          fail_running_sync t active ~code:Error.Internal_error ~message ~covered
            ~total)
  | Ok () ->
      (* Embedding calls may take long enough for new filesystem events to
         arrive. Recheck and publish watcher work before proving completion. *)
      if maybe_coalesce_watch t then
        match active_running_sync job.id with
        | None -> ()
        | Some active -> (
            match complete_sync_if_embedding_ready t active with
            | Sync_completed -> ()
            | Sync_embedding_incompatible message ->
                let covered, total = job_embedding_coverage active in
                fail_running_sync t active ~code:Error.Rebuild_required ~message
                  ~covered ~total
            | Sync_publication_failed (message, coverage) ->
                let covered, total =
                  Option.value coverage
                    ~default:(job_embedding_coverage active)
                in
                fail_running_sync t active ~code:Error.Internal_error ~message
                  ~covered ~total
            | Sync_embedding_incomplete (covered, total) ->
                if t.worker.state = Health.Unavailable then
                  fail_running_sync t active
                    ~code:Error.Embedding_provider_unavailable
                    ~message:
                      (Option.value t.worker.last_error
                         ~default:"embedding provider is unavailable")
                    ~covered ~total)

let run_sync_job t (job : Service_state.job) =
  match load_state () with
  | Error error -> log_persistence_error error
  | Ok state ->
  let job =
    {
      job with
      state = Service_state.Running;
      started_at =
        (match job.started_at with
        | Some _ as started_at -> started_at
        | None -> Some (Time_util.now_unix ()));
    }
  in
  let state =
    update_slot state Service_state.Sync (fun slot -> { slot with active = Some job })
  in
  t.worker.bypass_quiet <- true;
  (match save_state state with
  | Error error ->
      t.worker.bypass_quiet <- false;
      log_persistence_error error
  | Ok () ->
  match structural_reconcile t ~force_reparse:false () with
  | Error message ->
      let job =
        {
          job with
          state = Service_state.Failed;
          finished_at = Some (Time_util.now_unix ());
          error =
            Some
              {
                code = "internal_error";
                message;
                details = Output.Json.Null;
              };
        }
      in
      (match load_state () with
      | Error error -> log_persistence_error error
      | Ok state -> (
          match save_state (finish_job state Service_state.Sync job) with
          | Ok () -> ()
          | Error error -> log_persistence_error error))
  | Ok summary ->
      let sync_summary =
        Service_state.Sync_summary
          {
            generation = summary.generation;
            documents_added = summary.documents_added;
            documents_updated = summary.documents_updated;
            documents_deleted = summary.documents_deleted;
            documents_failed = summary.documents_failed;
            embedded_chunks = 0;
            total_chunks = 0;
          }
      in
      let job =
        {
          job with
          generation = Some summary.generation;
          summary = Some sync_summary;
        }
      in
      (match load_state () with
      | Error error -> log_persistence_error error
      | Ok state ->
          let state =
            update_slot state Service_state.Sync (fun slot ->
                { slot with active = Some job })
          in
          (match save_state state with
          | Error error -> log_persistence_error error
          | Ok () ->
      match process_embeddings_step t ~bypass_quiet:true with
      | Error message -> (
          match active_running_sync job.id with
          | None -> ()
          | Some active ->
              let covered, total = job_embedding_coverage active in
              fail_running_sync t active ~code:Error.Internal_error ~message
                ~covered ~total)
      | Ok () ->
          if maybe_coalesce_watch t then
            match active_running_sync job.id with
            | None -> ()
            | Some active -> (
                match complete_sync_if_embedding_ready t active with
                | Sync_completed -> ()
                | Sync_embedding_incompatible message ->
                    let covered, total = job_embedding_coverage active in
                    fail_running_sync t active ~code:Error.Rebuild_required
                      ~message ~covered ~total
                | Sync_publication_failed (message, coverage) ->
                    let covered, total =
                      Option.value coverage
                        ~default:(job_embedding_coverage active)
                    in
                    fail_running_sync t active ~code:Error.Internal_error
                      ~message ~covered ~total
                | Sync_embedding_incomplete (covered, total) ->
                    let active =
                      {
                        active with
                        summary =
                          Some
                            (sync_summary_of_job active ~covered ~total
                               ~generation:active.generation);
                      }
                    in
                    if t.worker.state = Health.Unavailable then
                      fail_running_sync t active
                        ~code:Error.Embedding_provider_unavailable
                        ~message:
                          (Option.value t.worker.last_error
                             ~default:"embedding provider is unavailable")
                        ~covered ~total
                    else
                      (match load_state () with
                      | Error error -> log_persistence_error error
                      | Ok state ->
                          let state =
                            update_slot state Service_state.Sync (fun slot ->
                                { slot with active = Some active })
                          in
                          match save_state state with
                          | Ok () -> ()
                          | Error error -> log_persistence_error error)))))

let rebuild_schema_in_place t =
  match
    Db.rebuild_schema_in_place t.conn ~embedding_config:t.embedding_config
  with
  | Error error -> Error (Db.show_error error)
  | Ok () ->
      t.embedding_compatible <- true;
      let state, error = worker_availability ~embedding_compatible:true in
      t.worker.state <- state;
      t.worker.last_error <- error;
      Ok ()

type rebuild_outcome = Rebuild_completed | Rebuild_not_completed

let persist_rebuild_mutation_started t id =
  with_jobs t (fun () ->
      let ( let* ) = Result.bind in
      let* state = load_state () in
      match state.rebuild.active with
      | Some job when job.id = id && job.state = Service_state.Running ->
          let marked = Service_state.with_rebuild_mutation_started job in
          save_state
            {
              state with
              rebuild = { state.rebuild with active = Some marked };
            }
      | _ ->
          Error
            (persistence_error "save"
               "running Rebuild changed before database mutation"))

let persist_rebuild_required_marker t =
  match
    Db.Connection.exec t.conn
      "MATCH (m:Meta {id: 'meta'}) SET m.schema_version = 0, m.embedding_ready = false, m.embedding_generation = NULL"
  with
  | Error error ->
      Error
        ("failed to persist rebuild-required marker: "
       ^ Eta_ladybug.show_error error)
  | Ok () -> (
      match Db.checkpoint t.conn with
      | Ok () -> Ok ()
      | Error error ->
          Error
            ("failed to checkpoint rebuild-required marker: "
           ^ Db.show_error error))

let run_rebuild_job t (job : Service_state.job) =
  let resumed_may_have_mutated = Service_state.rebuild_mutation_started job in
  match load_state () with
  | Error error ->
      log_persistence_error error;
      Rebuild_not_completed
  | Ok state ->
  let job =
    {
      job with
      state = Service_state.Running;
      started_at =
        (match job.started_at with
        | Some _ as started_at -> started_at
        | None -> Some (Time_util.now_unix ()));
    }
  in
  let state =
    update_slot state Service_state.Rebuild (fun slot ->
        { slot with active = Some job })
  in
  (match save_state state with
  | Error error ->
      log_persistence_error error;
      Rebuild_not_completed
  | Ok () ->
  let mutation_began = ref false in
  let plan_and_publish () =
    (* Plan while still serving the previous generation. *)
    match
      plan_structural_changes ~ignore_existing:true t ~force_reparse:true
    with
    | Error _ as error -> error
    | Ok plan ->
        let plan =
          {
            plan with
            force_generation_bump = true;
            changes =
              plan.changes
              |> List.filter_map (function
                   | Delete _ -> None
                   | Mark_stale (path, message) ->
                       Some (Unindexed (path, message))
                   | other -> Some other);
          }
        in
        let tags = stage_tags ~base:(Tag_catalog.empty ()) t plan.changes in
        let now = Time_util.now_unix () in
        t.rebuild_health <-
          (match health t with
          | Ok snapshot ->
              Some
                (unavailable_health t ~previous:snapshot ~check_id:"rebuild"
                   "rebuild is in progress")
          | Error _ ->
              Some
                (unavailable_health t ?previous:t.health_snapshot
                   ~check_id:"rebuild" "rebuild is in progress"));
        t.rebuild_in_progress <- true;
        t.ready <- false;
        (try
           Gate.with_write t.gate (fun () ->
               (* Mutate Meta first, so the durable job phase cannot claim
                  mutation before a database mutation has actually begun. *)
               match persist_rebuild_required_marker t with
               | Error message -> Error message
               | Ok () ->
                   mutation_began := true;
                   (match persist_rebuild_mutation_started t job.id with
                   | Error error -> Error error.Error.message
                   | Ok () ->
                       match rebuild_schema_in_place t with
                       | Error _ as error -> error
                       | Ok () -> publish_structural_plan t plan ~tags ~now))
         with exn ->
           Error ("rebuild failed: " ^ Printexc.to_string exn))
  in
  let result =
    match start_watcher t with
    | Error _ as error -> error
    | Ok () -> plan_and_publish ()
  in
  t.rebuild_in_progress <- false;
  t.rebuild_health <- None;
  let invalidate_after_mutation message =
    t.ready <- false;
    t.rebuild_required_reason <-
      Some
        (message
       ^ "; partial rebuild left the database inaccessible — run `nema rebuild`");
    match persist_rebuild_required_marker t with
    | Ok () -> true
    | Error marker_error ->
        Output.Stderr.error marker_error;
        false
  in
  match result with
  | Error message ->
      t.ready <- false;
      let recovery_marker_persisted =
        if !mutation_began || resumed_may_have_mutated then
          (* Only a durable mutation marker proves that an earlier process reached
             the point where the database may have become partial. *)
          invalidate_after_mutation message
        else true
      in
      if not recovery_marker_persisted then Rebuild_not_completed
      else (
      let job =
        {
          job with
          state = Service_state.Failed;
          finished_at = Some (Time_util.now_unix ());
          error =
            Some
              {
                code = "internal_error";
                message;
                details = Output.Json.Null;
              };
        }
      in
      (match load_state () with
      | Error error -> log_persistence_error error
      | Ok state -> (
          match save_state (finish_job state Service_state.Rebuild job) with
          | Ok () -> ()
          | Error error -> log_persistence_error error));
      Rebuild_not_completed)
  | Ok summary ->
      t.rebuild_required_reason <- None;
      t.ready <- true;
      (match
         Indexer.pending_embeddings t.conn
           ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
           ~bypass_quiet:true ~now:(Time_util.now_unix ())
       with
      | Error error ->
          let message = Indexer.show_error error in
          let recovery_marker_persisted = invalidate_after_mutation message in
          t.corpus_last_error <- Some message;
          if not recovery_marker_persisted then Rebuild_not_completed
          else (
          let job =
            {
              job with
              state = Service_state.Failed;
              finished_at = Some (Time_util.now_unix ());
              generation = Some summary.generation;
              error =
                Some
                  {
                    code = "internal_error";
                    message;
                    details = Output.Json.Null;
                  };
            }
          in
          (match load_state () with
          | Error error -> log_persistence_error error
          | Ok state -> (
              match save_state (finish_job state Service_state.Rebuild job) with
              | Ok () -> ()
              | Error error -> log_persistence_error error));
          Rebuild_not_completed)
      | Ok items ->
          let job =
            {
              job with
              state = Service_state.Completed;
              finished_at = Some (Time_util.now_unix ());
              generation = Some summary.generation;
              summary =
                Some
                  (Service_state.Rebuild_summary
                     {
                       generation = summary.generation;
                       documents_indexed = summary.documents_indexed;
                       documents_failed = summary.documents_failed;
                       sections_indexed = summary.sections_indexed;
                       search_chunks_indexed = summary.search_chunks_indexed;
                       embedding_queue_size = List.length items;
                     });
              error = None;
            }
          in
          (match load_state () with
          | Error error ->
              log_persistence_error error;
              Rebuild_not_completed
          | Ok state -> (
              match save_state (finish_job state Service_state.Rebuild job) with
              | Ok () -> Rebuild_completed
              | Error error ->
                  t.ready <- false;
                  log_persistence_error error;
                  Rebuild_not_completed))))


let run_maintenance_once t =
  let selected =
    with_jobs t (fun () -> Result.map Service_state.next_job (load_state ()))
  in
  match selected with
  | Error error -> log_persistence_error error
  | Ok None -> ignore (maybe_coalesce_watch t)
  | Ok (Some (Service_state.Sync, job)) -> (
      match job.state with
      | Service_state.Accepted -> run_sync_job t job
      | Running ->
          (* A long-running Sync must not starve watcher reconciliation. Any
             newly published generation becomes part of its embedding demand. *)
          if maybe_coalesce_watch t then continue_running_sync t job
      | Completed | Failed -> ignore (maybe_coalesce_watch t))
  | Ok (Some (Rebuild, job)) -> (
      match job.state with
      | Accepted | Running -> ignore (run_rebuild_job t job)
      | Completed | Failed -> ignore (maybe_coalesce_watch t))

let interrupt t = Db.Connection.interrupt t.conn

let next_job t =
  match load_state () with
  | Ok state -> Service_state.next_job state
  | Error error -> failwith error.Error.message

let worker_deadline t ~now_mono =
  if t.embedding_dirty then Some now_mono
  else t.worker_deadline_mono

let watcher_deadline t ~now_mono =
  if t.pending_watch_overflow then
    Some (Option.value t.watch_retry_at_mono ~default:now_mono)
  else if Hashtbl.length t.pending_watch_paths = 0 then None
  else
    Some
      (match t.watch_last_event_mono with
      | None -> now_mono
      | Some last_event -> last_event +. 0.5)

let job_deadline t ~now_mono =
  match next_job t with
  | None -> None
  | Some (_, { Service_state.state = Accepted; _ }) -> Some now_mono
  | Some (Service_state.Sync, { state = Running; _ }) -> (
      match watcher_deadline t ~now_mono with
      | Some _ as deadline -> deadline
      | None -> (
          match worker_deadline t ~now_mono with
          | Some _ as deadline -> deadline
          | None ->
              failwith
                "running Sync has neither watcher work, embedding work, nor a deadline"))
  | Some (Rebuild, { state = Running; _ }) ->
      failwith "running Rebuild returned without completing"
  | Some (_, { state = Completed | Failed; _ }) -> None

let earliest_deadline deadlines =
  List.fold_left
    (fun earliest -> function
      | None -> earliest
      | Some deadline ->
          Some
            (match earliest with
            | None -> deadline
            | Some current -> min current deadline))
    None deadlines

let due now = function Some deadline -> deadline <= now | None -> false

let observe_work t ~name attrs f = t.work_observer.run ~name ~attrs f

let run_due_background_work t ~initial =
  let now_mono = t.now_mono () in
  let watch_due = due now_mono (watcher_deadline t ~now_mono) in
  let job_due = initial || due now_mono (job_deadline t ~now_mono) in
  let embedding_due = due now_mono (worker_deadline t ~now_mono) in
  let did_work = ref false in
  if watch_due then (
    did_work := true;
    ignore
      (observe_work t ~name:"nema.maintenance.watcher"
         [
           ( "pending_paths",
             string_of_int (Hashtbl.length t.pending_watch_paths) );
           ("overflow", string_of_bool t.pending_watch_overflow);
           ("status", t.watcher_status);
         ]
         (fun () ->
           maybe_coalesce_watch t)));
  if job_due then (
    did_work := true;
    let selected = next_job t in
    let attrs =
      match selected with
      | None -> [ ("initial", string_of_bool initial) ]
      | Some (kind, job) ->
          [
            ( "kind",
              match kind with Service_state.Sync -> "sync" | Rebuild -> "rebuild" );
            ("job_id", job.id);
            ( "state",
              match job.state with
              | Service_state.Accepted -> "accepted"
              | Running -> "running"
              | Completed -> "completed"
              | Failed -> "failed" );
            ( "generation",
              Option.fold ~none:"none" ~some:Int64.to_string job.generation );
          ]
    in
    observe_work t ~name:"nema.maintenance.job" attrs (fun () ->
        run_maintenance_once t);
    (match (selected, next_job t) with
    | ( Some (_, { Service_state.id = before_id; state = Accepted; _ }),
        Some (_, { id = after_id; state = Accepted; _ }) )
      when String.equal before_id after_id ->
        failwith ("accepted maintenance job did not start: " ^ before_id)
    | _ -> ()));
  let no_job = Option.is_none (next_job t) in
  if no_job && (embedding_due || t.embedding_dirty) then (
    did_work := true;
    match
      observe_work t ~name:"nema.maintenance.embeddings"
        [
          ("attempts", string_of_int t.embedding_attempts);
          ("worker_state", Health.worker_state_to_string t.worker.state);
          ("dirty", string_of_bool t.embedding_dirty);
        ]
        (fun () ->
          process_embeddings_step t ~bypass_quiet:false)
    with
    | Ok () ->
        ()
    | Error message ->
        Output.Stderr.error message);
  !did_work

type background_wake = Stop | Signal | Watcher | Deadline

let wait_for_background_wake t ~mono_clock ~stop ~observed_generation ~deadline =
  let wait_signal () =
    Eio.Condition.loop_no_mutex t.wake (fun () ->
        if t.wake_generation <> observed_generation then Some Signal else None)
  in
  let wait_watcher () =
    match t.watcher with
    | None -> Eio.Fiber.await_cancel ()
    | Some watcher ->
        Eio_unix.await_readable (Watcher.fd watcher);
        Watcher
  in
  let wait_deadline () =
    match deadline with
    | None -> Eio.Fiber.await_cancel ()
    | Some deadline ->
        Eio.Time.Mono.sleep mono_clock (max 0. (deadline -. t.now_mono ()));
        Deadline
  in
  Eio.Fiber.first
    (fun () ->
      Eio.Promise.await stop;
      Stop)
    (fun () ->
      Eio.Fiber.first wait_signal (fun () ->
          Eio.Fiber.first wait_watcher wait_deadline))

let run_background t ~mono_clock ~stop =
  set_monotonic_clock t mono_clock;
  let rec loop ~initial =
    if Eio.Promise.is_resolved stop then ()
    else
      let observed_generation = t.wake_generation in
      let did_work = run_due_background_work t ~initial in
      if Eio.Promise.is_resolved stop then ()
      else if did_work then (
        Eio.Fiber.yield ();
        loop ~initial:false)
      else
        let now_mono = t.now_mono () in
        let no_job = Option.is_none (next_job t) in
        let deadline =
          earliest_deadline
            [
              watcher_deadline t ~now_mono;
              job_deadline t ~now_mono;
              (if no_job then worker_deadline t ~now_mono else None);
            ]
        in
        match
          wait_for_background_wake t ~mono_clock ~stop ~observed_generation
            ~deadline
        with
        | Stop -> ()
        | Signal | Deadline -> loop ~initial:false
        | Watcher ->
            ignore
              (observe_work t ~name:"nema.maintenance.inotify" [] (fun () ->
                   drain_watcher t));
            loop ~initial:false
  in
  try loop ~initial:true
  with exn -> if Eio.Promise.is_resolved stop then () else raise exn


let rebuild_blocks_queries t = t.rebuild_in_progress

let guard_query t =
  if rebuild_blocks_queries t then
    Error
      (Error.make ~code:Error.Rebuild_in_progress
         ~message:"rebuild is in progress" ())
  else if (not t.ready) || t.vault_unavailable then
    Error
      (Error.make ~code:Error.Service_unavailable
         ~message:"service is not ready" ())
  else
    match t.rebuild_required_reason with
    | Some message ->
        Error (Error.make ~code:Error.Rebuild_required ~message ())
    | None -> Ok ()

let with_query_read_result t f =
  match guard_query t with
  | Error _ as error -> error
  | Ok () ->
      Gate.with_read t.gate (fun () ->
          match guard_query t with Error _ as error -> error | Ok () -> f ())

let with_query_read_response t f =
  match guard_query t with
  | Error error -> error_response error
  | Ok () ->
      Gate.with_read t.gate (fun () ->
          match guard_query t with
          | Error error -> error_response error
          | Ok () -> f ())

let embedding_snapshot t =
  let ( let* ) = Result.bind in
  let* covered, total = Indexer.embedding_coverage t.conn in
  let* meta = Indexer.read_meta t.conn in
  let embedding_ready =
    match meta.embedding with
    | Indexer.Ready generation ->
        Int64.equal generation meta.corpus_generation
    | Incomplete -> false
  in
  Ok (covered, total, embedding_ready, t.embedding_compatible)

let search_embedding_snapshot t ~needs_vector =
  if not needs_vector || not t.embedding_compatible then
    Ok (0, 0, false, t.embedding_compatible)
  else
    match embedding_snapshot t with
    | Ok snapshot -> Ok snapshot
    | Error error ->
        let message = Indexer.show_error error in
        t.worker.last_error <- Some message;
        Output.Stderr.error message;
        Error (Error.make ~code:Error.Internal_error ~message ())

let search_handler t mode body =
  match body with
  | Error error -> error_response error
  | Ok body -> (
      match require_string_field body "query" with
      | Error error -> error_response error
      | Ok query -> (
          match optional_positive_int body "top" ~default:20 with
          | Error error -> error_response error
          | Ok top -> (
              let filter =
                match json_field "filter" body with
                | None -> Ok None
                | Some value -> Filter.parse (Some value)
              in
              let candidate_error =
                match Search.candidate_depth ~top ~eligible:0 with
                | Ok _ -> None
                | Error (Search.Api error) -> Some error
                | Error error ->
                    Some
                      (Error.make ~code:Error.Invalid_request
                         ~message:(Search.show_error error) ())
              in
              match (candidate_error, filter) with
              | Some error, _ -> error_response error
              | None, Error message ->
                  error_response
                    (Error.make ~code:Error.Invalid_request ~message ())
              | None, Ok filter -> (
                  let needs_vector =
                    match mode with
                    | Search.Bm25 -> false
                    | Search.Vector | Search.Hybrid -> true
                  in
                  match
                    with_query_read_result t (fun () ->
                        search_embedding_snapshot t ~needs_vector)
                  with
                  | Error error -> error_response error
                  | Ok
                      ( covered,
                        total,
                        embedding_ready,
                        embedding_compatible ) ->
                      let has_key = Option.is_some (api_key ()) in
                      if needs_vector && not embedding_compatible then
                        error_response
                          (Error.make ~code:Error.Rebuild_required
                             ~message:
                               "embedding configuration is incompatible with indexed vectors; run `nema rebuild`"
                             ())
                      else if needs_vector && not has_key then
                        error_response
                          (Error.make ~code:Error.Embedding_provider_unavailable
                             ~message:"embedding provider is unavailable"
                             ~details:
                               (Output.Json.Object
                                  [
                                    ("covered_chunks", Output.Json.Int covered);
                                    ("total_chunks", Output.Json.Int total);
                                  ])
                             ())
                      else if
                        needs_vector
                        && ((not embedding_ready) || covered <> total)
                      then
                        let details =
                          Output.Json.Object
                            ([
                               ("covered_chunks", Output.Json.Int covered);
                               ("total_chunks", Output.Json.Int total);
                               ( "worker_state",
                                 Output.Json.String
                                   (Health.worker_state_to_string
                                      t.worker.state) );
                             ]
                            @
                            match t.worker.next_batch_at with
                            | None -> []
                            | Some value ->
                                [ ("next_batch_at", Output.Json.String value) ])
                        in
                        error_response
                          (Error.make ~code:Error.Embedding_incomplete
                             ~message:"embedding coverage is incomplete"
                             ~details
                             ())
                      else
                        let query_vec, provider_available =
                          match mode with
                          | Search.Bm25 -> (None, true)
                          | Search.Vector | Search.Hybrid -> (
                              match api_key (), t.http_client, t.effect_runner with
                              | Some api_key, Some http, Some { run } -> (
                                  let effect =
                                    Query_embed.embed ~http ~api_key
                                      t.embedding_config query
                                  in
                                  match run effect with
                                  | Ok vector -> (Some vector, true)
                                  | Error _ -> (None, false))
                              | _ -> (None, false))
                        in
                        (* srch-pvpo: the provider call occurs outside the gate.
                           Re-read all state under one read lease immediately
                           before retrieval so a newly published generation cannot
                           reuse the old generation's readiness snapshot. *)
                        with_query_read_response t (fun () ->
                                match
                                  search_embedding_snapshot t ~needs_vector
                                with
                                | Error error -> error_response error
                                | Ok
                                    ( covered,
                                      total,
                                      embedding_ready,
                                      embedding_compatible ) ->
                                match
                                  Search.search t.conn ~mode ~query ~top ~filter
                                    ~query_vec ~embedding_ready
                                    ~embedding_compatible ~provider_available
                                    ~covered ~total
                                    ~worker_state:
                                      (Health.worker_state_to_string
                                         t.worker.state)
                                    ~next_batch_at:t.worker.next_batch_at
                                with
                                | Error (Search.Api error) -> error_response error
                                | Error error ->
                                    error_response
                                      (Error.make ~code:Error.Internal_error
                                         ~message:(Search.show_error error)
                                         ())
                                | Ok hits ->
                                    json_response
                                      (Output.Json.List
                                         (List.map Search.hit_to_json hits)))))))

let job_state_string = function
  | Service_state.Accepted -> "accepted"
  | Service_state.Running -> "running"
  | Service_state.Completed -> "completed"
  | Service_state.Failed -> "failed"

let accept_job_response ~kind (job : Service_state.job) =
  json_response ~status:202
    (Output.Json.Object
       [
         ("kind", Output.Json.String kind);
         ("id", Output.Json.String job.id);
         ("state", Output.Json.String (job_state_string job.state));
       ])

let with_json_body request ~allowed f =
  parse_json_body request
  |> Eta.Effect.map (fun body ->
         f (Result.bind body (validate_object_members ~allowed)))

let run_cypher t ~cypher ~params =
  match t.effect_runner with
  | None ->
      error_response
        (Error.make ~code:Error.Service_unavailable
           ~message:"effect runtime is not configured" ())
  | Some { run_cypher; _ } ->
      with_query_read_response t (fun () ->
          match run_cypher (Cypher.query t.conn ~cypher ~params) with
          | Error (Cypher.Api error) -> error_response error
          | Error error ->
              error_response
                (Error.make ~code:Error.Internal_error
                   ~message:(Cypher.show_error error) ())
          | Ok rows -> json_response (Output.Json.List rows))

let handler t request =
  let method_ = String.uppercase_ascii request.Eta_http.Server.Request.method_ in
  let path = request.path in
  let respond x = Eta.Effect.pure x in
  match (method_, path) with
  | "GET", "/health" ->
      respond
        (match
           if t.rebuild_in_progress then health t
           else Gate.with_read t.gate (fun () -> health t)
         with
        | Error message ->
            json_response
              (Health.to_json
                 (unavailable_health t ?previous:t.health_snapshot
                    ~check_id:"schema" message))
        | Ok h -> json_response (Health.to_json h))
  | "POST", "/search" ->
      with_json_body request ~allowed:[ "query"; "top"; "filter" ] (fun body ->
          search_handler t Search.Bm25 body)
  | "POST", "/vsearch" ->
      with_json_body request ~allowed:[ "query"; "top"; "filter" ] (fun body ->
          search_handler t Search.Vector body)
  | "POST", "/query" ->
      with_json_body request ~allowed:[ "query"; "top"; "filter" ] (fun body ->
          search_handler t Search.Hybrid body)
  | "POST", "/sync" ->
      with_json_body request ~allowed:[] (function
        | Error e -> error_response e
        | Ok body -> (
            match require_empty_object body with
            | Error e -> error_response e
            | Ok () -> (
                match accept_sync t with
                | Error e -> error_response e
                | Ok job -> accept_job_response ~kind:"sync" job)))
  | "POST", "/rebuild" ->
      with_json_body request ~allowed:[] (function
        | Error e -> error_response e
        | Ok body -> (
            match require_empty_object body with
            | Error e -> error_response e
            | Ok () -> (
                match accept_rebuild t with
                | Error e -> error_response e
                | Ok job -> accept_job_response ~kind:"rebuild" job)))
  | "GET", path when String.starts_with ~prefix:"/sync/" path ->
      let id = String.sub path 6 (String.length path - 6) in
      respond
        (match job_status t ~kind:Service_state.Sync ~id with
        | Error e -> error_response e
        | Ok job -> json_response (Service_state.job_to_json job))
  | "GET", path when String.starts_with ~prefix:"/rebuild/" path ->
      let id = String.sub path 9 (String.length path - 9) in
      respond
        (match job_status t ~kind:Service_state.Rebuild ~id with
        | Error e -> error_response e
        | Ok job -> json_response (Service_state.job_to_json job))
  | "POST", "/note/show" ->
      with_json_body request ~allowed:[ "ref" ] (function
        | Error e -> error_response e
        | Ok body -> (
            match require_string_field body "ref" with
            | Error e -> error_response e
            | Ok ref_ -> (
                match Note.validate_ref ref_ with
                | Error e -> error_response e
                | Ok () -> (
                    match guard_query t with
                    | Error e -> error_response e
                    | Ok () ->
                        with_query_read_response t (fun () ->
                            match Note.show t.conn ~ref:ref_ with
                            | Error (Note.Api e) -> error_response e
                            | Error e -> note_internal_error_response t e
                            | Ok record ->
                                json_response (Note.show_to_json record))))))
  | "POST", "/cypher" ->
      with_json_body request ~allowed:[ "query"; "params" ] (function
        | Error e -> error_response e
        | Ok body -> (
            match require_string_field body "query" with
            | Error e -> error_response e
            | Ok cypher -> (
                match cypher_params body with
                | Error e -> error_response e
                | Ok params -> (
                    match guard_query t with
                    | Error e -> error_response e
                    | Ok () -> run_cypher t ~cypher ~params))))
  | "POST", "/graph/links"
  | "POST", "/graph/backlinks"
  | "POST", "/graph/neighborhood" ->
      let op = path in
      with_json_body request
        ~allowed:
          (if String.equal op "/graph/neighborhood" then [ "ref"; "depth" ]
           else [ "ref" ])
        (function
        | Error e -> error_response e
        | Ok body -> (
            match require_string_field body "ref" with
            | Error e -> error_response e
            | Ok ref_ -> (
                match Note.validate_ref ref_ with
                | Error e -> error_response e
                | Ok () ->
                    let depth =
                      if String.equal op "/graph/neighborhood" then
                        optional_positive_int body "depth" ~default:1
                      else Ok 1
                    in
                    (match depth with
                    | Error e -> error_response e
                    | Ok depth -> (
                        match guard_query t with
                        | Error e -> error_response e
                        | Ok () ->
                            with_query_read_response t (fun () ->
                                match Note.show t.conn ~ref:ref_ with
                                | Error (Note.Api e) -> error_response e
                                | Error e -> note_internal_error_response t e
                                | Ok record -> (
                                    let result =
                                      match op with
                                      | "/graph/links" ->
                                          Graph_query.links t.conn
                                            ~document_path:record.path
                                      | "/graph/backlinks" ->
                                          Graph_query.backlinks t.conn
                                            ~document_path:record.path
                                      | _ ->
                                          Graph_query.neighborhood t.conn
                                            ~document_path:record.path ~depth
                                    in
                                    match result with
                                    | Error (Graph_query.Api e) -> error_response e
                                    | Error e ->
                                        error_response
                                          (Error.make ~code:Error.Internal_error
                                             ~message:(Graph_query.show_error e) ())
                                    | Ok rows ->
                                        json_response (Output.Json.List rows))))))))
  | "POST", "/graph/tagged" ->
      with_json_body request ~allowed:[ "tag" ] (function
        | Error e -> error_response e
        | Ok body -> (
            match require_string_field body "tag" with
            | Error e -> error_response e
            | Ok tag -> (
                match Graph_query.validate_tag tag with
                | Error e -> error_response e
                | Ok () -> (
                    match guard_query t with
                    | Error e -> error_response e
                    | Ok () ->
                        with_query_read_response t (fun () ->
                            match Graph_query.tagged t.conn ~tag with
                            | Error (Graph_query.Api e) -> error_response e
                            | Error e ->
                                error_response
                                  (Error.make ~code:Error.Internal_error
                                     ~message:(Graph_query.show_error e) ())
                            | Ok rows ->
                                json_response (Output.Json.List rows))))))
  | "POST", "/graph/orphans" ->
      with_json_body request ~allowed:[] (function
        | Error e -> error_response e
        | Ok body -> (
            match require_empty_object body with
            | Error e -> error_response e
            | Ok () -> (
                match guard_query t with
                | Error e -> error_response e
                | Ok () ->
                    with_query_read_response t (fun () ->
                        match Graph_query.orphans t.conn with
                        | Error (Graph_query.Api e) -> error_response e
                        | Error e ->
                            error_response
                              (Error.make ~code:Error.Internal_error
                                 ~message:(Graph_query.show_error e) ())
                        | Ok rows -> json_response (Output.Json.List rows)))))
  | _ ->
      respond
        (error_response
           (Error.make ~code:Error.Not_found ~message:"route not found" ()))

let set_ready_after_startup_resume t =
  if
    (not t.rebuild_in_progress)
    && Option.is_none t.rebuild_required_reason
    && not t.vault_unavailable
  then t.ready <- true

let resume_pending_jobs t =
  match load_state () with
  | Error error -> log_persistence_error error
  | Ok state ->
      match Service_state.next_job state with
      | None -> set_ready_after_startup_resume t
      | Some (Service_state.Sync, job) -> (
          match job.state with
          | Service_state.Accepted ->
              (* jobs-rsm1 / sync-rsm1: accepted Sync resumes under the same id with
                 full structural+embed work after startup reconciliation. *)
              run_sync_job t job;
              set_ready_after_startup_resume t
          | Running ->
              continue_running_sync t job;
              set_ready_after_startup_resume t
          | Completed | Failed -> set_ready_after_startup_resume t)
      | Some (Rebuild, job) -> (
          match job.state with
          | Accepted | Running -> (
              match run_rebuild_job t job with
              | Rebuild_completed -> set_ready_after_startup_resume t
              | Rebuild_not_completed -> ())
          | Completed | Failed -> ())

let resume_pending_rebuild t =
  match load_state () with
  | Error error -> log_persistence_error error
  | Ok state -> (
      match Service_state.next_job state with
      | Some (Service_state.Rebuild, _) -> resume_pending_jobs t
      | None | Some (Sync, _) -> set_ready_after_startup_resume t)


let set_ready t value = t.ready <- value
