type worker_snapshot = {
  mutable state : Health.worker_state;
  mutable queue_size : int;
  mutable next_batch_at : string option;
  mutable last_error : string option;
  mutable bypass_quiet : bool;
}

type t = {
  config : Config.t;
  conn : Db.Connection.t;
  embedding_config : Embedding_config.t;
  mutable embedding_compatible : bool;
  instance_id : string;
  base_url : string;
  pid : int;
  started_at : float;
  mutable ready : bool;
  mutable rebuild_in_progress : bool;
  mutable unindexed_documents : int;
  mutable corpus_last_error : string option;
  mutable watcher_status : string;
  mutable watcher_last_event_at : string option;
  mutable watcher_last_error : string option;
  worker : worker_snapshot;
  mutable http_client : Eta_http.Client.t option;
  mutex : Mutex.t;
}

let create ~config ~conn ~embedding_compatible ~instance_id ~base_url =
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
    unindexed_documents = 0;
    corpus_last_error = None;
    watcher_status = "healthy";
    watcher_last_event_at = None;
    watcher_last_error = None;
    worker =
      {
        state =
          (match Sys.getenv_opt "OPENROUTER_API_KEY" with
          | None | Some "" -> Health.Unavailable
          | Some _ -> Health.Idle);
        queue_size = 0;
        next_batch_at = None;
        last_error = None;
        bypass_quiet = false;
      };
    http_client = None;
    mutex = Mutex.create ();
  }

let set_http_client t client = t.http_client <- Some client
let ready t = t.ready
let instance_id t = t.instance_id
let base_url t = t.base_url
let pid t = t.pid

let with_lock t f =
  Mutex.lock t.mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock t.mutex) f

let api_key () =
  match Sys.getenv_opt "OPENROUTER_API_KEY" with
  | None | Some "" -> None
  | Some key -> Some (Eta_ai.api_key key)

let json_response ?(status = 200) json =
  let body = Output.Json.to_string json in
  Eta_http.Server.Response.text ~status body

let error_response error =
  json_response ~status:(Error.http_status error.Error.code)
    (Error.envelope error)

let parse_json_body request =
  Eta_http.Server.Body.read_all (Eta_http.Server.Request.body request)
  |> Eta.Effect.map (fun bytes ->
         let text = String.trim (Bytes.to_string bytes) in
         let text = if text = "" then "{}" else text in
         match Output.Json.parse text with
         | Ok json -> Ok json
         | Error message ->
             Error
               (Error.make ~code:Error.Invalid_request
                  ~message:("invalid JSON body: " ^ message)
                  ()))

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

let health t =
  Health.collect t.conn ~pid:t.pid ~instance_id:t.instance_id ~ready:t.ready
    ~watcher_status:t.watcher_status
    ~watcher_last_event_at:t.watcher_last_event_at
    ~watcher_last_error:t.watcher_last_error ~worker_state:t.worker.state
    ~queue_size:t.worker.queue_size ~next_batch_at:t.worker.next_batch_at
    ~embedding_last_error:t.worker.last_error
    ~unindexed_documents:t.unindexed_documents
    ~corpus_last_error:t.corpus_last_error

let load_state () =
  match Service_state.load () with
  | Ok state -> state
  | Error message -> failwith ("service-state load failed: " ^ message)

let save_state state =
  match Service_state.save state with
  | Ok () -> ()
  | Error message -> failwith ("service-state save failed: " ^ message)

let update_slot (state : Service_state.t) kind f =
  match kind with
  | Service_state.Sync ->
      { state with sync = f state.sync }
  | Rebuild -> { state with rebuild = f state.rebuild }

let accept_job t kind =
  with_lock t (fun () ->
      let state = load_state () in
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
          save_state state;
          Ok job)

let accept_sync t = accept_job t Service_state.Sync
let accept_rebuild t = accept_job t Service_state.Rebuild

let job_status t ~kind ~id =
  let state = load_state () in
  match Service_state.find_job state ~kind ~id with
  | Some job -> Ok job
  | None ->
      Error (Error.make ~code:Error.Not_found ~message:("unknown job id: " ^ id) ())

let structural_reconcile t ~force_all =
  let vault = Vault.make t.config.vault in
  match Vault.walk vault with
  | Error error -> Error (Vault.show_error error)
  | Ok (files, diagnostics) -> (
      List.iter
        (fun diagnostic ->
          prerr_endline ("nema: " ^ Vault.show_error diagnostic))
        diagnostics;
      match Indexer.read_document_hashes t.conn with
      | Error error -> Error (Indexer.show_error error)
      | Ok existing ->
          let existing_tbl = Hashtbl.create (List.length existing) in
          List.iter
            (fun (path, hash, state) ->
              Hashtbl.replace existing_tbl path (hash, state))
            existing;
          let seen = Hashtbl.create (List.length files) in
          let now = Time_util.now_unix () in
          let added = ref 0 in
          let updated = ref 0 in
          let failed = ref 0 in
          let failures = ref [] in
          let sections = ref 0 in
          let chunks = ref 0 in
          let process_file (file : Vault.file) =
            Hashtbl.replace seen file.vault_path ();
            match Vault.read_file vault ~vault_path:file.vault_path with
            | Error error ->
                incr failed;
                failures := (file.vault_path, Vault.show_error error) :: !failures;
                (match Hashtbl.find_opt existing_tbl file.vault_path with
                | Some _ -> ignore (Indexer.mark_stale t.conn ~path:file.vault_path)
                | None -> t.unindexed_documents <- t.unindexed_documents + 1)
            | Ok source -> (
                match
                  Project.of_source ~path:file.vault_path ~source
                    ~embedding_config:t.embedding_config
                with
                | Error cause ->
                    incr failed;
                    let message = Format.asprintf "%a" Parse_error.pp cause in
                    failures := (file.vault_path, message) :: !failures;
                    prerr_endline
                      (Printf.sprintf "nema: parse error %s: %s" file.vault_path
                         message);
                    (match Hashtbl.find_opt existing_tbl file.vault_path with
                    | Some _ ->
                        ignore (Indexer.mark_stale t.conn ~path:file.vault_path)
                    | None ->
                        t.unindexed_documents <- t.unindexed_documents + 1)
                | Ok doc ->
                    let previous = Hashtbl.find_opt existing_tbl file.vault_path in
                    let unchanged =
                      (not force_all)
                      &&
                      match previous with
                      | Some (hash, _) when hash = doc.content_hash -> true
                      | _ -> false
                    in
                    if not unchanged then
                      match
                        Indexer.upsert_document t.conn
                          ~embedding_config:t.embedding_config ~now doc
                      with
                      | Error error ->
                          incr failed;
                          failures :=
                            (file.vault_path, Indexer.show_error error) :: !failures
                      | Ok () ->
                          sections := !sections + List.length doc.sections;
                          chunks := !chunks + List.length doc.search_chunks;
                          match previous with
                          | None -> incr added
                          | Some _ -> incr updated)
          in
          List.iter process_file files;
          let deleted = ref 0 in
          Hashtbl.iter
            (fun path _ ->
              if not (Hashtbl.mem seen path) then (
                ignore (Indexer.delete_document t.conn ~path);
                incr deleted))
            existing_tbl;
          (match Indexer.resolve_all_references t.conn with
          | Error error -> Error (Indexer.show_error error)
          | Ok () -> (
              match Indexer.read_generation t.conn with
              | Error error -> Error (Indexer.show_error error)
              | Ok generation -> (
                  match Indexer.bump_generation t.conn ~from_generation:generation with
                  | Error error -> Error (Indexer.show_error error)
                  | Ok generation ->
                      t.corpus_last_error <-
                        (match !failures with
                        | [] -> None
                        | (path, message) :: _ -> Some (path ^ ": " ^ message));
                      Ok
                        {
                          Indexer.documents_added = !added;
                          documents_updated = !updated;
                          documents_deleted = !deleted;
                          documents_failed = !failed;
                          documents_indexed = !added + !updated;
                          sections_indexed = !sections;
                          search_chunks_indexed = !chunks;
                          generation;
                          failures = List.rev !failures;
                        }))))

let startup_reconcile t =
  match structural_reconcile t ~force_all:true with
  | Error _ as error -> error
  | Ok _ ->
      t.ready <- true;
      Ok ()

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

let process_embeddings_once t ~bypass_quiet =
  match api_key () with
  | None ->
      t.worker.state <- Health.Unavailable;
      t.worker.last_error <- Some "OPENROUTER_API_KEY is not set"
  | Some _api_key -> (
      match t.http_client with
      | None ->
          t.worker.state <- Health.Unavailable;
          t.worker.last_error <- Some "HTTP client is not configured"
      | Some _http -> (
          let now = Time_util.now_unix () in
          match
            Indexer.pending_embeddings t.conn
              ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
              ~bypass_quiet:(bypass_quiet || t.worker.bypass_quiet)
              ~now
          with
          | Error error -> t.worker.last_error <- Some (Indexer.show_error error)
          | Ok [] ->
              t.worker.queue_size <- 0;
              t.worker.state <- Health.Idle;
              (match Indexer.embedding_coverage t.conn with
              | Ok (covered, total)
                when covered = total && total >= 0 && t.embedding_compatible -> (
                  match Indexer.read_generation t.conn with
                  | Ok generation ->
                      ignore
                        (Indexer.set_embedding_ready t.conn ~ready:true
                           ~generation:(Some generation))
                  | Error _ -> ())
              | _ -> ())
          | Ok pending ->
              t.worker.queue_size <- List.length pending;
              t.worker.state <- Health.Waiting;
              t.worker.next_batch_at <-
                Some
                  (Time_util.to_rfc3339
                     (now
                     +. float_of_int t.config.embedding.quiet_period_seconds))))

let run_sync_job t (job : Service_state.job) =
  let state = load_state () in
  let job =
    {
      job with
      state = Service_state.Running;
      started_at = Some (Time_util.now_unix ());
    }
  in
  let state =
    update_slot state Service_state.Sync (fun slot -> { slot with active = Some job })
  in
  save_state state;
  t.worker.bypass_quiet <- true;
  match structural_reconcile t ~force_all:true with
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
      save_state (finish_job (load_state ()) Service_state.Sync job)
  | Ok summary ->
      process_embeddings_once t ~bypass_quiet:true;
      let covered, total =
        match Indexer.embedding_coverage t.conn with
        | Ok value -> value
        | Error _ -> (0, 0)
      in
      let ready =
        match Indexer.read_meta t.conn with
        | Ok (_, _, _, ready) -> ready
        | Error _ -> false
      in
      let sync_summary =
        Service_state.Sync_summary
          {
            generation = summary.generation;
            documents_added = summary.documents_added;
            documents_updated = summary.documents_updated;
            documents_deleted = summary.documents_deleted;
            documents_failed = summary.documents_failed;
            embedded_chunks = covered;
            total_chunks = total;
          }
      in
      let job =
        if ready && covered = total then
          {
            job with
            state = Service_state.Completed;
            finished_at = Some (Time_util.now_unix ());
            generation = Some summary.generation;
            summary = Some sync_summary;
          }
        else
          {
            job with
            state = Service_state.Failed;
            finished_at = Some (Time_util.now_unix ());
            generation = Some summary.generation;
            summary = Some sync_summary;
            error =
              Some
                {
                  code = "embedding_incomplete";
                  message =
                    "sync completed structurally but embeddings are incomplete";
                  details =
                    Output.Json.Object
                      [
                        ("covered_chunks", Output.Json.Int covered);
                        ("total_chunks", Output.Json.Int total);
                      ];
                };
          }
      in
      save_state (finish_job (load_state ()) Service_state.Sync job)

let run_rebuild_job t (job : Service_state.job) =
  let state = load_state () in
  let job =
    { job with state = Service_state.Running; started_at = Some (Time_util.now_unix ()) }
  in
  let state =
    update_slot state Service_state.Rebuild (fun slot ->
        { slot with active = Some job })
  in
  save_state state;
  t.rebuild_in_progress <- true;
  t.ready <- false;
  let wipe =
    [
      "MATCH (c:SearchChunk) DETACH DELETE c";
      "MATCH (s:Section) DETACH DELETE s";
      "MATCH (b:Block) DETACH DELETE b";
      "MATCH (p:Property) DETACH DELETE p";
      "MATCH (r:Reference) DETACH DELETE r";
      "MATCH (o:OpaqueContent) DETACH DELETE o";
      "MATCH (d:Document) DETACH DELETE d";
      "MATCH (tag:Tag) DETACH DELETE tag";
      "MATCH (e:EmbeddingCache) DETACH DELETE e";
    ]
  in
  let rec wipe_all = function
    | [] -> Ok ()
    | statement :: rest -> (
        match Db.Connection.exec t.conn statement with
        | Error cause -> Error (Eta_ladybug.show_error cause)
        | Ok () -> wipe_all rest)
  in
  let result =
    match wipe_all wipe with
    | Error _ as error -> error
    | Ok () -> (
        match
          Db.Connection.exec t.conn
            ~params:[ Db.Param.string "hash" t.embedding_config.hash ]
            "MATCH (m:Meta {id: 'meta'}) SET m.corpus_generation = 0, m.embedding_ready = false, m.embedding_generation = NULL, m.embedding_config_hash = $hash"
        with
        | Error cause -> Error (Eta_ladybug.show_error cause)
        | Ok () ->
            t.embedding_compatible <- true;
            structural_reconcile t ~force_all:true)
  in
  t.rebuild_in_progress <- false;
  match result with
  | Error message ->
      t.ready <- false;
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
      save_state (finish_job (load_state ()) Service_state.Rebuild job)
  | Ok summary ->
      t.ready <- true;
      let queue_size =
        match
          Indexer.pending_embeddings t.conn
            ~quiet_period_seconds:t.config.embedding.quiet_period_seconds
            ~bypass_quiet:false ~now:(Time_util.now_unix ())
        with
        | Ok items -> List.length items
        | Error _ -> 0
      in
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
                   embedding_queue_size = queue_size;
                 });
        }
      in
      save_state (finish_job (load_state ()) Service_state.Rebuild job)

let run_maintenance_once t =
  with_lock t (fun () ->
      let state = load_state () in
      let candidates =
        [
          Option.map (fun job -> (Service_state.Rebuild, job)) state.rebuild.active;
          Option.map (fun job -> (Service_state.Sync, job)) state.sync.active;
        ]
        |> List.filter_map Fun.id
      in
      match
        List.find_opt
          (fun (_, (job : Service_state.job)) -> job.state = Service_state.Running)
          candidates
      with
      | Some (Service_state.Sync, job) -> run_sync_job t job
      | Some (Rebuild, job) -> run_rebuild_job t job
      | None -> (
          let accepted =
            candidates
            |> List.filter (fun (_, (job : Service_state.job)) ->
                   job.state = Service_state.Accepted)
            |> List.sort (fun (k1, j1) (k2, j2) ->
                   match
                     Float.compare j1.Service_state.accepted_at j2.accepted_at
                   with
                   | 0 -> (
                       match (k1, k2) with
                       | Service_state.Rebuild, Sync -> -1
                       | Sync, Rebuild -> 1
                       | _ -> 0)
                   | c -> c)
          in
          match accepted with
          | (Service_state.Sync, job) :: _ -> run_sync_job t job
          | (Rebuild, job) :: _ -> run_rebuild_job t job
          | [] -> ()))

let guard_query t =
  if t.rebuild_in_progress then
    Error
      (Error.make ~code:Error.Rebuild_in_progress
         ~message:"rebuild is in progress" ())
  else if not t.ready then
    Error
      (Error.make ~code:Error.Service_unavailable
         ~message:"service is not ready" ())
  else Ok ()

let search_handler t mode body =
  match guard_query t with
  | Error error -> error_response error
  | Ok () -> (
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
                  match filter with
                  | Error message ->
                      error_response
                        (Error.make ~code:Error.Invalid_request ~message ())
                  | Ok filter -> (
                      let covered, total =
                        match Indexer.embedding_coverage t.conn with
                        | Ok value -> value
                        | Error _ -> (0, 0)
                      in
                      let embedding_ready =
                        match Indexer.read_meta t.conn with
                        | Ok (_, _, _, ready) -> ready
                        | Error _ -> false
                      in
                      let provider_available = Option.is_some (api_key ()) in
                      let query_vec = None in
                      match
                        Search.search t.conn ~mode ~query ~top ~filter
                          ~query_vec ~embedding_ready
                          ~embedding_compatible:t.embedding_compatible
                          ~provider_available ~covered ~total
                          ~worker_state:
                            (Health.worker_state_to_string t.worker.state)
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

let handler t request =
  let method_ = String.uppercase_ascii request.Eta_http.Server.Request.method_ in
  let path = request.path in
  let respond f = Eta.Effect.pure f in
  match (method_, path) with
  | "GET", "/health" -> (
      match health t with
      | Error message ->
          respond
            (error_response
               (Error.make ~code:Error.Internal_error ~message ()))
      | Ok health -> respond (json_response (Health.to_json health)))
  | "POST", "/search" ->
      parse_json_body request
      |> Eta.Effect.map (fun body -> search_handler t Search.Bm25 body)
  | "POST", "/vsearch" ->
      parse_json_body request
      |> Eta.Effect.map (fun body -> search_handler t Search.Vector body)
  | "POST", "/query" ->
      parse_json_body request
      |> Eta.Effect.map (fun body -> search_handler t Search.Hybrid body)
  | "POST", "/sync" -> (
      match accept_sync t with
      | Error error -> respond (error_response error)
      | Ok job ->
          respond
            (json_response ~status:202
               (Output.Json.Object
                  [
                    ("kind", Output.Json.String "sync");
                    ("id", Output.Json.String job.id);
                    ( "state",
                      Output.Json.String
                        (match job.state with
                        | Service_state.Accepted -> "accepted"
                        | Service_state.Running -> "running"
                        | Service_state.Completed -> "completed"
                        | Service_state.Failed -> "failed") );
                  ])))
  | "POST", "/rebuild" -> (
      match accept_rebuild t with
      | Error error -> respond (error_response error)
      | Ok job ->
          respond
            (json_response ~status:202
               (Output.Json.Object
                  [
                    ("kind", Output.Json.String "rebuild");
                    ("id", Output.Json.String job.id);
                    ( "state",
                      Output.Json.String
                        (match job.state with
                        | Service_state.Accepted -> "accepted"
                        | Service_state.Running -> "running"
                        | Service_state.Completed -> "completed"
                        | Service_state.Failed -> "failed") );
                  ])))
  | "GET", path when String.starts_with ~prefix:"/sync/" path -> (
      let id = String.sub path 6 (String.length path - 6) in
      match job_status t ~kind:Sync ~id with
      | Error error -> respond (error_response error)
      | Ok job -> respond (json_response (Service_state.job_to_json job)))
  | "GET", path when String.starts_with ~prefix:"/rebuild/" path -> (
      let id = String.sub path 9 (String.length path - 9) in
      match job_status t ~kind:Rebuild ~id with
      | Error error -> respond (error_response error)
      | Ok job -> respond (json_response (Service_state.job_to_json job)))
  | "POST", "/note/show" ->
      parse_json_body request
      |> Eta.Effect.map (function
           | Error error -> error_response error
           | Ok body -> (
               match guard_query t with
               | Error error -> error_response error
               | Ok () -> (
                   match require_string_field body "ref" with
                   | Error error -> error_response error
                   | Ok ref_ -> (
                       match Note.show t.conn ~ref:ref_ with
                       | Error (Note.Api error) -> error_response error
                       | Error error ->
                           error_response
                             (Error.make ~code:Error.Internal_error
                                ~message:(Note.show_error error)
                                ())
                       | Ok record ->
                           json_response (Note.show_to_json record)))))
  | "POST", "/cypher" ->
      parse_json_body request
      |> Eta.Effect.map (function
           | Error error -> error_response error
           | Ok body -> (
               match guard_query t with
               | Error error -> error_response error
               | Ok () -> (
                   match require_string_field body "query" with
                   | Error error -> error_response error
                   | Ok cypher ->
                       let params =
                         match json_field "params" body with
                         | None | Some Output.Json.Null -> []
                         | Some (Output.Json.Object fields) ->
                             List.map
                               (fun (name, value) ->
                                 match value with
                                 | Output.Json.Null -> Db.Param.null name
                                 | Bool v -> Db.Param.bool name v
                                 | Int v -> Db.Param.int name (Int64.of_int v)
                                 | Float v -> Db.Param.float name v
                                 | String v -> Db.Param.string name v
                                 | other ->
                                     Db.Param.string name
                                       (Output.Json.to_string other))
                               fields
                         | Some _ -> []
                       in
                       (match Cypher.query t.conn ~cypher ~params with
                       | Error (Cypher.Api error) -> error_response error
                       | Error error ->
                           error_response
                             (Error.make ~code:Error.Internal_error
                                ~message:(Cypher.show_error error)
                                ())
                       | Ok rows -> json_response (Output.Json.List rows)))))
  | "POST", "/graph/links"
  | "POST", "/graph/backlinks"
  | "POST", "/graph/neighborhood" ->
      let op = path in
      parse_json_body request
      |> Eta.Effect.map (function
           | Error error -> error_response error
           | Ok body -> (
               match guard_query t with
               | Error error -> error_response error
               | Ok () -> (
                   match require_string_field body "ref" with
                   | Error error -> error_response error
                   | Ok ref_ -> (
                       match Note.show t.conn ~ref:ref_ with
                       | Error (Note.Api error) -> error_response error
                       | Error error ->
                           error_response
                             (Error.make ~code:Error.Internal_error
                                ~message:(Note.show_error error)
                                ())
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
                                 let depth =
                                   match
                                     optional_positive_int body "depth"
                                       ~default:1
                                   with
                                   | Ok depth -> depth
                                   | Error _ -> 1
                                 in
                                 Graph_query.neighborhood t.conn
                                   ~document_path:record.path ~depth
                           in
                           match result with
                           | Error (Graph_query.Api error) ->
                               error_response error
                           | Error error ->
                               error_response
                                 (Error.make ~code:Error.Internal_error
                                    ~message:(Graph_query.show_error error)
                                    ())
                           | Ok rows ->
                               json_response (Output.Json.List rows))))))
  | "POST", "/graph/tagged" ->
      parse_json_body request
      |> Eta.Effect.map (function
           | Error error -> error_response error
           | Ok body -> (
               match guard_query t with
               | Error error -> error_response error
               | Ok () -> (
                   match require_string_field body "tag" with
                   | Error error -> error_response error
                   | Ok tag -> (
                       match Graph_query.tagged t.conn ~tag with
                       | Error (Graph_query.Api error) -> error_response error
                       | Error error ->
                           error_response
                             (Error.make ~code:Error.Internal_error
                                ~message:(Graph_query.show_error error)
                                ())
                       | Ok rows -> json_response (Output.Json.List rows)))))
  | "POST", "/graph/orphans" ->
      parse_json_body request
      |> Eta.Effect.map (function
           | Error error -> error_response error
           | Ok _ -> (
               match guard_query t with
               | Error error -> error_response error
               | Ok () -> (
                   match Graph_query.orphans t.conn with
                   | Error (Graph_query.Api error) -> error_response error
                   | Error error ->
                       error_response
                         (Error.make ~code:Error.Internal_error
                            ~message:(Graph_query.show_error error)
                            ())
                   | Ok rows -> json_response (Output.Json.List rows))))
  | _ ->
      respond
        (error_response
           (Error.make ~code:Error.Not_found ~message:"route not found" ()))
