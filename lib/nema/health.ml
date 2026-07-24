type worker_state =
  | Idle
  | Waiting
  | Running
  | Backoff
  | Unavailable

type corpus_status = Corpus_healthy | Corpus_degraded | Corpus_unavailable
type watcher_status = Watcher_healthy | Watcher_degraded

type embedding_status =
  | Embedding_ready
  | Embedding_incomplete
  | Embedding_unavailable

type check_status = Check_healthy | Check_unhealthy | Check_skipped
type check_severity = Severity_error | Severity_warning | Severity_info

type t = {
  pid : int;
  instance_id : string;
  ready : bool;
  corpus_status : corpus_status;
  generation : int64;
  current_documents : int;
  stale_documents : int;
  unindexed_documents : int;
  corpus_last_error : string option;
  watcher_status : watcher_status;
  watcher_last_event_at : string option;
  watcher_last_error : string option;
  embedding_status : embedding_status;
  covered_chunks : int;
  total_chunks : int;
  queue_size : int;
  worker_state : worker_state;
  next_batch_at : string option;
  embedding_last_error : string option;
  checks : Output.Json.t list;
}

type observation = {
  generation : int64 option;
  current_documents : int option;
  stale_documents : int option;
  embedding_coverage : (int * int) option;
}

let worker_state_to_string = function
  | Idle -> "idle"
  | Waiting -> "waiting"
  | Running -> "running"
  | Backoff -> "backoff"
  | Unavailable -> "unavailable"

let corpus_status_to_string = function
  | Corpus_healthy -> "healthy"
  | Corpus_degraded -> "degraded"
  | Corpus_unavailable -> "unavailable"

let watcher_status_to_string = function
  | Watcher_healthy -> "healthy"
  | Watcher_degraded -> "degraded"

let embedding_status_to_string = function
  | Embedding_ready -> "ready"
  | Embedding_incomplete -> "incomplete"
  | Embedding_unavailable -> "unavailable"

let check_status_to_string = function
  | Check_healthy -> "healthy"
  | Check_unhealthy -> "unhealthy"
  | Check_skipped -> "skipped"

let check_severity_to_string = function
  | Severity_error -> "error"
  | Severity_warning -> "warning"
  | Severity_info -> "info"

let check ~id ~status ~severity ~message ~remediation =
  Output.Json.Object
    [
      ("id", Output.Json.String id);
      ("status", Output.Json.String (check_status_to_string status));
      ("severity", Output.Json.String (check_severity_to_string severity));
      ("message", Output.Json.String message);
      ("remediation", Output.Json.String remediation);
    ]

let observed_document_count conn state =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document) WHERE d.state = $state RETURN count(d) AS document_count"
      ~params:[ Db.Param.string "state" state ]
      ~decode:Db.Decode.(int "document_count") ()
  in
  match Db.Connection.query conn query with
  | Ok [ count ] -> Ok (Int64.to_int count)
  | Error cause ->
      Error
        (Format.asprintf "observe %s Document count: %a" state
           Eta_ladybug.pp_error cause)
  | Ok _ -> Error (Printf.sprintf "observe %s Document count: invalid row" state)

let observe_now conn =
  let errors = ref [] in
  let keep operation show = function
    | Ok value -> Some value
    | Error error ->
        errors := (operation ^ ": " ^ show error) :: !errors;
        None
  in
  let generation =
    keep "observe generation" Corpus_store.show_error (Corpus_store.read_generation conn)
  in
  let current_documents =
    keep "observe current Documents" Fun.id
      (observed_document_count conn "current")
  in
  let stale_documents =
    keep "observe stale Documents" Fun.id
      (observed_document_count conn "stale")
  in
  let embedding_coverage =
    keep "observe embedding coverage" Corpus_store.show_error
      (Corpus_store.embedding_coverage conn)
  in
  ( { generation; current_documents; stale_documents; embedding_coverage },
    List.rev !errors )

let unavailable ?previous ?observation ~pid ~instance_id ~unindexed_documents
    ~watcher_status ~watcher_last_event_at ~watcher_last_error ~worker_state
    ~next_batch_at ~embedding_last_error ~check_id ~reason () =
  let generation =
    match observation with
    | Some { generation = Some value; _ } -> value
    | _ ->
        Option.fold ~none:0L
          ~some:(fun (snapshot : t) -> snapshot.generation)
          previous
  in
  let current_documents =
    match observation with
    | Some { current_documents = Some value; _ } -> value
    | _ ->
        Option.fold ~none:0
          ~some:(fun (snapshot : t) -> snapshot.current_documents)
          previous
  in
  let stale_documents =
    match observation with
    | Some { stale_documents = Some value; _ } -> value
    | _ ->
        Option.fold ~none:0
          ~some:(fun (snapshot : t) -> snapshot.stale_documents)
          previous
  in
  let covered_chunks, total_chunks, queue_size =
    match observation with
    | Some { embedding_coverage = Some (covered, total); _ } ->
        (covered, total, total - covered)
    | _ ->
        Option.fold ~none:(0, 0, 0)
          ~some:(fun snapshot ->
            (snapshot.covered_chunks, snapshot.total_chunks, snapshot.queue_size))
          previous
  in
  {
    pid;
    instance_id;
    ready = false;
    corpus_status = Corpus_unavailable;
    generation;
    current_documents;
    stale_documents;
    unindexed_documents;
    corpus_last_error = Some reason;
    watcher_status;
    watcher_last_event_at;
    watcher_last_error;
    embedding_status = Embedding_unavailable;
    covered_chunks;
    total_chunks;
    queue_size;
    worker_state;
    next_batch_at;
    embedding_last_error;
    checks =
      [
        check ~id:check_id ~status:Check_unhealthy ~severity:Severity_error
          ~message:reason
          ~remediation:"run `nema rebuild` to recreate the derived index";
        check ~id:"corpus" ~status:Check_unhealthy ~severity:Severity_error
          ~message:"corpus is unavailable"
          ~remediation:"resolve the reported error and run `nema rebuild`";
        check ~id:"watcher"
          ~status:
            (if watcher_status = Watcher_healthy then Check_healthy
             else Check_unhealthy)
          ~severity:Severity_warning
          ~message:("watcher is " ^ watcher_status_to_string watcher_status)
          ~remediation:"restart the service if watcher events are lost";
        check ~id:"embeddings" ~status:Check_skipped ~severity:Severity_info
          ~message:"embeddings are unavailable while the corpus is unavailable"
          ~remediation:"restore structural readiness before retrying embeddings";
      ];
  }

let compact_json = function
  | Output.Json.Object fields ->
      Output.Json.Object (List.filter (fun (name, _) -> name <> "checks") fields)
  | other -> other

let decode_instance_status = function
  | Output.Json.Object fields -> (
      match
        ( List.assoc_opt "pid" fields,
          List.assoc_opt "instance_id" fields,
          List.assoc_opt "ready" fields )
      with
      | ( Some (Output.Json.Int pid),
          Some (Output.Json.String id),
          Some (Output.Json.Bool ready) ) ->
          Ok (pid, id, ready)
      | _ -> Error "health identity fields have invalid shapes")
  | _ -> Error "health response must be an object"

let to_json h =
  Output.Json.Object
    [
      ("pid", Output.Json.Int h.pid);
      ("instance_id", Output.Json.String h.instance_id);
      ("ready", Output.Json.Bool h.ready);
      ( "corpus",
        Output.Json.Object
          ([
             ( "status",
               Output.Json.String (corpus_status_to_string h.corpus_status) );
             ( "generation",
               if
                 h.generation >= Int64.of_int min_int
                 && h.generation <= Int64.of_int max_int
               then Output.Json.Int (Int64.to_int h.generation)
               else Output.Json.String (Int64.to_string h.generation) );
             ("current_documents", Output.Json.Int h.current_documents);
             ("stale_documents", Output.Json.Int h.stale_documents);
             ("unindexed_documents", Output.Json.Int h.unindexed_documents);
           ]
          @
          match h.corpus_last_error with
          | None -> []
          | Some err -> [ ("last_error", Output.Json.String err) ]) );
      ( "watcher",
        Output.Json.Object
          ([
             ( "status",
               Output.Json.String (watcher_status_to_string h.watcher_status) );
           ]
          @ (match h.watcher_last_event_at with
            | None -> []
            | Some t -> [ ("last_event_at", Output.Json.String t) ])
          @
          match h.watcher_last_error with
          | None -> []
          | Some err -> [ ("last_error", Output.Json.String err) ]) );
      ( "embedding",
        Output.Json.Object
          ([
             ( "status",
               Output.Json.String
                 (embedding_status_to_string h.embedding_status) );
             ("covered_chunks", Output.Json.Int h.covered_chunks);
             ("total_chunks", Output.Json.Int h.total_chunks);
             ("queue_size", Output.Json.Int h.queue_size);
             ( "worker_state",
               Output.Json.String (worker_state_to_string h.worker_state) );
           ]
          @ (match h.next_batch_at with
            | None -> []
            | Some t -> [ ("next_batch_at", Output.Json.String t) ])
          @
          match h.embedding_last_error with
          | None -> []
          | Some err -> [ ("last_error", Output.Json.String err) ]) );
      ("checks", Output.Json.List h.checks);
    ]

let collect_now conn ~pid ~instance_id ~ready ~watcher_status
    ~watcher_last_event_at ~watcher_last_error ~worker_state
    ~next_batch_at ~embedding_last_error ~embedding_compatible
    ~unindexed_documents ~reconciliation_errors ~corpus_last_error
    ?(vault_unavailable = false) ?rebuild_required () =
  let current_q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document) WHERE d.state = 'current' RETURN count(d) AS current_docs"
      ~decode:Db.Decode.(int "current_docs")
      ()
  in
  let stale_q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document) WHERE d.state = 'stale' RETURN count(d) AS stale_docs"
      ~decode:Db.Decode.(int "stale_docs")
      ()
  in
  match
    (Db.Connection.query conn current_q, Db.Connection.query conn stale_q)
  with
  | Error cause, _ | _, Error cause -> Error (Eta_ladybug.show_error cause)
  | Ok current_rows, Ok stale_rows -> (
      match (current_rows, stale_rows) with
      | [ current ], [ stale ] -> (
          match Corpus_store.read_meta conn with
          | Error error -> Error (Corpus_store.show_error error)
          | Ok meta ->
              let generation = meta.corpus_generation in
              let embedding_ready =
                match meta.embedding with
                | Corpus_store.Ready embedding_generation ->
                    Int64.equal embedding_generation generation
                | Incomplete -> false
              in
              (
              match Corpus_store.embedding_coverage conn with
              | Error error -> Error (Corpus_store.show_error error)
              | Ok (covered, total) ->
              let queue_size = total - covered in
              let reconciliation_errors =
                List.sort
                  (fun (path1, _) (path2, _) -> String.compare path1 path2)
                  reconciliation_errors
              in
              let current_documents = Int64.to_int current in
              let stale_documents = Int64.to_int stale in
              let reported_ready = ready && not vault_unavailable in
              let corpus_status =
                if vault_unavailable then Corpus_unavailable
                else if not ready then Corpus_unavailable
                else if
                  stale_documents > 0 || unindexed_documents > 0
                  || Option.is_some corpus_last_error
                then
                  Corpus_degraded
                else Corpus_healthy
              in
              let embedding_status =
                if not embedding_compatible then Embedding_unavailable
                else
                  match worker_state with
                | Unavailable -> Embedding_unavailable
                | _ when embedding_ready && covered = total && total >= 0 ->
                    Embedding_ready
                | _ -> Embedding_incomplete
              in
              let rebuild_check =
                match rebuild_required with
                | None -> []
                | Some reason ->
                    [
                      check ~id:"schema" ~status:Check_unhealthy
                        ~severity:Severity_error
                        ~message:reason
                        ~remediation:"run `nema rebuild` to recreate the derived index";
                    ]
              in
              let embedding_config_check =
                match (embedding_compatible, rebuild_required) with
                | false, None ->
                    [
                      check ~id:"embedding_config" ~status:Check_unhealthy
                        ~severity:Severity_error
                        ~message:
                          "embedding configuration is incompatible with the active vector index"
                        ~remediation:
                          "run `nema rebuild` to recreate embeddings and the vector index";
                    ]
                | _ -> []
              in
              let unindexed_checks =
                List.map
                  (fun (path, message) ->
                    check ~id:("unindexed:" ^ path) ~status:Check_unhealthy
                      ~severity:Severity_warning
                      ~message:(path ^ ": " ^ message)
                      ~remediation:
                        ("fix `" ^ path
                       ^ "` and run `nema sync`, or run `nema rebuild`"))
                  reconciliation_errors
              in
              let checks =
                rebuild_check
                @ embedding_config_check
                @ unindexed_checks
                @ [
                    check ~id:"database"
                      ~status:(if ready then Check_healthy else Check_unhealthy)
                      ~severity:Severity_error
                      ~message:
                        (if ready then "database is ready"
                         else "database is not ready")
                      ~remediation:
                        "run `nema rebuild` if the database is corrupt";
                    check ~id:"corpus"
                      ~status:
                        (if corpus_status = Corpus_healthy then Check_healthy
                         else Check_unhealthy)
                      ~severity:Severity_warning
                      ~message:
                        ("corpus is " ^ corpus_status_to_string corpus_status)
                      ~remediation:
                        "run `nema sync` or fix malformed Markdown files";
                    check ~id:"watcher"
                      ~status:
                        (if watcher_status = Watcher_healthy then Check_healthy
                         else Check_unhealthy)
                      ~severity:Severity_warning
                      ~message:
                        ("watcher is " ^ watcher_status_to_string watcher_status)
                      ~remediation:
                        "restart the service if watcher events are lost";
                    check ~id:"embeddings"
                      ~status:
                        (if embedding_status = Embedding_ready then Check_healthy
                         else if embedding_status = Embedding_unavailable then
                           Check_skipped
                         else Check_unhealthy)
                      ~severity:Severity_info
                      ~message:
                        ("embeddings are "
                        ^ embedding_status_to_string embedding_status)
                      ~remediation:
                        (if not embedding_compatible then
                           "run `nema rebuild` to recreate embeddings and the vector index"
                         else
                           "set OPENROUTER_API_KEY and wait for the embedding worker, or run `nema sync`");
                  ]
              in
              Ok
                {
                  pid;
                  instance_id;
                  ready = reported_ready;
                  corpus_status;
                  generation;
                  current_documents;
                  stale_documents;
                  unindexed_documents;
                  corpus_last_error;
                  watcher_status;
                  watcher_last_event_at;
                  watcher_last_error;
                  embedding_status;
                  covered_chunks = covered;
                  total_chunks = total;
                  queue_size;
                  worker_state;
                  next_batch_at;
                  embedding_last_error;
                  checks;
                }))
      | _ -> Error "health document counts returned invalid row shapes")

let observe conn =
  Eta.Effect.sync (fun () -> observe_now conn)
  |> Eta.Effect.named "nema.health.observe"

let collect conn ~pid ~instance_id ~ready ~watcher_status
    ~watcher_last_event_at ~watcher_last_error ~worker_state ~next_batch_at
    ~embedding_last_error ~embedding_compatible ~unindexed_documents
    ~reconciliation_errors ~corpus_last_error ?vault_unavailable ?rebuild_required
    () =
  Eta.Effect.sync_result (fun () ->
      collect_now conn ~pid ~instance_id ~ready ~watcher_status
        ~watcher_last_event_at ~watcher_last_error ~worker_state ~next_batch_at
        ~embedding_last_error ~embedding_compatible ~unindexed_documents
        ~reconciliation_errors ~corpus_last_error ?vault_unavailable
        ?rebuild_required ())
  |> Eta.Effect.named "nema.health.collect"
