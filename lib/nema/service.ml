type startup_state = Service_state.t

module Job = struct
  type t = Service_state.job
  type kind = Service_state.job_kind = Sync | Rebuild
  type state = Service_state.job_state = Accepted | Running | Completed | Failed

  let id = Service_state.id
  let state = Service_state.state
  let to_json = Service_state.job_to_json
end

type effect_runner = {
  run : 'a. ('a, Query_embed.error) Eta.Effect.t -> ('a, Query_embed.error) result;
  run_io : 'a 'error. ('a, 'error) Eta.Effect.t -> ('a, 'error) result;
}

type planner_runner = { run : 'a. (unit -> 'a) -> 'a }

type embedding_provider =
  | Provider_unavailable of string
  | Openrouter of {
      api_key : Eta_ai.api_key;
      http : Eta_http.Client.t;
    }

type runtime = {
  effects : effect_runner;
  planner : planner_runner;
  now_mono : unit -> float;
  embedding_provider : embedding_provider;
}

type recovery_phase = Recover_starting | Recover_serving

type unavailability =
  | Vault_unavailable of {
      message : string;
      recover_to : recovery_phase;
    }
  | Rebuild_required of string
  | Corpus_unavailable of string

type availability =
  | Starting
  | Serving
  | Rebuilding
  | Unavailable of unavailability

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
  mutable availability : availability;
  mutable rebuild_health : Health.t option;
  mutable health_snapshot : Health.t option;
  unindexed : (string, string) Hashtbl.t;
  reconciliation_errors : (string, string) Hashtbl.t;
  mutable corpus_last_error : string option;
  mutable watcher_status : Health.watcher_status;
  mutable watcher_last_event_at : string option;
  mutable watcher_last_error : string option;
  worker : Embedding_worker.t;
  runtime : runtime;
  work_observer : work_observer;
  gate : Gate.t;
  jobs : Job_store.t;
  wake : Eio.Condition.t;
  mutable wake_generation : int;
  file_mtimes : (string, int64) Hashtbl.t;
  mutable watcher : Watcher.t option;
  pending_watch_paths : (string, bool) Hashtbl.t;
  mutable pending_watch_overflow : bool;
  mutable watch_last_event_mono : float option;
  mutable watch_retry_at_mono : float option;
  mutable buffering_startup_events : bool;
  mutable tag_catalog : Tag_catalog.t;
  mutable resolve_index : (Resolve.index, string) result;
}

let worker_availability ~embedding_compatible ~embedding_provider =
  if not embedding_compatible then
    ( Health.Unavailable,
      Some
        "embedding configuration is incompatible with the active vector index; run `nema rebuild`" )
  else
    match embedding_provider with
    | Provider_unavailable message -> (Health.Unavailable, Some message)
    | Openrouter _ -> (Health.Idle, None)

let retry_of_state (state : Service_state.t) =
  match state.sync.active with
  | Some job when Service_state.state job = Service_state.Running ->
      Service_state.sync_retry job
  | _ -> (
      match state.sync.history with
      | job :: _ when Service_state.state job = Failed ->
          Service_state.sync_retry job
      | [] | _ :: _ -> None)

let create ~config ~conn ~embedding_compatible ~persisted_state ?rebuild_required
    ~instance_id ~base_url ~runtime ~work_observer () =
  let worker_state, worker_error =
    worker_availability ~embedding_compatible
      ~embedding_provider:runtime.embedding_provider
  in
  let persisted_retry = retry_of_state persisted_state in
  let now = Time_util.now_unix () in
  let worker_state, next_batch_at, worker_error, bypass_quiet, attempts =
    match (worker_state, persisted_retry) with
    | Health.Unavailable, _ ->
        (worker_state, None, worker_error, false, 0)
    | _, Some retry when retry.not_before > now ->
        ( Health.Backoff,
          Some retry.not_before,
          Some retry.message,
          retry.bypass_quiet,
          retry.attempts_in_cycle )
    | _, Some retry when retry.attempts_in_cycle > 0 ->
        ( worker_state,
          None,
          Some retry.message,
          retry.bypass_quiet,
          retry.attempts_in_cycle )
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
    availability =
      (match rebuild_required with
      | None -> Starting
      | Some message -> Unavailable (Rebuild_required message));
    rebuild_health = None;
    health_snapshot = None;
    unindexed = Hashtbl.create 16;
    reconciliation_errors = Hashtbl.create 16;
    corpus_last_error = None;
    watcher_status = Health.Watcher_healthy;
    watcher_last_event_at = None;
    watcher_last_error = None;
    worker =
      Embedding_worker.create ~state:worker_state ~next_batch_at
        ~last_error:worker_error ~bypass_quiet ~attempts ~dirty:true
        ~deadline_mono:
          (Option.map
             (fun deadline ->
               runtime.now_mono () +. max 0. (deadline -. Time_util.now_unix ()))
             next_batch_at)
        ~random:(Eta.Capabilities.random_default ());
    runtime;
    work_observer;
    gate = Gate.create ();
    jobs = Job_store.create ();
    wake = Eio.Condition.create ();
    wake_generation = 0;
    file_mtimes = Hashtbl.create 256;
    watcher = None;
    pending_watch_paths = Hashtbl.create 64;
    pending_watch_overflow = false;
    watch_last_event_mono = None;
    watch_retry_at_mono = None;
    buffering_startup_events = false;
    tag_catalog = Tag_catalog.empty ();
    resolve_index =
      Result.map_error Corpus_store.show_error (Corpus_store.load_resolve_index conn);
  }

let ready t = match t.availability with Serving -> true | _ -> false

let rebuilding t =
  match t.availability with Rebuilding -> true | _ -> false

let rebuild_required_reason t =
  match t.availability with
  | Unavailable (Rebuild_required message) -> Some message
  | Starting | Serving | Rebuilding
  | Unavailable (Vault_unavailable _ | Corpus_unavailable _) -> None

let vault_is_unavailable t =
  match t.availability with
  | Unavailable (Vault_unavailable _) -> true
  | Starting | Serving | Rebuilding
  | Unavailable (Rebuild_required _ | Corpus_unavailable _) -> false

let mark_vault_unavailable t message =
  let recover_to =
    match t.availability with
    | Serving -> Recover_serving
    | Unavailable (Vault_unavailable { recover_to; _ }) -> recover_to
    | Starting | Rebuilding
    | Unavailable (Rebuild_required _ | Corpus_unavailable _) -> Recover_starting
  in
  t.availability <- Unavailable (Vault_unavailable { message; recover_to })

let clear_vault_unavailable t =
  match t.availability with
  | Unavailable (Vault_unavailable { recover_to = Recover_serving; _ }) ->
      t.availability <- Serving
  | Unavailable (Vault_unavailable { recover_to = Recover_starting; _ }) ->
      t.availability <- Starting
  | Starting | Serving | Rebuilding
  | Unavailable (Rebuild_required _ | Corpus_unavailable _) -> ()

let mark_corpus_unavailable t message =
  match t.availability with
  | Unavailable (Vault_unavailable _ | Rebuild_required _) -> ()
  | Starting | Serving | Rebuilding | Unavailable (Corpus_unavailable _) ->
      t.availability <- Unavailable (Corpus_unavailable message)

let instance_id t = t.instance_id
let base_url t = t.base_url
let pid t = t.pid
let new_instance_id () = Ids.instance ()
let load_startup_state () =
  Eta.Effect.sync_result Service_state.load
  |> Eta.Effect.named "nema.service.load_startup_state"

let run_job_effect t effect = t.runtime.effects.run_io effect

let worker_next_batch_at t =
  Option.map Time_util.to_rfc3339 (Embedding_worker.next_batch_at t.worker)

let clear_worker_deadline t = Embedding_worker.clear_deadline t.worker

let set_worker_deadline t deadline =
  let delay = max 0. (deadline -. Time_util.now_unix ()) in
  Embedding_worker.set_deadline t.worker ~wall:deadline
    ~monotonic:(t.runtime.now_mono () +. delay)

let set_worker_delay t delay =
  let deadline = Time_util.now_unix () +. delay in
  Embedding_worker.set_deadline t.worker ~wall:deadline
    ~monotonic:(t.runtime.now_mono () +. delay);
  deadline

let signal_background t =
  t.wake_generation <- t.wake_generation + 1;
  Eio.Condition.broadcast t.wake

let json_headers =
  match
    Eta_http.Core.Header.of_list
      [ ("content-type", "application/json; charset=utf-8") ]
  with
  | Ok headers -> headers
  | Error _ -> failwith "invalid static JSON response header"

let json_response ?(status = 200) json =
  let body = Output.Json.to_string json in
  Eta_http.Server.Response.make ~status ~headers:json_headers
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

let show_note t ~ref =
  match t.resolve_index with
  | Error message -> Error (Note.Invalid_data message)
  | Ok index ->
      t.runtime.effects.run_io (Note.show_with_index t.conn ~index ~ref)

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
    ~watcher_last_error:t.watcher_last_error ~worker_state:(Embedding_worker.state t.worker)
    ~next_batch_at:(worker_next_batch_at t)
    ~embedding_last_error:(Embedding_worker.last_error t.worker) ~check_id ~reason ()

let health t =
  if rebuilding t then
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
      Health.collect t.conn ~pid:t.pid ~instance_id:t.instance_id ~ready:(ready t)
        ~watcher_status:t.watcher_status
        ~watcher_last_event_at:t.watcher_last_event_at
        ~watcher_last_error:t.watcher_last_error ~worker_state:(Embedding_worker.state t.worker)
        ~next_batch_at:(worker_next_batch_at t)
        ~embedding_last_error:(Embedding_worker.last_error t.worker)
        ~embedding_compatible:t.embedding_compatible
        ~unindexed_documents:(Hashtbl.length t.unindexed) ~reconciliation_errors
        ~corpus_last_error:t.corpus_last_error
        ~vault_unavailable:(vault_is_unavailable t)
        ?rebuild_required:(rebuild_required_reason t) ()
    with
    | Ok snapshot ->
        t.health_snapshot <- Some snapshot;
        Ok snapshot
    | Error message ->
      let reason = Option.value (rebuild_required_reason t) ~default:message in
      let observation, observation_errors = Health.observe t.conn in
      List.iter Output.Stderr.error observation_errors;
      Ok
          (unavailable_health t ?previous:t.health_snapshot ~observation
             ~check_id:"schema" reason)

let log_persistence_error error = Output.Stderr.error error.Error.message

let job_state_error message =
  Error.make ~code:Error.Internal_error
    ~message:("service-state mutation failed: " ^ message) ()

let save_retry_error t ~message ?retry_after_until () =
  match (Embedding_worker.next_batch_at t.worker) with
  | None ->
      Error
        (job_state_error "embedding retry requires a not-before deadline")
  | Some not_before ->
      let retry : Service_state.sync_retry =
        {
          attempts_in_cycle = (Embedding_worker.attempts t.worker);
          not_before;
          retry_after_until = Option.map (fun _ -> not_before) retry_after_until;
          bypass_quiet = (Embedding_worker.bypass_quiet t.worker);
          message;
        }
      in
      Job_store.set_sync_retry t.jobs ~retry |> run_job_effect t
      |> Result.map ignore

let clear_retry_error t =
  Job_store.clear_sync_retry t.jobs |> run_job_effect t |> Result.map ignore

let accept_job t kind =
  match
    t.runtime.effects.run_io
      (Ids.job
         ~kind:
           (match kind with
           | Service_state.Sync -> Ids.Sync
           | Rebuild -> Ids.Rebuild))
  with
  | Error message ->
      Error
        (Error.make ~code:Error.Internal_error
           ~message:("generating job id failed: " ^ message) ())
  | Ok id ->
      Job_store.accept t.jobs ~kind ~id ~accepted_at:(Time_util.now_unix ())
      |> run_job_effect t
  |> Result.map (fun (job, created) ->
         if created then (
           if kind = Service_state.Sync then Embedding_worker.set_dirty t.worker true;
           signal_background t);
         job)

let accept_sync t = accept_job t Service_state.Sync
let accept_rebuild t = accept_job t Service_state.Rebuild

let job_status t ~kind ~id =
  match Job_store.find_job t.jobs ~kind ~id |> run_job_effect t with
  | Error _ as error -> error
  | Ok (Some job) -> Ok job
  | Ok None ->
      Error
        (Error.make ~code:Error.Not_found ~message:("unknown job id: " ^ id) ())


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
  match t.runtime.effects.run_io (Vault.walk vault) with
  | Error error ->
      let message = Vault.show_error error in
      mark_vault_unavailable t message;
      t.corpus_last_error <- Some message;
      Error message
  | Ok (files, diagnostics) ->
      clear_vault_unavailable t;
      List.iter
        (fun diagnostic -> Output.Stderr.error (Vault.show_error diagnostic))
        diagnostics;
      match
        if ignore_existing then Ok []
        else Gate.with_read t.gate (fun () -> Corpus_store.read_document_hashes t.conn)
      with
      | Error error -> Error (Corpus_store.show_error error)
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
          let readings =
            match t.runtime.effects.run_io (Vault.read_files vault files) with
            | Ok readings -> readings
            | Error error ->
                List.map (fun file -> (file, Error error)) files
          in
          List.iter
            (fun ((file : Vault.file), read_result) ->
              Hashtbl.replace seen file.vault_path ();
              (* Full Vault enumeration (startup, Sync, and overflow recovery)
                 always content-hashes eligible files even when mtime is unchanged
                 (rcn-hash). Watcher path manifests use [plan_paths] instead. *)
              match read_result with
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
                    t.runtime.planner.run (fun () -> Ids.content_hash source)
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
                      t.runtime.planner.run (fun () ->
                          Project.of_source ~path:file.vault_path ~source
                            ~embedding_config:t.embedding_config)
                    with
                    | Error cause ->
                        incr failed;
                        let message = Format.asprintf "%a" Parse_error.pp cause in
                        failures := (file.vault_path, message) :: !failures;
                        Output.Stderr.error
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
            readings;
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
  let changes =
    List.filter_map
      (function
        | Upsert document -> Some (Corpus_store.Upsert document)
        | Mark_stale (path, _) -> Some (Corpus_store.Mark_stale path)
        | Delete path -> Some (Corpus_store.Delete path)
        | Unindexed _ | Clear_error _ -> None)
      plan.changes
  in
  match
    t.runtime.effects.run_io
      (Corpus_store.publish_structural t.conn
         ~embedding_config:t.embedding_config ~now ~changes
         ~tag_displays:tags.displays
         ~force_generation_bump:plan.force_generation_bump)
  with
  | Error
      (Corpus_store.Db_error
        ({ operation = "commit/checkpoint published transaction"; cause } as
         publication_error)) ->
      let message = Corpus_store.show_error (Corpus_store.Db_error publication_error) in
      mark_corpus_unavailable t message;
      t.corpus_last_error <- Some message;
      Output.Stderr.error message;
      Error (Eta_ladybug.show_error cause)
  | Error (Corpus_store.Db_error { cause; _ }) -> Error (Eta_ladybug.show_error cause)
  | Error error -> Error (Corpus_store.show_error error)
  | Ok (generation, resolve_index) ->
      t.tag_catalog <- tags.catalog;
      t.resolve_index <- Ok resolve_index;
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
        Embedding_worker.set_dirty t.worker true;
        signal_background t);
      Ok
        {
          Corpus_store.documents_added = plan.added;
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
      t.watcher_status <- Health.Watcher_degraded;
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
          t.watcher_status <- Health.Watcher_healthy;
          t.watcher_last_error <- None);
        Ok ()
      with Unix.Unix_error (error, operation, argument) ->
        let message = Os_error.message error ~operation ~argument in
        t.watcher_status <- Health.Watcher_degraded;
        t.watcher_last_error <- Some ("inotify unavailable: " ^ message);
        Error ("inotify unavailable: " ^ message))

let is_obsidian_path path =
  path |> String.split_on_char '/'
  |> List.exists (String.equal ".obsidian")

let mark_watch_activity t =
  t.watcher_last_event_at <-
    Some (Time_util.to_rfc3339 (Time_util.now_unix ()));
  t.watch_last_event_mono <- Some (t.runtime.now_mono ())

let schedule_watch_retry t =
  t.watch_retry_at_mono <- Some (t.runtime.now_mono () +. 1.)

let note_watch_event t (ev : Watcher.event) =
  match ev.kind with
  | Watcher.Overflow ->
      mark_watch_activity t;
      t.pending_watch_overflow <- true;
      t.watch_retry_at_mono <- None;
      t.watcher_status <- Health.Watcher_degraded;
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
          t.watcher_status <- Health.Watcher_degraded;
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
    Gate.with_read t.gate (fun () -> Corpus_store.read_document_hashes t.conn)
  with
  | Error error -> Error (Corpus_store.show_error error)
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
                t.runtime.planner.run (fun () ->
                    try Ok (Unix.lstat absolute)
                    with Unix.Unix_error (error, operation, argument) ->
                      Error
                        ( error,
                          Os_error.message error ~operation ~argument ))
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
                    t.runtime.effects.run_io
                      (Vault.read_file vault ~vault_path)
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
                        t.runtime.planner.run (fun () -> Ids.content_hash source)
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
                          t.runtime.planner.run (fun () ->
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

let merge_running_sync_reconcile t (summary : Corpus_store.structural_summary) =
  let merge (job : Service_state.job) =
    let prior =
      match Service_state.summary job with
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
    let merged_summary =
      Service_state.Sync_summary
        {
          prior with
          generation = summary.generation;
          documents_added = prior.documents_added + summary.documents_added;
          documents_updated = prior.documents_updated + summary.documents_updated;
          documents_deleted = prior.documents_deleted + summary.documents_deleted;
          documents_failed = prior.documents_failed + summary.documents_failed;
        }
    in
    Ok (summary.generation, merged_summary)
  in
  match
    Job_store.checkpoint_running_sync_with t.jobs merge |> run_job_effect t
  with
  | Ok _ -> ()
  | Error error -> log_persistence_error error

let flush_watch_manifest t =
  (* rcn-wsta / rcn-wbuf: hold path manifests until startup reconcile commits. *)
  if t.buffering_startup_events then false
  else if rebuilding t then false
  else if t.pending_watch_overflow then (
    Hashtbl.clear t.pending_watch_paths;
    t.watcher_status <- Health.Watcher_degraded;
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
            t.watcher_status <- Health.Watcher_degraded;
            t.watcher_last_error <- Some message;
            schedule_watch_retry t;
            false
        | Ok summary ->
            merge_running_sync_reconcile t summary;
            ignore (drain_watcher t);
            t.buffering_startup_events <- false;
            if t.pending_watch_overflow then (
              Hashtbl.clear t.pending_watch_paths;
              t.watcher_status <- Health.Watcher_degraded;
              t.watcher_last_error <-
                Some "inotify queue overflowed again during recovery";
              schedule_watch_retry t;
              false)
            else (
              t.watcher_status <- Health.Watcher_healthy;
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
        t.watcher_status <- Health.Watcher_degraded;
        t.watcher_last_error <- Some message;
        schedule_watch_retry t;
        false
    | Ok plan when plan.changes = [] && plan.failures = [] ->
        t.watcher_status <- Health.Watcher_healthy;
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
            t.watcher_status <- Health.Watcher_degraded;
            t.watcher_last_error <- Some message;
            schedule_watch_retry t;
            false
        | Ok summary ->
            merge_running_sync_reconcile t summary;
            t.watcher_status <- Health.Watcher_healthy;
            t.watcher_last_error <- None;
            t.watch_retry_at_mono <- None;
            true)

let flush_pending_paths_if_quiet t =
  match t.watch_last_event_mono with
  | None when Hashtbl.length t.pending_watch_paths = 0 -> true
  | None -> flush_watch_manifest t
  | Some last ->
      let quiet = t.runtime.now_mono () -. last in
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
    | Some retry_at when retry_at > t.runtime.now_mono () -> false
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
    | Some message when t.watcher_status = Health.Watcher_degraded -> Error message
    | _ -> flush_startup_watch_manifest t (attempts - 1)
  else (
    ignore (drain_watcher t);
    if
      t.pending_watch_overflow || Hashtbl.length t.pending_watch_paths > 0
    then flush_startup_watch_manifest t (attempts - 1)
    else Ok ())

let bootstrap_tag_catalog t =
  match Corpus_store.read_document_sources t.conn with
  | Error error -> Error (Corpus_store.show_error error)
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
                  (* Availability advances only after resume_pending_jobs. *)
                  (match t.availability with
                  | Unavailable (Rebuild_required _) -> ()
                  | Starting | Serving | Rebuilding
                  | Unavailable (Vault_unavailable _ | Corpus_unavailable _) ->
                      t.availability <- Starting);
                  Ok ()))


let sync_summary_of_job (job : Service_state.job) ~covered ~total ~generation =
  match Service_state.summary job with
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
  match Service_state.summary job with
  | Some (Service_state.Sync_summary summary) ->
      (summary.embedded_chunks, summary.total_chunks)
  | _ -> (0, 0)

let fail_running_sync t (job : Service_state.job) ~code ~message ~covered
    ~total =
  Embedding_worker.set_bypass_quiet t.worker false;
  let details =
    Output.Json.Object
      [
        ("covered_chunks", Output.Json.Int covered);
        ("total_chunks", Output.Json.Int total);
      ]
  in
  let operational =
    match
      ( code,
        Embedding_worker.state t.worker,
        Embedding_worker.next_batch_at t.worker )
    with
    | Error.Embedding_provider_unavailable, Health.Backoff, Some not_before ->
        Some
          (Service_state.Sync_retry
             {
               attempts_in_cycle = (Embedding_worker.attempts t.worker);
               not_before;
               retry_after_until = None;
               bypass_quiet = false;
               message;
             })
    | _ -> None
  in
  Embedding_worker.set_bypass_quiet t.worker false;
  match
    Job_store.fail t.jobs ~kind:Service_state.Sync ~id:(Service_state.id job)
      ~finished_at:(Time_util.now_unix ())
      ~generation:(fun active -> Service_state.generation active)
      ~summary:(fun active ->
        Some
          (sync_summary_of_job active ~covered ~total
             ~generation:(Service_state.generation active)))
      ~error:{ code = Error.code_to_string code; message; details }
      ~operational
    |> run_job_effect t
  with
  | Ok _ -> ()
  | Error error -> log_persistence_error error

let fail_active_sync_embedding t ~message =
  match
    Job_store.active_job t.jobs ~kind:Service_state.Sync |> run_job_effect t
  with
  | Error error -> log_persistence_error error
  | Ok job -> (match job with
      | Some job when Service_state.state job = Service_state.Running ->
          let coverage =
            match Corpus_store.embedding_coverage t.conn with
            | Ok value -> Ok value
            | Error error -> Error (Corpus_store.show_error error)
          in
          (match coverage with
          | Ok (covered, total) ->
              fail_running_sync t job
                ~code:Error.Embedding_provider_unavailable ~message ~covered
                ~total
          | Error coverage_error ->
              Embedding_worker.set_last_error t.worker (Some coverage_error);
              Output.Stderr.error coverage_error;
              let covered, total = job_embedding_coverage job in
              fail_running_sync t job ~code:Error.Internal_error
                ~message:coverage_error ~covered ~total)
      | _ -> ())

let mark_embedding_idle_or_waiting t ~now =
  match
    Corpus_store.queued_embedding_demand t.conn
      ~quiet_period_seconds:t.config.embedding.quiet_period_seconds ~now
  with
  | Error error ->
      let message = Corpus_store.show_error error in
      Embedding_worker.set_last_error t.worker (Some message);
      Embedding_worker.set_state t.worker Health.Backoff;
      ignore (set_worker_delay t 1.);
      Embedding_worker.set_dirty t.worker false;
      Error message
  | Ok (eligible, waiting, next_eligible_at)
    when eligible = 0 && waiting > 0 ->
      Embedding_worker.set_state t.worker Health.Waiting;
      (match next_eligible_at with
      | Some deadline -> set_worker_deadline t deadline
      | None -> clear_worker_deadline t);
      Embedding_worker.set_dirty t.worker false;
      Ok ()
  | Ok (eligible, _waiting, _) when eligible > 0 ->
      (* More eligible demand remains for a later maintenance tick. *)
      Embedding_worker.set_state t.worker Health.Idle;
      clear_worker_deadline t;
      Embedding_worker.set_dirty t.worker true;
      Ok ()
  | Ok _ ->
      Embedding_worker.set_state t.worker Health.Idle;
      clear_worker_deadline t;
      Embedding_worker.set_dirty t.worker false;
      let readiness =
        Gate.with_write t.gate (fun () ->
            if not t.embedding_compatible then Ok ()
            else
              match
                Corpus_store.verify_embedding_ready t.conn
                  ~expected_config_hash:t.embedding_config.hash
              with
              | Error verification_error -> (
                  match
                    Corpus_store.set_embedding_publication t.conn Corpus_store.Incomplete
                  with
                  | Ok () -> Error (Corpus_store.show_error verification_error)
                  | Error publication_error ->
                      Error
                        (Corpus_store.show_error verification_error ^ "; "
                       ^ Corpus_store.show_error publication_error))
              | Ok generation -> (
                  match
                    Corpus_store.set_embedding_publication t.conn
                      (Corpus_store.Ready generation)
                  with
                  | Ok () -> Ok ()
                  | Error error -> Error (Corpus_store.show_error error)))
      in
      (match readiness with
      | Ok () -> (
          match clear_retry_error t with
          | Ok () -> Ok ()
          | Error error -> Error error.Error.message)
      | Error message ->
          Embedding_worker.set_last_error t.worker (Some message);
          Error message)

let materialize_cached_embeddings t =
  Gate.with_write t.gate (fun () ->
      t.runtime.effects.run_io
        (Corpus_store.materialize_cached_embeddings t.conn))

let restore_intrinsic_worker_availability t =
  match t.runtime.embedding_provider with
  | Provider_unavailable message ->
      Embedding_worker.set_availability t.worker ~state:Health.Unavailable
        ~last_error:(Some message)
  | Openrouter _ -> ()

let rec process_embeddings_step_raw t ~bypass_quiet =
  Embedding_worker.set_dirty t.worker false;
  if not t.embedding_compatible then (
    let state, error =
      worker_availability ~embedding_compatible:false
        ~embedding_provider:t.runtime.embedding_provider
    in
    Embedding_worker.set_availability t.worker ~state ~last_error:error;
    clear_worker_deadline t;
    Ok ())
  else
    match materialize_cached_embeddings t with
    | Error error ->
        let message = Corpus_store.show_error error in
        Embedding_worker.set_last_error t.worker (Some message);
        Error message
    | Ok _ ->
        let explicit_bypass = bypass_quiet || (Embedding_worker.bypass_quiet t.worker) in
        let now = Time_util.now_unix () in
        (match
           Corpus_store.pending_embeddings t.conn
             ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
             ~bypass_quiet:explicit_bypass ~now
         with
        | Error error ->
            let message = Corpus_store.show_error error in
            Embedding_worker.set_last_error t.worker (Some message);
            Error message
        | Ok [] -> (
            match
              Corpus_store.queued_embedding_demand t.conn
                ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
                ~now
            with
            | Error error ->
                let message = Corpus_store.show_error error in
                Embedding_worker.set_last_error t.worker (Some message);
                Error message
            | Ok (0, 0, _) ->
                Embedding_worker.set_last_error t.worker None;
                clear_worker_deadline t;
                Embedding_worker.set_bypass_quiet t.worker false;
                Embedding_worker.set_attempts t.worker 0;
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
  match t.runtime.embedding_provider with
  | Provider_unavailable message ->
      Embedding_worker.set_availability t.worker ~state:Health.Unavailable
        ~last_error:(Some message);
      clear_worker_deadline t;
      Embedding_worker.set_dirty t.worker false;
      Ok ()
  | Openrouter { api_key; http } ->
      let runner = t.runtime.effects.run in
      (
      let in_backoff =
        match (Embedding_worker.state t.worker), (Embedding_worker.deadline_mono t.worker) with
        | Health.Backoff, Some deadline -> deadline > t.runtime.now_mono ()
        | _ -> false
      in
      (* Sync bypasses only the embedding quiet period. Provider Retry-After and
         bounded-cycle backoff remain authoritative. *)
      if in_backoff then
        (Embedding_worker.set_state t.worker Health.Backoff;
         Embedding_worker.set_dirty t.worker false;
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
        let generation_at_prepare = Corpus_store.read_generation t.conn in
        Embedding_worker.set_state t.worker Health.Running;
        let effect = Query_embed.embed_many ~http ~api_key t.embedding_config texts in
        match runner effect with
          | Error error ->
              let message = Query_embed.message error in
              let retry_after_s = Query_embed.retry_after_s error in
              ignore (Embedding_worker.increment_attempts t.worker);
              Embedding_worker.set_last_error t.worker (Some message);
              Output.Stderr.error message;
              Embedding_worker.set_state t.worker Health.Backoff;
              let delay, attempts' =
                Embedding_retry.next_delay ~attempts:(Embedding_worker.attempts t.worker)
                  ~random:(Embedding_worker.random t.worker) ~retry_after_s
              in
              Embedding_worker.set_attempts t.worker attempts';
              let retry_deadline = set_worker_delay t delay in
              Embedding_worker.set_dirty t.worker false;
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
                     match generation_at_prepare with
                     | Error error -> Error error
                     | Ok generation_at_prepare ->
                         t.runtime.effects.run_io
                           (Corpus_store.publish_embedding_batch t.conn
                              ~embedding_config:t.embedding_config
                              ~generation_at_prepare ~items))
               with
              | Error error ->
                  let message = Corpus_store.show_error error in
                  Embedding_worker.set_state t.worker Health.Backoff;
                  Embedding_worker.set_last_error t.worker (Some message);
                  ignore (set_worker_delay t 1.);
                  Embedding_worker.set_dirty t.worker false;
                  Error message
              | Ok (Corpus_store.Published | Corpus_store.Superseded) ->
                  Embedding_worker.set_last_error t.worker None;
                  clear_worker_deadline t;
                  Embedding_worker.set_attempts t.worker 0;
                  (match clear_retry_error t with
                  | Error error -> Error error.Error.message
                  | Ok () ->
                      Embedding_worker.set_state t.worker Health.Idle;
                      Embedding_worker.set_dirty t.worker true;
                      Ok ())))

let process_embeddings_step t ~bypass_quiet =
  match process_embeddings_step_raw t ~bypass_quiet with
  | Ok () -> Ok ()
  | Error message ->
      let existing_backoff =
        match (Embedding_worker.state t.worker), (Embedding_worker.deadline_mono t.worker) with
        | Health.Backoff, Some deadline -> deadline > t.runtime.now_mono ()
        | _ -> false
      in
      Embedding_worker.set_state t.worker Health.Backoff;
      if not existing_backoff then ignore (set_worker_delay t 1.);
      Embedding_worker.set_last_error t.worker (Some message);
      Embedding_worker.set_dirty t.worker false;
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
        match Corpus_store.read_meta t.conn with
        | Error error -> Sync_publication_failed (Corpus_store.show_error error, None)
        | Ok meta
          when not
                 (String.equal meta.embedding_config_hash
                    t.embedding_config.hash) ->
            Sync_embedding_incompatible
              "embedding configuration is incompatible; run `nema rebuild`"
        | Ok _ -> (
            match Corpus_store.embedding_coverage t.conn with
            | Error error ->
                Sync_publication_failed (Corpus_store.show_error error, None)
            | Ok (covered, total) when covered <> total ->
                Sync_embedding_incomplete (covered, total)
            | Ok (covered, total) -> (
                match
                  Corpus_store.verify_embedding_ready t.conn
                    ~expected_config_hash:t.embedding_config.hash
                with
                | Error error ->
                    Sync_publication_failed
                      (Corpus_store.show_error error, Some (covered, total))
                | Ok generation -> (
                    match
                      Corpus_store.set_embedding_publication t.conn
                        (Corpus_store.Ready generation)
                    with
                    | Error error ->
                        Sync_publication_failed
                          (Corpus_store.show_error error, Some (covered, total))
                    | Ok () ->
                        let persisted =
                          Job_store.complete t.jobs ~kind:Service_state.Sync
                            ~id:(Service_state.id job) ~finished_at:(Time_util.now_unix ())
                            ~generation
                            ~summary:(fun active ->
                              sync_summary_of_job active ~covered ~total
                                ~generation:(Some generation))
                          |> run_job_effect t
                        in
                        (match persisted with
                        | Ok _ ->
                            Embedding_worker.set_bypass_quiet t.worker false;
                            Sync_completed
                        | Error error ->
                            Sync_publication_failed
                              (error.Error.message, Some (covered, total)))))))

let active_running_sync t id =
  match
    Job_store.find_job t.jobs ~kind:Service_state.Sync ~id |> run_job_effect t
  with
  | Error error ->
      log_persistence_error error;
      None
  | Ok job -> (
      match job with
      | Some job when Service_state.state job = Service_state.Running -> Some job
      | _ -> None)

let continue_running_sync t (job : Service_state.job) =
  Embedding_worker.set_bypass_quiet t.worker true;
  match process_embeddings_step t ~bypass_quiet:true with
  | Error message -> (
      match active_running_sync t (Service_state.id job) with
      | None -> ()
      | Some active ->
          let covered, total = job_embedding_coverage active in
          fail_running_sync t active ~code:Error.Internal_error ~message ~covered
            ~total)
  | Ok () ->
      (* Embedding calls may take long enough for new filesystem events to
         arrive. Recheck and publish watcher work before proving completion. *)
      if maybe_coalesce_watch t then
        match active_running_sync t (Service_state.id job) with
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
                if (Embedding_worker.state t.worker) = Health.Unavailable then
                  fail_running_sync t active
                    ~code:Error.Embedding_provider_unavailable
                    ~message:
                      (Option.value (Embedding_worker.last_error t.worker)
                         ~default:"embedding provider is unavailable")
                    ~covered ~total)

let run_sync_job t (job : Service_state.job) =
  let started =
    Job_store.start t.jobs ~kind:Service_state.Sync ~id:(Service_state.id job)
      ~started_at:(Time_util.now_unix ())
    |> run_job_effect t
  in
  match started with
  | Error error -> log_persistence_error error
  | Ok job ->
      Embedding_worker.set_bypass_quiet t.worker true;
      (match structural_reconcile t ~force_reparse:false () with
  | Error message ->
      (match
         Job_store.fail t.jobs ~kind:Service_state.Sync ~id:(Service_state.id job)
           ~finished_at:(Time_util.now_unix ())
           ~generation:(fun active -> Service_state.generation active)
           ~summary:(fun active -> Service_state.summary active)
           ~error:{ code = "internal_error"; message; details = Output.Json.Null }
           ~operational:None
         |> run_job_effect t
       with
      | Ok _ -> ()
      | Error error -> log_persistence_error error)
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
      (match
         Job_store.checkpoint_with t.jobs ~kind:Service_state.Sync ~id:(Service_state.id job)
           (fun _ -> Ok (summary.generation, sync_summary))
         |> run_job_effect t
       with
      | Error error -> log_persistence_error error
      | Ok job ->
      match process_embeddings_step t ~bypass_quiet:true with
      | Error message -> (
          match active_running_sync t (Service_state.id job) with
          | None -> ()
          | Some active ->
              let covered, total = job_embedding_coverage active in
              fail_running_sync t active ~code:Error.Internal_error ~message
                ~covered ~total)
      | Ok () ->
          if maybe_coalesce_watch t then
            match active_running_sync t (Service_state.id job) with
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
                    if (Embedding_worker.state t.worker) = Health.Unavailable then
                      fail_running_sync t active
                        ~code:Error.Embedding_provider_unavailable
                        ~message:
                          (Option.value (Embedding_worker.last_error t.worker)
                             ~default:"embedding provider is unavailable")
                        ~covered ~total
                    else
                      (match
                         Job_store.checkpoint_with t.jobs
                           ~kind:Service_state.Sync ~id:(Service_state.id active) (fun current ->
                             match Service_state.generation current with
                             | None ->
                                 Error
                                   "running Sync lost its structural generation checkpoint"
                             | Some generation ->
                                 Ok
                                   ( generation,
                                     sync_summary_of_job current ~covered ~total
                                       ~generation:(Service_state.generation current) ))
                         |> run_job_effect t
                       with
                      | Ok _ -> ()
                      | Error error -> log_persistence_error error))))


let rebuild_schema_in_place t =
  match
    Db.rebuild_schema_in_place t.conn ~embedding_config:t.embedding_config
  with
  | Error error -> Error (Db.show_error error)
  | Ok () ->
      t.embedding_compatible <- true;
      let state, error =
        worker_availability ~embedding_compatible:true
          ~embedding_provider:t.runtime.embedding_provider
      in
      Embedding_worker.set_availability t.worker ~state ~last_error:error;
      Ok ()

type rebuild_outcome = Rebuild_completed | Rebuild_not_completed

let persist_rebuild_mutation_started t id =
  Job_store.mark_rebuild_mutation_started t.jobs ~id |> run_job_effect t
  |> Result.map ignore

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
  let started =
    Job_store.start t.jobs ~kind:Service_state.Rebuild ~id:(Service_state.id job)
      ~started_at:(Time_util.now_unix ())
    |> run_job_effect t
  in
  match started with
  | Error error ->
      log_persistence_error error;
      Rebuild_not_completed
  | Ok job ->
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
        t.availability <- Rebuilding;
        (try
           Gate.with_write t.gate (fun () ->
               (* Mutate Meta first, so the durable job phase cannot claim
                  mutation before a database mutation has actually begun. *)
               match persist_rebuild_required_marker t with
               | Error message -> Error message
               | Ok () ->
                   mutation_began := true;
                   (match persist_rebuild_mutation_started t (Service_state.id job) with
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
  t.rebuild_health <- None;
  let invalidate_after_mutation message =
    t.availability <-
      Unavailable
        (Rebuild_required
        (message
       ^ "; partial rebuild left the database inaccessible — run `nema rebuild`"));
    match persist_rebuild_required_marker t with
    | Ok () -> true
    | Error marker_error ->
        Output.Stderr.error marker_error;
        false
  in
  match result with
  | Error message ->
      mark_corpus_unavailable t message;
      let recovery_marker_persisted =
        if !mutation_began || resumed_may_have_mutated then
          (* Only a durable mutation marker proves that an earlier process reached
             the point where the database may have become partial. *)
          invalidate_after_mutation message
        else true
      in
      if not recovery_marker_persisted then Rebuild_not_completed
      else (
      (match
         Job_store.fail t.jobs ~kind:Service_state.Rebuild ~id:(Service_state.id job)
           ~finished_at:(Time_util.now_unix ())
           ~generation:(fun active -> Service_state.generation active)
           ~summary:(fun active -> Service_state.summary active)
           ~error:{ code = "internal_error"; message; details = Output.Json.Null }
           ~operational:None
         |> run_job_effect t
       with
      | Ok _ -> ()
      | Error error -> log_persistence_error error);
      Rebuild_not_completed)
  | Ok summary ->
      t.availability <- Serving;
      (match
         Corpus_store.pending_embeddings t.conn
           ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
           ~bypass_quiet:true ~now:(Time_util.now_unix ())
       with
      | Error error ->
          let message = Corpus_store.show_error error in
          let recovery_marker_persisted = invalidate_after_mutation message in
          t.corpus_last_error <- Some message;
          if not recovery_marker_persisted then Rebuild_not_completed
          else (
          (match
             Job_store.fail t.jobs ~kind:Service_state.Rebuild ~id:(Service_state.id job)
               ~finished_at:(Time_util.now_unix ())
               ~generation:(fun _ -> Some summary.generation)
               ~summary:(fun active -> Service_state.summary active)
               ~error:
                 { code = "internal_error"; message; details = Output.Json.Null }
               ~operational:None
             |> run_job_effect t
           with
          | Ok _ -> ()
          | Error error -> log_persistence_error error);
          Rebuild_not_completed)
      | Ok items ->
          let rebuild_summary =
            Service_state.Rebuild_summary
              {
                generation = summary.generation;
                documents_indexed = summary.documents_indexed;
                documents_failed = summary.documents_failed;
                sections_indexed = summary.sections_indexed;
                search_chunks_indexed = summary.search_chunks_indexed;
                embedding_queue_size = List.length items;
              }
          in
          (match
             Job_store.complete t.jobs ~kind:Service_state.Rebuild ~id:(Service_state.id job)
               ~finished_at:(Time_util.now_unix ())
               ~generation:summary.generation ~summary:(fun _ -> rebuild_summary)
             |> run_job_effect t
           with
          | Ok _ -> Rebuild_completed
          | Error error ->
              mark_corpus_unavailable t error.Error.message;
              log_persistence_error error;
              Rebuild_not_completed))


let run_maintenance_once t =
  let selected = Job_store.next_job t.jobs |> run_job_effect t in
  match selected with
  | Error error -> log_persistence_error error
  | Ok None -> ignore (maybe_coalesce_watch t)
  | Ok (Some (Service_state.Sync, job)) -> (
      match Service_state.state job with
      | Service_state.Accepted -> run_sync_job t job
      | Running ->
          (* A long-running Sync must not starve watcher reconciliation. Any
             newly published generation becomes part of its embedding demand. *)
          if maybe_coalesce_watch t then continue_running_sync t job
      | Completed | Failed -> ignore (maybe_coalesce_watch t))
  | Ok (Some (Rebuild, job)) -> (
      match Service_state.state job with
      | Accepted | Running -> ignore (run_rebuild_job t job)
      | Completed | Failed -> ignore (maybe_coalesce_watch t))

let interrupt t = Db.Connection.interrupt t.conn

let next_job t =
  match Job_store.next_job t.jobs |> run_job_effect t with
  | Ok job -> job
  | Error error -> failwith error.Error.message

let worker_deadline t ~now_mono =
  if (Embedding_worker.dirty t.worker) then Some now_mono
  else (Embedding_worker.deadline_mono t.worker)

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
  | Some (_, job) when Service_state.state job = Accepted -> Some now_mono
  | Some (Service_state.Sync, job) when Service_state.state job = Running -> (
      match watcher_deadline t ~now_mono with
      | Some _ as deadline -> deadline
      | None -> (
          match worker_deadline t ~now_mono with
          | Some _ as deadline -> deadline
          | None ->
              failwith
                "running Sync has neither watcher work, embedding work, nor a deadline"))
  | Some (Rebuild, job) when Service_state.state job = Running ->
      failwith "running Rebuild returned without completing"
  | Some (_, job)
    when Service_state.state job = Completed
         || Service_state.state job = Failed ->
      None
  | Some _ -> assert false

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
  let now_mono = t.runtime.now_mono () in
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
           ("status", Health.watcher_status_to_string t.watcher_status);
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
            ("job_id", (Service_state.id job));
            ( "state",
              match Service_state.state job with
              | Service_state.Accepted -> "accepted"
              | Running -> "running"
              | Completed -> "completed"
              | Failed -> "failed" );
            ( "generation",
              Option.fold ~none:"none" ~some:Int64.to_string
                (Service_state.generation job) );
          ]
    in
    observe_work t ~name:"nema.maintenance.job" attrs (fun () ->
        run_maintenance_once t);
    (match (selected, next_job t) with
    | Some (_, before), Some (_, after)
      when Service_state.state before = Accepted
           && Service_state.state after = Accepted
           && String.equal (Service_state.id before) (Service_state.id after) ->
        failwith ("accepted maintenance job did not start: " ^ (Service_state.id before))
    | _ -> ()));
  let no_job = Option.is_none (next_job t) in
  if no_job && (embedding_due || Embedding_worker.dirty t.worker) then (
    did_work := true;
    match
      observe_work t ~name:"nema.maintenance.embeddings"
        [
          ("attempts", string_of_int (Embedding_worker.attempts t.worker));
          ( "worker_state",
            Health.worker_state_to_string (Embedding_worker.state t.worker) );
          ("dirty", string_of_bool (Embedding_worker.dirty t.worker));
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
        Eio.Time.Mono.sleep mono_clock (max 0. (deadline -. t.runtime.now_mono ()));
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
        let now_mono = t.runtime.now_mono () in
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
              (observe_work t ~name:"nema.maintenance.inotify"
                 [
                   ( "pending_paths_before",
                     string_of_int (Hashtbl.length t.pending_watch_paths) );
                   ("overflow_before", string_of_bool t.pending_watch_overflow);
                   ("status", Health.watcher_status_to_string t.watcher_status);
                 ]
                 (fun () -> drain_watcher t));
            loop ~initial:false
  in
  try loop ~initial:true
  with exn -> if Eio.Promise.is_resolved stop then () else raise exn


let rebuild_blocks_queries t = rebuilding t

let guard_query t =
  match t.availability with
  | Rebuilding ->
      Error
        (Error.make ~code:Error.Rebuild_in_progress
           ~message:"rebuild is in progress" ())
  | Unavailable (Rebuild_required message) ->
      Error (Error.make ~code:Error.Rebuild_required ~message ())
  | Starting | Unavailable (Vault_unavailable _ | Corpus_unavailable _) ->
      Error
        (Error.make ~code:Error.Service_unavailable
           ~message:"service is not ready" ())
  | Serving -> Ok ()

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
  let* covered, total = Corpus_store.embedding_coverage t.conn in
  let* meta = Corpus_store.read_meta t.conn in
  let embedding_ready =
    match meta.embedding with
    | Corpus_store.Ready generation ->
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
        let message = Corpus_store.show_error error in
        Embedding_worker.set_last_error t.worker (Some message);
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
                      let provider_available =
                        match t.runtime.embedding_provider with
                        | Openrouter _ -> true
                        | Provider_unavailable _ -> false
                      in
                      if needs_vector && not embedding_compatible then
                        error_response
                          (Error.make ~code:Error.Rebuild_required
                             ~message:
                               "embedding configuration is incompatible with indexed vectors; run `nema rebuild`"
                             ())
                      else if needs_vector && not provider_available then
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
                                      (Embedding_worker.state t.worker)) );
                             ]
                            @
                            match (Embedding_worker.next_batch_at t.worker) with
                            | None -> []
                            | Some value ->
                                [
                                  ( "next_batch_at",
                                    Output.Json.String
                                      (Time_util.to_rfc3339 value) );
                                ])
                        in
                        error_response
                          (Error.make ~code:Error.Embedding_incomplete
                             ~message:"embedding coverage is incomplete"
                             ~details
                             ())
                      else
                        let query_vec, provider_failure =
                          match mode with
                          | Search.Bm25 -> (None, None)
                          | Search.Vector | Search.Hybrid -> (
                              match t.runtime.embedding_provider with
                              | Openrouter { api_key; http } -> (
                                  let effect =
                                    Query_embed.embed ~http ~api_key
                                      t.embedding_config query
                                  in
                                  match t.runtime.effects.run effect with
                                  | Ok vector -> (Some vector, None)
                                  | Error error ->
                                      ( None,
                                        Some
                                          {
                                            Search.message =
                                              Query_embed.message error;
                                            retry_after_s =
                                              Query_embed.retry_after_s error;
                                          } ))
                              | Provider_unavailable message ->
                                  ( None,
                                    Some
                                      {
                                        Search.message = message;
                                        retry_after_s = None;
                                      } ))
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
                                let diagnostics : Search.embedding_diagnostics =
                                  {
                                    covered;
                                    total;
                                    worker_state =
                                      (match (Embedding_worker.state t.worker) with
                                      | Health.Idle -> Search.Worker_idle
                                      | Waiting -> Worker_waiting
                                      | Running -> Worker_running
                                      | Backoff -> Worker_backoff
                                      | Unavailable -> Worker_unavailable);
                                    next_batch_at = worker_next_batch_at t;
                                  }
                                in
                                let input =
                                  if not embedding_compatible then
                                    Search.Vector_incompatible
                                  else if Option.is_some provider_failure then
                                    Search.Vector_provider_unavailable
                                      (diagnostics, provider_failure)
                                  else if
                                    (not embedding_ready) || covered <> total
                                  then Search.Vector_incomplete diagnostics
                                  else
                                    match query_vec with
                                    | Some vector ->
                                        Search.Vector_ready { vector; total }
                                    | None ->
                                        Search.Vector_provider_unavailable
                                          (diagnostics, provider_failure)
                                in
                                let plan =
                                  match mode with
                                  | Search.Bm25 -> Search.Bm25_plan
                                  | Search.Vector -> Search.Vector_plan input
                                  | Search.Hybrid -> Search.Hybrid_plan input
                                in
                                match
                                  t.runtime.effects.run_io
                                    (Search.search t.conn ~plan ~query ~top ~filter)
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
         ("id", Output.Json.String (Service_state.id job));
         ("state", Output.Json.String (job_state_string (Service_state.state job)));
       ])

let with_json_body request ~allowed f =
  parse_json_body request
  |> Eta.Effect.map (fun body ->
         f (Result.bind body (validate_object_members ~allowed)))

let run_cypher t ~cypher ~params =
  with_query_read_response t (fun () ->
      match
        t.runtime.effects.run_io (Cypher.query t.conn ~cypher ~params)
      with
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
           if rebuilding t then health t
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
                            match show_note t ~ref:ref_ with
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
                                match show_note t ~ref:ref_ with
                                | Error (Note.Api e) -> error_response e
                                | Error e -> note_internal_error_response t e
                                | Ok record -> (
                                    let result =
                                      match op with
                                      | "/graph/links" ->
                                          t.runtime.effects.run_io
                                            (Graph_query.links t.conn
                                               ~document_path:record.path)
                                      | "/graph/backlinks" ->
                                          t.runtime.effects.run_io
                                            (Graph_query.backlinks t.conn
                                               ~document_path:record.path)
                                      | _ ->
                                          t.runtime.effects.run_io
                                            (Graph_query.neighborhood t.conn
                                               ~document_path:record.path ~depth)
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
                            match
                              t.runtime.effects.run_io
                                (Graph_query.tagged t.conn ~tag)
                            with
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
                        match
                          t.runtime.effects.run_io (Graph_query.orphans t.conn)
                        with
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

let mark_serving_after_startup_resume t =
  match t.availability with Starting -> t.availability <- Serving | _ -> ()

let resume_pending_jobs t =
  match Job_store.next_job t.jobs |> run_job_effect t with
  | Error error -> log_persistence_error error
  | Ok next ->
      match next with
      | None -> mark_serving_after_startup_resume t
      | Some (Service_state.Sync, job) -> (
          match Service_state.state job with
          | Service_state.Accepted ->
              (* jobs-rsm1 / sync-rsm1: accepted Sync resumes under the same id with
                 full structural+embed work after startup reconciliation. *)
              run_sync_job t job;
              mark_serving_after_startup_resume t
          | Running ->
              continue_running_sync t job;
              mark_serving_after_startup_resume t
          | Completed | Failed -> mark_serving_after_startup_resume t)
      | Some (Rebuild, job) -> (
          match Service_state.state job with
          | Accepted | Running -> (
              match run_rebuild_job t job with
              | Rebuild_completed -> mark_serving_after_startup_resume t
              | Rebuild_not_completed -> ())
          | Completed | Failed -> ())

let resume_pending_rebuild t =
  match Job_store.next_job t.jobs |> run_job_effect t with
  | Error error -> log_persistence_error error
  | Ok next -> (
      match next with
      | Some (Service_state.Rebuild, _) -> resume_pending_jobs t
      | None | Some (Sync, _) -> mark_serving_after_startup_resume t)
