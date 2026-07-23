type job_kind = Sync | Rebuild
type job_state = Accepted | Running | Completed | Failed

type job_error = {
  code : string;
  message : string;
  details : Output.Json.t;
}

type sync_summary = {
  generation : int64;
  documents_added : int;
  documents_updated : int;
  documents_deleted : int;
  documents_failed : int;
  embedded_chunks : int;
  total_chunks : int;
}

type rebuild_summary = {
  generation : int64;
  documents_indexed : int;
  documents_failed : int;
  sections_indexed : int;
  search_chunks_indexed : int;
  embedding_queue_size : int;
}

type summary =
  | Sync_summary of sync_summary
  | Rebuild_summary of rebuild_summary

type sync_retry = {
  attempts_in_cycle : int;
  not_before : float;
  retry_after_until : float option;
  bypass_quiet : bool;
  message : string;
}

type operational = Sync_retry of sync_retry | Rebuild_mutation_started

type running = {
  started_at : float;
  generation : int64 option;
  summary : summary option;
  operational : operational option;
}

type completed = {
  started_at : float;
  finished_at : float;
  generation : int64;
  summary : summary;
}

type failed = {
  started_at : float;
  finished_at : float;
  generation : int64 option;
  summary : summary option;
  error : job_error;
  operational : operational option;
}

type phase =
  | Accepted_phase
  | Running_phase of running
  | Completed_phase of completed
  | Failed_phase of failed

type job = {
  kind : job_kind;
  id : string;
  accepted_at : float;
  phase : phase;
}

let kind job = job.kind
let id job = job.id
let accepted_at job = job.accepted_at

let state job =
  match job.phase with
  | Accepted_phase -> Accepted
  | Running_phase _ -> Running
  | Completed_phase _ -> Completed
  | Failed_phase _ -> Failed

let started_at job =
  match job.phase with
  | Accepted_phase -> None
  | Running_phase running -> Some running.started_at
  | Completed_phase completed -> Some completed.started_at
  | Failed_phase failed -> Some failed.started_at

let finished_at job =
  match job.phase with
  | Accepted_phase | Running_phase _ -> None
  | Completed_phase completed -> Some completed.finished_at
  | Failed_phase failed -> Some failed.finished_at

let generation job =
  match job.phase with
  | Accepted_phase -> None
  | Running_phase running -> running.generation
  | Completed_phase completed -> Some completed.generation
  | Failed_phase failed -> failed.generation

let summary job =
  match job.phase with
  | Accepted_phase -> None
  | Running_phase running -> running.summary
  | Completed_phase completed -> Some completed.summary
  | Failed_phase failed -> failed.summary

let error job =
  match job.phase with Failed_phase failed -> Some failed.error | _ -> None

let operational job =
  match job.phase with
  | Running_phase running -> running.operational
  | Failed_phase failed -> failed.operational
  | Accepted_phase | Completed_phase _ -> None

type instance = {
  id : string;
  pid : int;
  base_url : string;
  started_at : float;
}

type operation_slot = {
  active : job option;
  history : job list;
}

type t = {
  schema_version : int;
  instance : instance option;
  sync : operation_slot;
  rebuild : operation_slot;
}

let schema_version = 2
let history_limit = 100
let empty_slot = { active = None; history = [] }
let empty =
  {
    schema_version;
    instance = None;
    sync = empty_slot;
    rebuild = empty_slot;
  }

let next_job service_state =
  let candidates =
    [
      Option.map (fun job -> (Rebuild, job)) service_state.rebuild.active;
      Option.map (fun job -> (Sync, job)) service_state.sync.active;
    ]
    |> List.filter_map Fun.id
  in
  match
    List.find_opt (fun (_, job) -> state job = Running) candidates
  with
  | Some _ as running -> running
  | None ->
      let accepted =
        candidates
        |> List.filter (fun (_, job) -> state job = Accepted)
        |> List.sort (fun (k1, j1) (k2, j2) ->
               match Float.compare j1.accepted_at j2.accepted_at with
               | 0 -> (
                   match (k1, k2) with
                   | Rebuild, Sync -> -1
                   | Sync, Rebuild -> 1
                   | _ -> 0)
               | order -> order)
      in
      (match accepted with [] -> None | selected :: _ -> Some selected)

let kind_to_string = function Sync -> "sync" | Rebuild -> "rebuild"
let kind_of_string = function
  | "sync" -> Some Sync
  | "rebuild" -> Some Rebuild
  | _ -> None

let state_to_string = function
  | Accepted -> "accepted"
  | Running -> "running"
  | Completed -> "completed"
  | Failed -> "failed"

let state_of_string = function
  | "accepted" -> Some Accepted
  | "running" -> Some Running
  | "completed" -> Some Completed
  | "failed" -> Some Failed
  | _ -> None

let json_int n = Output.Json.Int n
let json_int64 n =
  if n >= Int64.of_int min_int && n <= Int64.of_int max_int then
    Output.Json.Int (Int64.to_int n)
  else Output.Json.String (Int64.to_string n)

let sync_summary_to_json (s : sync_summary) =
  Output.Json.Object
    [
      ("generation", json_int64 s.generation);
      ("documents_added", json_int s.documents_added);
      ("documents_updated", json_int s.documents_updated);
      ("documents_deleted", json_int s.documents_deleted);
      ("documents_failed", json_int s.documents_failed);
      ("embedded_chunks", json_int s.embedded_chunks);
      ("total_chunks", json_int s.total_chunks);
    ]

let rebuild_summary_to_json (s : rebuild_summary) =
  Output.Json.Object
    [
      ("generation", json_int64 s.generation);
      ("documents_indexed", json_int s.documents_indexed);
      ("documents_failed", json_int s.documents_failed);
      ("sections_indexed", json_int s.sections_indexed);
      ("search_chunks_indexed", json_int s.search_chunks_indexed);
      ("embedding_queue_size", json_int s.embedding_queue_size);
    ]

let summary_to_json = function
  | Sync_summary s -> sync_summary_to_json s
  | Rebuild_summary s -> rebuild_summary_to_json s

let job_error_to_json (e : job_error) =
  Output.Json.Object
    [
      ("code", Output.Json.String e.code);
      ("message", Output.Json.String e.message);
      ("details", e.details);
    ]

let option_to_json f = function
  | None -> Output.Json.Null
  | Some value -> f value

let operational_to_json = function
  | Sync_retry retry ->
      Output.Json.Object
        [
          ("kind", Output.Json.String "sync_retry");
          ("attempts_in_cycle", Output.Json.Int retry.attempts_in_cycle);
          ( "not_before",
            Output.Json.String (Time_util.to_rfc3339 retry.not_before) );
          ( "retry_after_until",
            option_to_json
              (fun value -> Output.Json.String (Time_util.to_rfc3339 value))
              retry.retry_after_until );
          ("bypass_quiet", Output.Json.Bool retry.bypass_quiet);
          ("message", Output.Json.String retry.message);
        ]
  | Rebuild_mutation_started ->
      Output.Json.Object [ ("kind", Output.Json.String "rebuild_mutation_started") ]

let job_to_json (job : job) =
  let fields =
    [
      ("kind", Output.Json.String (kind_to_string job.kind));
      ("id", Output.Json.String job.id);
      ("state", Output.Json.String (state_to_string (state job)));
      ("accepted_at", Output.Json.String (Time_util.to_rfc3339 job.accepted_at));
    ]
  in
  let fields =
    match started_at job with
    | None -> fields
    | Some t -> fields @ [ ("started_at", Output.Json.String (Time_util.to_rfc3339 t)) ]
  in
  let fields =
    match finished_at job with
    | None -> fields
    | Some t -> fields @ [ ("finished_at", Output.Json.String (Time_util.to_rfc3339 t)) ]
  in
  let fields =
    match generation job with
    | None -> fields
    | Some g -> fields @ [ ("generation", json_int64 g) ]
  in
  let fields =
    match summary job with
    | None -> fields
    | Some summary -> fields @ [ ("summary", summary_to_json summary) ]
  in
  let fields =
    match error job with
    | None -> fields
    | Some error -> fields @ [ ("error", job_error_to_json error) ]
  in
  let fields =
    match operational job with
    | None -> fields
    | Some operational ->
        fields @ [ ("operational", operational_to_json operational) ]
  in
  Output.Json.Object fields

let instance_to_json (instance : instance) =
  Output.Json.Object
    [
      ("id", Output.Json.String instance.id);
      ("pid", Output.Json.Int instance.pid);
      ("base_url", Output.Json.String instance.base_url);
      ("started_at", Output.Json.String (Time_util.to_rfc3339 instance.started_at));
    ]

let slot_to_json (slot : operation_slot) =
  Output.Json.Object
    [
      ("active", option_to_json job_to_json slot.active);
      ("history", Output.Json.List (List.map job_to_json slot.history));
    ]

let to_json (state : t) =
  Output.Json.Object
    [
      ("schema_version", Output.Json.Int state.schema_version);
      ("instance", option_to_json instance_to_json state.instance);
      ("sync", slot_to_json state.sync);
      ("rebuild", slot_to_json state.rebuild);
    ]

let find_field key = function
  | Output.Json.Object fields ->
      List.find_map (fun (name, value) -> if name = key then Some value else None) fields
  | _ -> None

let validate_fields ~context ~required ~optional = function
  | Output.Json.Object fields ->
      let allowed = required @ optional in
      let rec duplicate seen = function
        | [] -> None
        | (name, _) :: rest ->
            if List.mem name seen then Some name else duplicate (name :: seen) rest
      in
      (match duplicate [] fields with
      | Some name -> Error (Printf.sprintf "%s has duplicate field %s" context name)
      | None -> (
          match List.find_opt (fun (name, _) -> not (List.mem name allowed)) fields with
          | Some (name, _) ->
              Error (Printf.sprintf "%s has unknown field %s" context name)
          | None -> (
              match
                List.find_opt
                  (fun name -> not (List.exists (fun (key, _) -> key = name) fields))
                  required
              with
              | Some name ->
                  Error (Printf.sprintf "%s is missing field %s" context name)
              | None -> Ok ())))
  | _ -> Error (context ^ " must be an object")

let require_string obj key =
  match find_field key obj with
  | Some (Output.Json.String value) -> Ok value
  | _ -> Error ("missing string field " ^ key)

let require_int obj key =
  match find_field key obj with
  | Some (Output.Json.Int value) -> Ok value
  | _ -> Error ("missing int field " ^ key)

let require_int64 obj key =
  match find_field key obj with
  | Some (Output.Json.Int value) -> Ok (Int64.of_int value)
  | Some (Output.Json.String value) -> (
      match Int64.of_string_opt value with
      | Some value -> Ok value
      | None -> Error ("invalid int64 field " ^ key))
  | _ -> Error ("missing int64 field " ^ key)

let optional_timestamp obj key =
  match find_field key obj with
  | None -> Ok None
  | Some (Output.Json.String text) ->
      Result.map Option.some (Time_util.of_rfc3339 text)
  | Some _ -> Error ("invalid timestamp field " ^ key)

let parse_job_error = function
  | None -> Ok None
  | Some (Output.Json.Object _ as obj) ->
      let ( let* ) = Result.bind in
      let* () =
        validate_fields ~context:"job error"
          ~required:[ "code"; "message"; "details" ] ~optional:[] obj
      in
      let* _ = Error.of_json obj in
      let* code = require_string obj "code" in
      let* message = require_string obj "message" in
      let details =
        match find_field "details" obj with
        | Some details -> details
        | None -> assert false
      in
      Ok (Some { code; message; details })
  | Some _ -> Error "job error must be an object"

let parse_operational = function
  | None -> Ok None
  | Some (Output.Json.Object _ as obj) ->
      let ( let* ) = Result.bind in
      let* kind = require_string obj "kind" in
      if kind = "rebuild_mutation_started" then
        let* () =
          validate_fields ~context:"rebuild operational state"
            ~required:[ "kind" ] ~optional:[] obj
        in
        Ok (Some Rebuild_mutation_started)
      else if kind = "sync_retry" then
        let* () =
          validate_fields ~context:"Sync retry operational state"
            ~required:
              [
                "kind";
                "attempts_in_cycle";
                "not_before";
                "retry_after_until";
                "bypass_quiet";
                "message";
              ]
            ~optional:[] obj
        in
        let* attempts_in_cycle = require_int obj "attempts_in_cycle" in
        let* not_before_text = require_string obj "not_before" in
        let* not_before = Time_util.of_rfc3339 not_before_text in
        let* retry_after_until =
          match find_field "retry_after_until" obj with
          | Some Output.Json.Null -> Ok None
          | Some (Output.Json.String text) ->
              Result.map Option.some (Time_util.of_rfc3339 text)
          | _ -> Error "retry_after_until must be null or an RFC 3339 UTC string"
        in
        let* bypass_quiet =
          match find_field "bypass_quiet" obj with
          | Some (Output.Json.Bool value) -> Ok value
          | _ -> Error "bypass_quiet must be a boolean"
        in
        let* message = require_string obj "message" in
        Ok
          (Some
             (Sync_retry
                {
                  attempts_in_cycle;
                  not_before;
                  retry_after_until;
                  bypass_quiet;
                  message;
                }))
      else Error ("unknown operational state kind: " ^ kind)
  | Some _ -> Error "job operational state must be an object"

let parse_sync_summary obj =
  let ( let* ) = Result.bind in
  let* () =
    validate_fields ~context:"Sync summary"
      ~required:
        [
          "generation";
          "documents_added";
          "documents_updated";
          "documents_deleted";
          "documents_failed";
          "embedded_chunks";
          "total_chunks";
        ]
      ~optional:[] obj
  in
  let* generation = require_int64 obj "generation" in
  let* documents_added = require_int obj "documents_added" in
  let* documents_updated = require_int obj "documents_updated" in
  let* documents_deleted = require_int obj "documents_deleted" in
  let* documents_failed = require_int obj "documents_failed" in
  let* embedded_chunks = require_int obj "embedded_chunks" in
  let* total_chunks = require_int obj "total_chunks" in
  Ok
    (Sync_summary
       {
         generation;
         documents_added;
         documents_updated;
         documents_deleted;
         documents_failed;
         embedded_chunks;
         total_chunks;
       })

let parse_rebuild_summary obj =
  let ( let* ) = Result.bind in
  let* () =
    validate_fields ~context:"Rebuild summary"
      ~required:
        [
          "generation";
          "documents_indexed";
          "documents_failed";
          "sections_indexed";
          "search_chunks_indexed";
          "embedding_queue_size";
        ]
      ~optional:[] obj
  in
  let* generation = require_int64 obj "generation" in
  let* documents_indexed = require_int obj "documents_indexed" in
  let* documents_failed = require_int obj "documents_failed" in
  let* sections_indexed = require_int obj "sections_indexed" in
  let* search_chunks_indexed = require_int obj "search_chunks_indexed" in
  let* embedding_queue_size = require_int obj "embedding_queue_size" in
  Ok
    (Rebuild_summary
       {
         generation;
         documents_indexed;
         documents_failed;
         sections_indexed;
         search_chunks_indexed;
         embedding_queue_size;
       })

let parse_summary kind = function
  | None -> Ok None
  | Some obj ->
      Result.map Option.some
        (match kind with
        | Sync -> parse_sync_summary obj
        | Rebuild -> parse_rebuild_summary obj)

let phase_of_fields ~state:job_state ~started_at ~finished_at ~generation
    ~summary ~error ~operational =
  match
    ( job_state,
      started_at,
      finished_at,
      generation,
      summary,
      error,
      operational )
  with
  | Accepted, None, None, None, None, None, None -> Ok Accepted_phase
  | Running, Some started_at, None, generation, summary, None, operational ->
      Ok (Running_phase { started_at; generation; summary; operational })
  | Completed, Some started_at, Some finished_at, Some generation, Some summary,
    None, None ->
      Ok (Completed_phase { started_at; finished_at; generation; summary })
  | Failed, Some started_at, Some finished_at, generation, summary, Some error,
    operational ->
      Ok
        (Failed_phase
           { started_at; finished_at; generation; summary; error; operational })
  | Accepted, _, _, _, _, _, _ ->
      Error "accepted job contains fields that apply only after work starts"
  | Running, None, _, _, _, _, _ -> Error "running job requires started_at"
  | Running, _, Some _, _, _, _, _ ->
      Error "running job must not contain finished_at"
  | Running, _, _, _, _, Some _, _ ->
      Error "running job must not contain error"
  | Completed, _, _, _, _, _, _ ->
      Error "completed job requires started_at, finished_at, generation, and summary only"
  | Failed, _, _, _, _, _, _ ->
      Error "failed job requires started_at, finished_at, and error"

let parse_job = function
  | Output.Json.Object _ as obj ->
      let ( let* ) = Result.bind in
      let* () =
        validate_fields ~context:"job"
          ~required:[ "kind"; "id"; "state"; "accepted_at" ]
          ~optional:
            [
              "started_at";
              "finished_at";
              "generation";
              "summary";
              "error";
              "operational";
            ]
          obj
      in
      let* kind_text = require_string obj "kind" in
      let* kind =
        match kind_of_string kind_text with
        | Some kind -> Ok kind
        | None -> Error ("unknown job kind: " ^ kind_text)
      in
      let* id = require_string obj "id" in
      let* state_text = require_string obj "state" in
      let* state =
        match state_of_string state_text with
        | Some state -> Ok state
        | None -> Error ("unknown job state: " ^ state_text)
      in
      let* accepted_at_text = require_string obj "accepted_at" in
      let* accepted_at = Time_util.of_rfc3339 accepted_at_text in
      let* started_at = optional_timestamp obj "started_at" in
      let* finished_at = optional_timestamp obj "finished_at" in
      let* generation =
        match find_field "generation" obj with
        | None -> Ok None
        | Some _ -> Result.map Option.some (require_int64 obj "generation")
      in
      let* summary = parse_summary kind (find_field "summary" obj) in
      let* error = parse_job_error (find_field "error" obj) in
      let* operational = parse_operational (find_field "operational" obj) in
      let* phase =
        phase_of_fields ~state ~started_at ~finished_at ~generation ~summary
          ~error ~operational
      in
      Ok { kind; id; accepted_at; phase }
  | _ -> Error "job must be an object"

let parse_job_list = function
  | Output.Json.List values ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | value :: rest -> (
            match parse_job value with
            | Error _ as error -> error
            | Ok job -> loop (job :: acc) rest)
      in
      loop [] values
  | _ -> Error "history must be an array"

let parse_slot = function
  | Output.Json.Object _ as obj ->
      let ( let* ) = Result.bind in
      let* () =
        validate_fields ~context:"operation slot"
          ~required:[ "active"; "history" ] ~optional:[] obj
      in
      let* active =
        match find_field "active" obj with
        | Some Output.Json.Null -> Ok None
        | Some value -> Result.map Option.some (parse_job value)
        | None -> assert false
      in
      let* history =
        match find_field "history" obj with
        | Some value -> parse_job_list value
        | None -> assert false
      in
      Ok { active; history }
  | _ -> Error "operation slot must be an object"

let validate_base_url base_url =
  let parse_port prefix =
    if not (String.starts_with ~prefix base_url) then None
    else
      let text =
        String.sub base_url (String.length prefix)
          (String.length base_url - String.length prefix)
      in
      match int_of_string_opt text with
      | Some port when port >= 1 && port <= 65535 -> Some ()
      | _ -> None
  in
  match (parse_port "http://127.0.0.1:", parse_port "http://[::1]:") with
  | Some (), _ | _, Some () -> Ok ()
  | _ ->
      Error
        "instance base_url must be an HTTP URL on loopback with an explicit port"

let parse_instance = function
  | None | Some Output.Json.Null -> Ok None
  | Some (Output.Json.Object _ as obj) ->
      let ( let* ) = Result.bind in
      let* () =
        validate_fields ~context:"service instance"
          ~required:[ "id"; "pid"; "base_url"; "started_at" ] ~optional:[] obj
      in
      let* id = require_string obj "id" in
      let* pid = require_int obj "pid" in
      let* base_url = require_string obj "base_url" in
      let* () = validate_base_url base_url in
      let* started_at_text = require_string obj "started_at" in
      let* started_at = Time_util.of_rfc3339 started_at_text in
      Ok (Some { id; pid; base_url; started_at })
  | Some _ -> Error "instance must be an object"

let require_nonnegative name value =
  if value < 0 then Error (name ^ " must be non-negative") else Ok ()

let require_nonnegative_int64 name value =
  if value < 0L then Error (name ^ " must be non-negative") else Ok ()

let validate_summary = function
  | Sync_summary summary ->
      let ( let* ) = Result.bind in
      let* () = require_nonnegative_int64 "Sync generation" summary.generation in
      let* () = require_nonnegative "documents_added" summary.documents_added in
      let* () = require_nonnegative "documents_updated" summary.documents_updated in
      let* () = require_nonnegative "documents_deleted" summary.documents_deleted in
      let* () = require_nonnegative "documents_failed" summary.documents_failed in
      let* () = require_nonnegative "embedded_chunks" summary.embedded_chunks in
      let* () = require_nonnegative "total_chunks" summary.total_chunks in
      if summary.embedded_chunks > summary.total_chunks then
        Error "embedded_chunks must not exceed total_chunks"
      else Ok ()
  | Rebuild_summary summary ->
      let ( let* ) = Result.bind in
      let* () = require_nonnegative_int64 "Rebuild generation" summary.generation in
      let* () = require_nonnegative "documents_indexed" summary.documents_indexed in
      let* () = require_nonnegative "documents_failed" summary.documents_failed in
      let* () = require_nonnegative "sections_indexed" summary.sections_indexed in
      let* () =
        require_nonnegative "search_chunks_indexed" summary.search_chunks_indexed
      in
      require_nonnegative "embedding_queue_size" summary.embedding_queue_size

let validate_sync_retry retry =
  let ( let* ) = Result.bind in
  let* () =
    if retry.attempts_in_cycle < 0 || retry.attempts_in_cycle > 3 then
      Error "attempts_in_cycle must be between zero and three"
    else Ok ()
  in
  match retry.retry_after_until with
  | None -> Ok ()
  | Some deadline when deadline = retry.not_before -> Ok ()
  | Some _ -> Error "retry_after_until must equal not_before"

let sync_retry (job : job) =
  match operational job with Some (Sync_retry retry) -> Some retry | _ -> None

let rebuild_mutation_started (job : job) =
  match (job.kind, job.phase) with
  | Rebuild, Running_phase { operational = Some Rebuild_mutation_started; _ } -> true
  | _ -> false

let validate_failed_sync_provider_error (error : job_error) =
  let ( let* ) = Result.bind in
  let* () =
    validate_fields ~context:"failed Sync provider error"
      ~required:[ "covered_chunks"; "total_chunks" ] ~optional:[] error.details
  in
  let* covered = require_int error.details "covered_chunks" in
  let* total = require_int error.details "total_chunks" in
  let* () = require_nonnegative "covered_chunks" covered in
  let* () = require_nonnegative "total_chunks" total in
  if covered > total then Error "covered_chunks must not exceed total_chunks"
  else Ok ()

let validate_job (job : job) =
  let ( let* ) = Result.bind in
  let* () = if job.id = "" then Error "job id must not be empty" else Ok () in
  let* () =
    match generation job with
    | Some generation -> require_nonnegative_int64 "job generation" generation
    | None -> Ok ()
  in
  let* () =
    match summary job with Some summary -> validate_summary summary | None -> Ok ()
  in
  let* () =
    match (generation job, summary job) with
    | Some generation, Some (Sync_summary summary)
      when generation <> summary.generation ->
        Error "Sync job generation does not match summary generation"
    | Some generation, Some (Rebuild_summary summary)
      when generation <> summary.generation ->
        Error "Rebuild job generation does not match summary generation"
    | _ -> Ok ()
  in
  match job.phase with
  | Accepted_phase | Completed_phase _ -> Ok ()
  | Running_phase { operational; _ } -> (
      match (job.kind, operational) with
      | Sync, Some (Sync_retry retry) -> validate_sync_retry retry
      | Rebuild, Some Rebuild_mutation_started -> Ok ()
      | Sync, Some Rebuild_mutation_started ->
          Error "running Sync contains Rebuild operational state"
      | Rebuild, Some (Sync_retry _) ->
          Error "running Rebuild contains Sync operational state"
      | _, None -> Ok ())
  | Failed_phase failed -> (
      match (job.kind, failed.operational) with
      | Sync, Some (Sync_retry retry)
        when failed.error.code = "embedding_provider_unavailable" ->
          let* () = validate_failed_sync_provider_error failed.error in
          validate_sync_retry retry
      | Sync, None when failed.error.code = "embedding_provider_unavailable" ->
          validate_failed_sync_provider_error failed.error
      | Sync, Some Rebuild_mutation_started | Rebuild, Some _ ->
          Error "failed job contains incompatible operational state"
      | Sync, Some (Sync_retry _) ->
          Error "Sync retry requires an embedding provider failure"
      | _, None -> Ok ())

let accepted_job ~kind ~id ~accepted_at =
  { kind; id; accepted_at; phase = Accepted_phase }

let validate_transition job =
  match validate_job job with Ok () -> Ok job | Error _ as error -> error

let with_sync_retry job retry =
  match job.phase with
  | Running_phase running ->
      validate_transition
        {
          job with
          phase =
            Running_phase
              { running with operational = Some (Sync_retry retry) };
        }
  | Failed_phase failed ->
      validate_transition
        {
          job with
          phase =
            Failed_phase { failed with operational = Some (Sync_retry retry) };
        }
  | Accepted_phase | Completed_phase _ ->
      Error "Sync retry requires a running or failed job"

let without_operational job =
  match job.phase with
  | Running_phase running ->
      validate_transition
        { job with phase = Running_phase { running with operational = None } }
  | Failed_phase failed ->
      validate_transition
        { job with phase = Failed_phase { failed with operational = None } }
  | Accepted_phase | Completed_phase _ -> Ok job

let with_rebuild_mutation_started job =
  match job.phase with
  | Running_phase running ->
      validate_transition
        {
          job with
          phase =
            Running_phase
              { running with operational = Some Rebuild_mutation_started };
        }
  | Accepted_phase | Completed_phase _ | Failed_phase _ ->
      Error "Rebuild mutation marker requires a running job"

let start_job ~started_at job =
  match job.phase with
  | Accepted_phase ->
      validate_transition
        {
          job with
          phase =
            Running_phase
              {
                started_at;
                generation = None;
                summary = None;
                operational = None;
              };
        }
  | Running_phase _ -> Ok job
  | Completed_phase _ | Failed_phase _ ->
      Error "terminal job cannot transition to running"

let checkpoint_job ~generation ~summary job =
  match job.phase with
  | Running_phase running ->
      validate_transition
        {
          job with
          phase =
            Running_phase
              { running with generation = Some generation; summary = Some summary };
        }
  | Accepted_phase -> Error "accepted job cannot checkpoint before it starts"
  | Completed_phase _ | Failed_phase _ -> Error "terminal job cannot be checkpointed"

let complete_job ~finished_at ~generation ~summary job =
  match job.phase with
  | Running_phase running ->
      validate_transition
        {
          job with
          phase =
            Completed_phase
              {
                started_at = running.started_at;
                finished_at;
                generation;
                summary;
              };
        }
  | Accepted_phase -> Error "accepted job cannot complete before it starts"
  | Completed_phase _ | Failed_phase _ -> Error "terminal job cannot complete again"

let fail_job ~finished_at ~generation ~summary ~error ~operational job =
  match job.phase with
  | Running_phase running ->
      validate_transition
        {
          job with
          phase =
            Failed_phase
              {
                started_at = running.started_at;
                finished_at;
                generation;
                summary;
                error;
                operational;
              };
        }
  | Accepted_phase -> Error "accepted job cannot fail before it starts"
  | Completed_phase _ | Failed_phase _ -> Error "terminal job cannot fail again"

let job_of_json json =
  let ( let* ) = Result.bind in
  let* job = parse_job json in
  let* () = validate_job job in
  Ok job

let validate_slot kind (slot : operation_slot) =
  let ( let* ) = Result.bind in
  let validate_kind job =
    if job.kind <> kind then
      Error
        (Printf.sprintf "%s slot contains %s job"
           (kind_to_string kind) (kind_to_string job.kind))
    else
      match (kind, summary job) with
      | Sync, Some (Rebuild_summary _) -> Error "Sync job has Rebuild summary"
      | Rebuild, Some (Sync_summary _) -> Error "Rebuild job has Sync summary"
      | _ -> validate_job job
  in
  let* () =
    match slot.active with
    | None -> Ok ()
    | Some job ->
        let* () = validate_kind job in
        (match state job with
        | Accepted | Running -> Ok ()
        | Completed | Failed -> Error "active job must be accepted or running")
  in
  if List.length slot.history > history_limit then
    Error (Printf.sprintf "job history exceeds limit %d" history_limit)
  else
    let rec validate_history = function
      | [] -> Ok ()
      | job :: rest ->
          let* () = validate_kind job in
          (match state job with
          | Completed | Failed -> validate_history rest
          | Accepted | Running -> Error "job history contains non-terminal job")
    in
    validate_history slot.history

let validate_state service_state =
  let ( let* ) = Result.bind in
  let* () =
    if service_state.schema_version = schema_version then Ok ()
    else
      Error
        (Printf.sprintf "service-state schema_version must be %d" schema_version)
  in
  let* () =
    match service_state.instance with
    | None -> Ok ()
    | Some instance ->
        if instance.id = "" then Error "instance id must not be empty"
        else if instance.pid <= 0 then Error "instance pid must be positive"
        else if instance.base_url = "" then Error "instance base_url must not be empty"
        else if Result.is_error (validate_base_url instance.base_url) then
          validate_base_url instance.base_url
        else Ok ()
  in
  let* () = validate_slot Sync service_state.sync in
  let* () = validate_slot Rebuild service_state.rebuild in
  let* () =
    match (service_state.sync.active, service_state.rebuild.active) with
    | Some sync, Some rebuild
      when state sync = Running && state rebuild = Running ->
        Error "service-state contains more than one running maintenance job"
    | _ -> Ok ()
  in
  let jobs (slot : operation_slot) =
    match slot.active with None -> slot.history | Some job -> job :: slot.history
  in
  let rec duplicate_id seen = function
    | [] -> Ok ()
    | (job : job) :: rest ->
        if List.mem job.id seen then Error ("duplicate job id: " ^ job.id)
        else duplicate_id (job.id :: seen) rest
  in
  duplicate_id [] (jobs service_state.sync @ jobs service_state.rebuild)

let of_json = function
  | Output.Json.Object _ as obj ->
      let ( let* ) = Result.bind in
      let* version = require_int obj "schema_version" in
      if version <> schema_version then
        Error
          (Printf.sprintf
             "incompatible service-state schema_version %d (expected %d); delete %s"
             version schema_version (Paths.service_state_path ()))
      else
        let* () =
          validate_fields ~context:"service-state"
            ~required:[ "schema_version"; "instance"; "sync"; "rebuild" ]
            ~optional:[] obj
        in
        let* instance = parse_instance (find_field "instance" obj) in
        let* sync =
          match find_field "sync" obj with
          | Some value -> parse_slot value
          | None -> assert false
        in
        let* rebuild =
          match find_field "rebuild" obj with
          | Some value -> parse_slot value
          | None -> assert false
        in
        let state = { schema_version = version; instance; sync; rebuild } in
        let* () = validate_state state in
        Ok state
  | _ -> Error "service-state must be a JSON object"

let load () =
  let path = Paths.service_state_path () in
  if not (Sys.file_exists path) then Ok empty
  else
    match In_channel.with_open_bin path In_channel.input_all with
    | exception Sys_error message -> Error message
    | text -> (
        match Output.Json.parse text with
        | Error message -> Error message
        | Ok json -> of_json json)

let save state =
  match validate_state state with
  | Error _ as error -> error
  | Ok () -> (
      match Paths.ensure_state_dir () with
      | Error message -> Error message
      | Ok () ->
      let path = Paths.service_state_path () in
      let temp = path ^ ".tmp." ^ string_of_int (Unix.getpid ()) in
      (try
         let fd =
           Unix.openfile temp [ Unix.O_WRONLY; O_CREAT; O_TRUNC ] 0o600
         in
         let oc = Unix.out_channel_of_descr fd in
         Fun.protect
           ~finally:(fun () -> close_out_noerr oc)
           (fun () ->
             output_string oc (Output.Json.to_string (to_json state));
             flush oc;
             Unix.fsync fd);
         Unix.rename temp path;
         let dir_fd =
           Unix.openfile (Filename.dirname path) [ Unix.O_RDONLY ] 0
         in
         Fun.protect
           ~finally:(fun () -> Unix.close dir_fd)
           (fun () -> Unix.fsync dir_fd);
         Ok ()
      with
      | Sys_error message ->
          (try Unix.unlink temp
           with exn ->
             Output.Stderr.error
               ("removing failed service-state temp file failed: "
              ^ Printexc.to_string exn));
          Error message
      | Unix.Unix_error (error, operation, argument) ->
          (try Unix.unlink temp
           with exn ->
             Output.Stderr.error
               ("removing failed service-state temp file failed: "
              ^ Printexc.to_string exn));
          Error (Os_error.message error ~operation ~argument)))

let trim_history history = history |> fun xs ->
  let rec take n = function
    | [] -> []
    | _ when n <= 0 -> []
    | x :: xs -> x :: take (n - 1) xs
  in
  take history_limit xs

let slot (state : t) = function Sync -> state.sync | Rebuild -> state.rebuild

let replace_slot (state : t) kind (slot : operation_slot) =
  match kind with
  | Sync -> { state with sync = slot }
  | Rebuild -> { state with rebuild = slot }

let checked (state : t) = Result.map (fun () -> state) (validate_state state)

let with_instance instance (state : t) = checked { state with instance }

let install_active ~kind ~(job : job) (state : t) =
  let current = slot state kind in
  match current.active with
  | Some active when not (String.equal active.id job.id) ->
      Error ("active job changed: " ^ active.id)
  | None | Some _ ->
      checked (replace_slot state kind { current with active = Some job })

let finish_active ~kind ~(job : job) (state : t) =
  let current = slot state kind in
  match current.active with
  | Some active when String.equal active.id job.id ->
      checked
        (replace_slot state kind
           { active = None; history = trim_history (job :: current.history) })
  | Some active -> Error ("active job changed: " ^ active.id)
  | None -> Error ("active job disappeared: " ^ job.id)

let replace_job ~kind ~(job : job) (state : t) =
  let current = slot state kind in
  match current.active with
  | Some active when String.equal active.id job.id ->
      checked (replace_slot state kind { current with active = Some job })
  | _ ->
      let found = ref false in
      let history =
        List.map
          (fun (existing : job) ->
            if String.equal existing.id job.id then (
              found := true;
              job)
            else existing)
          current.history
      in
      if !found then checked (replace_slot state kind { current with history })
      else Error ("job disappeared: " ^ job.id)

let with_history ~kind (history : job list) (state : t) =
  let current = slot state kind in
  checked (replace_slot state kind { current with history })

let find_job state ~kind ~id =
  let slot = match kind with Sync -> state.sync | Rebuild -> state.rebuild in
  match slot.active with
  | Some job when job.id = id && job.kind = kind -> Some job
  | _ ->
      List.find_opt (fun (job : job) -> job.id = id && job.kind = kind) slot.history

let identity_matches (instance : instance) ~instance_id ~pid =
  String.equal instance.id instance_id && instance.pid = pid

let active_job state ~kind =
  let slot = match kind with Sync -> state.sync | Rebuild -> state.rebuild in
  slot.active
