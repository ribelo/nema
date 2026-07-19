type worker_snapshot = {
  mutable state : Health.worker_state;
  mutable queue_size : int;
  mutable next_batch_at : string option;
  mutable last_error : string option;
  mutable bypass_quiet : bool;
}

type effect_runner = {
  run : 'a. ('a, string) Eta.Effect.t -> ('a, string) result;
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
  unindexed : (string, string) Hashtbl.t;
  mutable corpus_last_error : string option;
  mutable vault_unavailable : bool;
  mutable watcher_status : string;
  mutable watcher_last_event_at : string option;
  mutable watcher_last_error : string option;
  worker : worker_snapshot;
  mutable http_client : Eta_http.Client.t option;
  mutable effect_runner : effect_runner option;
  gate : Gate.t;
  jobs_mutex : Mutex.t;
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
    unindexed = Hashtbl.create 16;
    corpus_last_error = None;
    vault_unavailable = false;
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
    effect_runner = None;
    gate = Gate.create ();
    jobs_mutex = Mutex.create ();
  }

let set_http_client t client = t.http_client <- Some client
let ready t = t.ready
let instance_id t = t.instance_id
let base_url t = t.base_url
let pid t = t.pid

let with_jobs t f =
  Mutex.lock t.jobs_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock t.jobs_mutex) f

let set_effect_runner t runner = t.effect_runner <- Some runner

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
    ~unindexed_documents:(Hashtbl.length t.unindexed)
    ~corpus_last_error:t.corpus_last_error
    ~vault_unavailable:t.vault_unavailable ()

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
  with_jobs t (fun () ->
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


type pending_change =
  | Upsert of Project.t
  | Mark_stale of string * string
  | Delete of string
  | Unindexed of string * string

let structural_reconcile t ~force_reparse ?(hold_gate = true) () =
  let vault = Vault.make t.config.vault in
  match Vault.walk vault with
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
          let changes = ref [] in
          let failures = ref [] in
          let added = ref 0 in
          let updated = ref 0 in
          let failed = ref 0 in
          let sections = ref 0 in
          let chunks = ref 0 in
          (* Phase 1: pure IO + parse outside publication gate. *)
          List.iter
            (fun (file : Vault.file) ->
              Hashtbl.replace seen file.vault_path ();
              match Vault.read_file vault ~vault_path:file.vault_path with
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
                  let content_hash = Ids.content_hash source in
                  let previous = Hashtbl.find_opt existing_tbl file.vault_path in
                  let unchanged =
                    match previous with
                    | Some (hash, _) when hash = content_hash -> true
                    | _ -> false
                  in
                  if unchanged && not force_reparse then ()
                  else
                    match
                      Project.of_source ~path:file.vault_path ~source
                        ~embedding_config:t.embedding_config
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
          (* Phase 2: publish atomically under exclusive gate. *)
          let publish body = if hold_gate then Gate.with_write t.gate body else body () in
          publish (fun () ->
              match
                Indexer.publish_with_transaction t.conn (fun conn ->
                    let rec apply = function
                      | [] -> Ok ()
                      | Upsert doc :: rest -> (
                          match
                            Indexer.upsert_document conn
                              ~embedding_config:t.embedding_config ~now doc
                          with
                          | Error error ->
                              Error
                                (Eta_ladybug.Invalid_value
                                   (Indexer.show_error error))
                          | Ok () -> apply rest)
                      | Mark_stale (path, _) :: rest -> (
                          match Indexer.mark_stale conn ~path with
                          | Error error ->
                              Error
                                (Eta_ladybug.Invalid_value
                                   (Indexer.show_error error))
                          | Ok () -> apply rest)
                      | Delete path :: rest -> (
                          match Indexer.delete_document conn ~path with
                          | Error error ->
                              Error
                                (Eta_ladybug.Invalid_value
                                   (Indexer.show_error error))
                          | Ok () -> apply rest)
                      | Unindexed _ :: rest -> apply rest
                    in
                    match apply (List.rev !changes) with
                    | Error _ as error -> error
                    | Ok () -> (
                        match Indexer.resolve_all_references conn with
                        | Error error ->
                            Error
                              (Eta_ladybug.Invalid_value
                                 (Indexer.show_error error))
                        | Ok () -> (
                            match Indexer.read_generation conn with
                            | Error error ->
                                Error
                                  (Eta_ladybug.Invalid_value
                                     (Indexer.show_error error))
                            | Ok generation ->
                                if !changes = [] then Ok generation
                                else
                                  match
                                    Indexer.bump_generation conn
                                      ~from_generation:generation
                                  with
                                  | Error error ->
                                      Error
                                        (Eta_ladybug.Invalid_value
                                           (Indexer.show_error error))
                                  | Ok generation -> Ok generation)))
              with
              | Error (Indexer.Db_error { cause; _ }) ->
                  Error (Eta_ladybug.show_error cause)
              | Error error -> Error (Indexer.show_error error)
              | Ok generation ->
                  (* Refresh unindexed tracking from this pass. *)
                  Hashtbl.clear t.unindexed;
                  List.iter
                    (function
                      | Unindexed (path, message) | Mark_stale (path, message)
                        ->
                          Hashtbl.replace t.unindexed path message
                      | _ -> ())
                    !changes;
                  t.corpus_last_error <-
                    (match !failures with
                    | [] -> None
                    | (path, message) :: _ -> Some (path ^ ": " ^ message));
                  Ok
                    {
                      Indexer.documents_added = !added;
                      documents_updated = !updated;
                      documents_deleted = deleted;
                      documents_failed = !failed;
                      documents_indexed = !added + !updated;
                      sections_indexed = !sections;
                      search_chunks_indexed = !chunks;
                      generation;
                      failures = List.rev !failures;
                    })

let startup_reconcile t =
  match structural_reconcile t ~force_reparse:false () with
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

let rec process_embeddings_once t ~bypass_quiet =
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
  | Some api_key, Some http, Some { run = runner } -> (
      let now = Time_util.now_unix () in
      let in_backoff =
        match t.worker.next_batch_at with
        | Some ts -> (
            match Time_util.of_rfc3339 ts with
            | Ok when_ ->
                when_ > now && (not bypass_quiet) && not t.worker.bypass_quiet
            | Error _ -> false)
        | None -> false
      in
      if in_backoff then t.worker.state <- Health.Backoff
      else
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
          t.worker.bypass_quiet <- false;
          ignore
            (Gate.with_write t.gate (fun () ->
                 match Indexer.embedding_coverage t.conn with
                 | Ok (covered, total)
                   when covered = total && total >= 0 && t.embedding_compatible ->
                     (match Indexer.read_generation t.conn with
                     | Ok generation ->
                         Indexer.set_embedding_ready t.conn ~ready:true
                           ~generation:(Some generation)
                     | Error _ as error -> error)
                 | Ok _ -> Ok ()
                 | Error _ as error -> error))
      | Ok pending ->
          t.worker.queue_size <- List.length pending;
          let rec take n = function
            | [] -> []
            | _ when n <= 0 -> []
            | x :: xs -> x :: take (n - 1) xs
          in
          let batch = take 32 pending in
          let texts = List.map (fun (_, _, text) -> text) batch in
          t.worker.state <- Health.Running;
          let effect =
            Query_embed.embed_many ~http ~api_key t.embedding_config texts
            |> Eta.Effect.map_error (function
                 | Query_embed.Embedding_error message -> message)
          in
          match runner effect with
          | Error message ->
              t.worker.state <- Health.Backoff;
              t.worker.last_error <- Some message;
              t.worker.next_batch_at <-
                Some (Time_util.to_rfc3339 (now +. 300.))
          | Ok vectors ->
              let items =
                List.map2
                  (fun (id, key, _) vector -> (id, key, vector))
                  batch vectors
              in
              (match
                 Gate.with_write t.gate (fun () ->
                     Indexer.publish_with_transaction t.conn (fun conn ->
                         match
                           Indexer.publish_embeddings conn
                             ~embedding_config:t.embedding_config ~items
                         with
                         | Ok () -> Ok ()
                         | Error error ->
                             Error
                               (Eta_ladybug.Invalid_value
                                  (Indexer.show_error error))))
               with
              | Error error ->
                  t.worker.state <- Health.Backoff;
                  t.worker.last_error <- Some (Indexer.show_error error)
              | Ok () ->
                  t.worker.state <- Health.Idle;
                  t.worker.last_error <- None;
                  if bypass_quiet || t.worker.bypass_quiet then
                    process_embeddings_once t ~bypass_quiet))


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
      if ready && covered = total then
        let job =
          {
            job with
            state = Service_state.Completed;
            finished_at = Some (Time_util.now_unix ());
            generation = Some summary.generation;
            summary = Some sync_summary;
          }
        in
        save_state (finish_job (load_state ()) Service_state.Sync job)
      else
        (* Keep Sync running until embeddings become complete. *)
        let job =
          {
            job with
            state = Service_state.Running;
            generation = Some summary.generation;
            summary = Some sync_summary;
          }
        in
        let state =
          update_slot (load_state ()) Service_state.Sync (fun slot ->
              { slot with active = Some job })
        in
        save_state state

let rec remove_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
      Sys.readdir path
      |> Array.iter (fun name -> remove_path (Filename.concat path name));
      Unix.rmdir path
  | _ -> Unix.unlink path

let recreate_database t =
  let path = Paths.database_path () in
  ignore (Db.Connection.close t.conn);
  let dir = Filename.dirname path in
  let base = Filename.basename path in
  if Sys.file_exists dir then
    Sys.readdir dir
    |> Array.iter (fun name ->
           if name = base || String.starts_with ~prefix:(base ^ ".") name then
             remove_path (Filename.concat dir name));
  match
    Db.open_fresh ~path ~embedding_config:t.embedding_config
  with
  | Error error -> Error (Db.show_error error)
  | Ok conn ->
      t.conn <- conn;
      t.embedding_compatible <- true;
      Ok ()

let run_rebuild_job t (job : Service_state.job) =
  let state = load_state () in
  let job =
    {
      job with
      state = Service_state.Running;
      started_at = Some (Time_util.now_unix ());
    }
  in
  let state =
    update_slot state Service_state.Rebuild (fun slot ->
        { slot with active = Some job })
  in
  save_state state;
  t.rebuild_in_progress <- true;
  t.ready <- false;
  let result =
    (* Preflight: Vault must be enumerable before destroying DB. *)
    let vault = Vault.make t.config.vault in
    match Vault.walk vault with
    | Error error -> Error (Vault.show_error error)
    | Ok _ ->
        Gate.with_write t.gate (fun () ->
            match recreate_database t with
            | Error _ as error -> error
            | Ok () ->
                structural_reconcile t ~force_reparse:true ~hold_gate:false ())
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
            ~bypass_quiet:true ~now:(Time_util.now_unix ())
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
  with_jobs t (fun () ->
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
      | Some (Service_state.Sync, job) ->
          (* Resume/continue Sync embedding demand. *)
          t.worker.bypass_quiet <- true;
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
          if ready && covered = total then
            let summary =
              match job.summary with
              | Some (Service_state.Sync_summary s) ->
                  Service_state.Sync_summary
                    {
                      s with
                      embedded_chunks = covered;
                      total_chunks = total;
                      generation = Option.value job.generation ~default:s.generation;
                    }
              | _ ->
                  Service_state.Sync_summary
                    {
                      generation = Option.value job.generation ~default:0L;
                      documents_added = 0;
                      documents_updated = 0;
                      documents_deleted = 0;
                      documents_failed = 0;
                      embedded_chunks = covered;
                      total_chunks = total;
                    }
            in
            let finished =
              {
                job with
                state = Service_state.Completed;
                finished_at = Some (Time_util.now_unix ());
                summary = Some summary;
              }
            in
            save_state
              (finish_job (load_state ()) Service_state.Sync finished)
          else ()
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
                  | Ok filter ->
                      Gate.with_read t.gate (fun () ->
                          let covered, total =
                            match Indexer.embedding_coverage t.conn with
                            | Ok value -> value
                            | Error _ -> (0, 0)
                          in
                          let embedding_ready, embedding_generation, corpus_generation =
                            match Indexer.read_meta t.conn with
                            | Ok (generation, _hash, eg, ready) ->
                                (ready, eg, generation)
                            | Error _ -> (false, None, 0L)
                          in
                          let embedding_ready =
                            embedding_ready
                            &&
                            match embedding_generation with
                            | Some g -> Int64.equal g corpus_generation
                            | None -> false
                          in
                          let has_key = Option.is_some (api_key ()) in
                          let needs_vector =
                            match mode with
                            | Search.Bm25 -> false
                            | Search.Vector | Search.Hybrid -> true
                          in
                          (* Precondition order: rebuild/service already gated.
                             Then rebuild_required, provider_unavailable, embedding_incomplete. *)
                          if needs_vector && not t.embedding_compatible then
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
                          else if needs_vector && not embedding_ready then
                            error_response
                              (Error.make ~code:Error.Embedding_incomplete
                                 ~message:"embedding coverage is incomplete"
                                 ~details:
                                   (Output.Json.Object
                                      [
                                        ("covered_chunks", Output.Json.Int covered);
                                        ("total_chunks", Output.Json.Int total);
                                        ( "worker_state",
                                          Output.Json.String
                                            (Health.worker_state_to_string
                                               t.worker.state) );
                                      ])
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
                                      |> Eta.Effect.map_error (function
                                           | Query_embed.Embedding_error message ->
                                               message)
                                    in
                                    match run effect with
                                    | Ok vector -> (Some vector, true)
                                    | Error message ->
                                        ( None,
                                          false ))
                                | _ -> (None, false))
                          in
                          if needs_vector && not provider_available then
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
                          else
                          match
                            Search.search t.conn ~mode ~query ~top ~filter
                              ~query_vec ~embedding_ready
                              ~embedding_compatible:t.embedding_compatible
                              ~provider_available:true ~covered ~total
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

let with_json_body request f =
  parse_json_body request |> Eta.Effect.map f

let handler t request =
  let method_ = String.uppercase_ascii request.Eta_http.Server.Request.method_ in
  let path = request.path in
  let respond x = Eta.Effect.pure x in
  match (method_, path) with
  | "GET", "/health" ->
      respond
        (match Gate.with_read t.gate (fun () -> health t) with
        | Error message ->
            error_response (Error.make ~code:Error.Internal_error ~message ())
        | Ok health -> json_response (Health.to_json health))
  | "POST", "/search" ->
      with_json_body request (fun body -> search_handler t Search.Bm25 body)
  | "POST", "/vsearch" ->
      with_json_body request (fun body -> search_handler t Search.Vector body)
  | "POST", "/query" ->
      with_json_body request (fun body -> search_handler t Search.Hybrid body)
  | "POST", "/sync" ->
      respond
        (match accept_sync t with
        | Error error -> error_response error
        | Ok job -> accept_job_response ~kind:"sync" job)
  | "POST", "/rebuild" ->
      respond
        (match accept_rebuild t with
        | Error error -> error_response error
        | Ok job -> accept_job_response ~kind:"rebuild" job)
  | "GET", path when String.starts_with ~prefix:"/sync/" path ->
      let id = String.sub path 6 (String.length path - 6) in
      respond
        (match job_status t ~kind:Service_state.Sync ~id with
        | Error error -> error_response error
        | Ok job -> json_response (Service_state.job_to_json job))
  | "GET", path when String.starts_with ~prefix:"/rebuild/" path ->
      let id = String.sub path 9 (String.length path - 9) in
      respond
        (match job_status t ~kind:Service_state.Rebuild ~id with
        | Error error -> error_response error
        | Ok job -> json_response (Service_state.job_to_json job))
  | "POST", "/note/show" ->
      with_json_body request (function
        | Error error -> error_response error
        | Ok body -> (
            match guard_query t with
            | Error error -> error_response error
            | Ok () -> (
                match require_string_field body "ref" with
                | Error error -> error_response error
                | Ok ref_ ->
                    Gate.with_read t.gate (fun () ->
                        match Note.show t.conn ~ref:ref_ with
                        | Error (Note.Api error) -> error_response error
                        | Error error ->
                            error_response
                              (Error.make ~code:Error.Internal_error
                                 ~message:(Note.show_error error)
                                 ())
                        | Ok record -> json_response (Note.show_to_json record)))))
  | "POST", "/cypher" ->
      with_json_body request (function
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
                    Gate.with_read t.gate (fun () ->
                        match Cypher.query t.conn ~cypher ~params with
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
      with_json_body request (function
        | Error error -> error_response error
        | Ok body -> (
            match guard_query t with
            | Error error -> error_response error
            | Ok () -> (
                match require_string_field body "ref" with
                | Error error -> error_response error
                | Ok ref_ ->
                    Gate.with_read t.gate (fun () ->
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
                              | _ -> (
                                  match
                                    optional_positive_int body "depth" ~default:1
                                  with
                                  | Error error -> Error (Graph_query.Api error)
                                  | Ok depth ->
                                      Graph_query.neighborhood t.conn
                                        ~document_path:record.path ~depth)
                            in
                            match result with
                            | Error (Graph_query.Api error) -> error_response error
                            | Error error ->
                                error_response
                                  (Error.make ~code:Error.Internal_error
                                     ~message:(Graph_query.show_error error)
                                     ())
                            | Ok rows ->
                                json_response (Output.Json.List rows))))))
  | "POST", "/graph/tagged" ->
      with_json_body request (function
        | Error error -> error_response error
        | Ok body -> (
            match guard_query t with
            | Error error -> error_response error
            | Ok () -> (
                match require_string_field body "tag" with
                | Error error -> error_response error
                | Ok tag ->
                    Gate.with_read t.gate (fun () ->
                        match Graph_query.tagged t.conn ~tag with
                        | Error (Graph_query.Api error) -> error_response error
                        | Error error ->
                            error_response
                              (Error.make ~code:Error.Internal_error
                                 ~message:(Graph_query.show_error error)
                                 ())
                        | Ok rows -> json_response (Output.Json.List rows)))))
  | "POST", "/graph/orphans" ->
      with_json_body request (function
        | Error error -> error_response error
        | Ok _ -> (
            match guard_query t with
            | Error error -> error_response error
            | Ok () ->
                Gate.with_read t.gate (fun () ->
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
