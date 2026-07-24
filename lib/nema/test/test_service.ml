open Nema
module Paths = Nema__Paths
module Service_state = Nema__Service_state

let release_db_lock fd =
  match Paths.release_db_lock fd with
  | Ok () -> ()
  | Error message -> Alcotest.fail message

let temp_dir prefix =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path

let write_file path contents =
  Out_channel.with_open_bin path (fun oc -> output_string oc contents)

let with_db f =
  let dir = temp_dir "nema-db" in
  let path = Filename.concat dir "db" in
  let embedding =
    Embedding_config.openrouter ~model:"test-model" ~dimensions:8
  in
  match Db.open_fresh ~path ~embedding_config:embedding with
  | Error error -> Alcotest.fail (Db.show_error error)
  | Ok conn ->
      Fun.protect
        ~finally:(fun () ->
          Db.close_connection conn;
          let rec rm p =
            match Unix.lstat p with
            | exception _ -> ()
            | { st_kind = S_DIR; _ } ->
                Sys.readdir p
                |> Array.iter (fun n -> rm (Filename.concat p n));
                (try Unix.rmdir p with _ -> ())
            | _ -> (try Unix.unlink p with _ -> ())
          in
          rm dir)
        (fun () -> f conn embedding)

let run_eta_effect : type a error.
    (a, error) Eta.Effect.t -> (a, error) result =
 fun effect ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let runtime = Eta_eio.Runtime.create ~sw ~clock () in
  match Eta.Runtime.run runtime effect with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error cause -> (
      match Eta.Exit.to_result (Eta.Exit.Error cause) with
      | Some result -> result
      | None -> failwith "I/O effect failed")

let test_embedding_config =
  Embedding_config.openrouter ~model:"test-model" ~dimensions:8

let test_publish_structural conn ~embedding_config ~changes ~tag_displays
    ~force_generation_bump =
  run_eta_effect
    (Nema__Corpus_store.publish_structural conn ~embedding_config
       ~now:(Time_util.now_unix ()) ~changes ~tag_displays
       ~force_generation_bump)
  |> Result.map fst

let test_upsert_document conn ~embedding_config ~now:_ document =
  test_publish_structural conn ~embedding_config
    ~changes:[ Nema__Corpus_store.Upsert document ] ~tag_displays:[]
    ~force_generation_bump:false
  |> Result.map ignore

let test_resolve_all_references conn =
  test_publish_structural conn ~embedding_config:test_embedding_config ~changes:[]
    ~tag_displays:[] ~force_generation_bump:false
  |> Result.map ignore

let test_mark_stale conn ~path =
  test_publish_structural conn ~embedding_config:test_embedding_config
    ~changes:[ Nema__Corpus_store.Mark_stale path ] ~tag_displays:[]
    ~force_generation_bump:false
  |> Result.map ignore

let test_delete_document conn ~path =
  test_publish_structural conn ~embedding_config:test_embedding_config
    ~changes:[ Nema__Corpus_store.Delete path ] ~tag_displays:[]
    ~force_generation_bump:false
  |> Result.map ignore

let test_reconcile_tag_displays conn tag_displays =
  test_publish_structural conn ~embedding_config:test_embedding_config ~changes:[]
    ~tag_displays ~force_generation_bump:false
  |> Result.map ignore

let test_bump_generation conn ~from_generation =
  match Nema__Corpus_store.read_generation conn with
  | Error _ as error -> error
  | Ok current when not (Int64.equal current from_generation) ->
      Error
        (Nema__Corpus_store.File_error
           (Printf.sprintf "generation changed: expected %Ld, got %Ld"
              from_generation current))
  | Ok _ ->
      test_publish_structural conn ~embedding_config:test_embedding_config
        ~changes:[] ~tag_displays:[] ~force_generation_bump:true

let show_note conn ~ref = run_eta_effect (Note.show conn ~ref)

let graph_target_json = function
  | Graph_query.Unresolved -> Output.Json.Null
  | Document document_path ->
      Output.Json.Object [ ("document_path", Output.Json.String document_path) ]
  | Section { document_path; section_id } ->
      Output.Json.Object
        [
          ("document_path", Output.Json.String document_path);
          ("section_id", Output.Json.String section_id);
        ]
  | Block { document_path; block_id } ->
      Output.Json.Object
        [
          ("document_path", Output.Json.String document_path);
          ("block_id", Output.Json.String block_id);
        ]

let graph_link_json (row : Graph_query.link) =
  Output.Json.Object
    [
      ("reference_id", Output.Json.String row.reference_id);
      ("kind", Output.Json.String row.kind);
      ("raw_target", Output.Json.String row.raw_target);
      ("resolved", Output.Json.Bool (row.target <> Graph_query.Unresolved));
      ("target", graph_target_json row.target);
    ]

let graph_backlink_json (row : Graph_query.backlink) =
  Output.Json.Object
    [
      ("reference_id", Output.Json.String row.reference_id);
      ("kind", Output.Json.String row.kind);
      ("source_document_path", Output.Json.String row.source_document_path);
    ]

let graph_tagged_json (row : Graph_query.tagged) =
  Output.Json.Object
    [
      ("document_path", Output.Json.String row.document_path);
      ("tag", Output.Json.String row.tag);
    ]

let graph_orphan_json (row : Graph_query.orphan) =
  Output.Json.Object
    [ ("document_path", Output.Json.String row.document_path) ]

let graph_neighbor_json (row : Graph_query.neighbor) =
  Output.Json.Object
    [
      ("document_path", Output.Json.String row.document_path);
      ("distance", Output.Json.Int row.distance);
    ]

let graph_links conn ~document_path =
  run_eta_effect (Graph_query.links conn ~document_path)
  |> Result.map (List.map graph_link_json)
let graph_backlinks conn ~document_path =
  run_eta_effect (Graph_query.backlinks conn ~document_path)
  |> Result.map (List.map graph_backlink_json)
let graph_tagged conn ~tag =
  run_eta_effect (Graph_query.tagged conn ~tag)
  |> Result.map (List.map graph_tagged_json)
let graph_orphans conn =
  run_eta_effect (Graph_query.orphans conn)
  |> Result.map (List.map graph_orphan_json)
let graph_neighborhood conn ~document_path ~depth =
  run_eta_effect (Graph_query.neighborhood conn ~document_path ~depth)
  |> Result.map (List.map graph_neighbor_json)
let vault_read_file vault ~vault_path =
  run_eta_effect (Vault.read_file vault ~vault_path)
let vault_walk vault = run_eta_effect (Vault.walk vault)

let publish_embeddings conn ~embedding_config ~items =
  match Nema__Corpus_store.read_meta conn with
  | Error _ as error -> error
  | Ok meta -> (
      match
        run_eta_effect
          (Nema__Corpus_store.publish_embedding_batch conn ~embedding_config
             ~generation_at_prepare:meta.corpus_generation ~items)
      with
      | Error _ as error -> error
      | Ok Nema__Corpus_store.Published -> Ok ()
      | Ok Superseded ->
          Error
            (Nema__Corpus_store.File_error
               "test embedding publication was unexpectedly superseded"))

let test_publish_embedding_state conn state =
  run_eta_effect (Nema__Corpus_store.publish_embedding_state conn state)

let test_read_document_hashes conn =
  run_eta_effect (Nema__Corpus_store.read_document_hashes conn)

let test_verify_embedding_ready conn ~expected_config_hash =
  run_eta_effect
    (Nema__Corpus_store.verify_embedding_ready conn ~expected_config_hash)

let test_pending_embeddings conn ~quiet_period_seconds ~bypass_quiet ~now =
  run_eta_effect
    (Nema__Corpus_store.pending_embeddings conn ~quiet_period_seconds
       ~bypass_quiet ~now)

let test_queued_embedding_demand conn ~quiet_period_seconds ~now =
  run_eta_effect
    (Nema__Corpus_store.queued_embedding_demand conn ~quiet_period_seconds ~now)

let search conn ~mode ~query ~top ~filter ~query_vec ~embedding_ready
    ~embedding_compatible ~provider_available ~covered ~total ~worker_state
    ~next_batch_at =
  let diagnostics : Search.embedding_diagnostics =
    {
      covered;
      total;
      worker_state =
        (match worker_state with
        | "idle" -> Search.Worker_idle
        | "waiting" -> Worker_waiting
        | "running" -> Worker_running
        | "backoff" -> Worker_backoff
        | "unavailable" -> Worker_unavailable
        | state -> invalid_arg ("unknown test worker state: " ^ state));
      next_batch_at;
    }
  in
  let input =
    if not embedding_compatible then Search.Vector_incompatible
    else if not provider_available then
      Search.Vector_provider_unavailable (diagnostics, None)
    else if (not embedding_ready) || covered <> total then
      Search.Vector_incomplete diagnostics
    else
      match query_vec with
      | Some vector -> Search.Vector_ready { vector; total }
      | None -> Search.Vector_provider_unavailable (diagnostics, None)
  in
  let plan =
    match mode with
    | Search.Bm25 -> Search.Bm25_plan
    | Search.Vector -> Search.Vector_plan input
    | Search.Hybrid -> Search.Hybrid_plan input
  in
  run_eta_effect (Search.search conn ~plan ~query ~top ~filter)

let test_index_and_bm25 () =
  with_db (fun conn embedding ->
      let source =
        "# Note\n\nunique_token_xyz appears here for search.\n"
      in
      match
        Project.of_source ~path:"notes/a.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> (
              match test_resolve_all_references conn with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> (
                  match Nema__Corpus_store.read_generation conn with
                  | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                  | Ok gen -> (
                      match test_bump_generation conn ~from_generation:gen with
                      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                      | Ok _ -> (
                          match
                            search conn ~mode:Search.Bm25
                              ~query:"unique_token_xyz" ~top:5 ~filter:None
                              ~query_vec:None ~embedding_ready:false
                              ~embedding_compatible:true ~provider_available:false
                              ~covered:0 ~total:1 ~worker_state:"idle"
                              ~next_batch_at:None
                          with
                          | Error e -> Alcotest.fail (Search.show_error e)
                          | Ok [] -> Alcotest.fail "expected BM25 hit"
                          | Ok (hit :: _) ->
                              Alcotest.(check string)
                                "path" "notes/a.md" hit.document_path))))))

let test_note_show_defers_database_read_until_run () =
  with_db (fun conn embedding ->
      let effect = Note.show conn ~ref:"late.md" in
      let document =
        match
          Project.of_source ~path:"late.md"
            ~source:"# Late\n\nvisible after construction\n"
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document -> document
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      match run_eta_effect effect with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok note -> Alcotest.(check string) "late note" "late.md" note.path)

let test_search_defers_database_read_until_run () =
  with_db (fun conn embedding ->
      let effect =
        Search.search conn ~plan:Search.Bm25_plan ~query:"late_search_token"
          ~top:5 ~filter:None
      in
      let document =
        match
          Project.of_source ~path:"late-search.md"
            ~source:"# Late search\n\nlate_search_token\n"
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document -> document
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      match run_eta_effect effect with
      | Error error -> Alcotest.fail (Search.show_error error)
      | Ok (hit :: _) ->
          Alcotest.(check string) "late search hit" "late-search.md"
            hit.Search.document_path
      | Ok [] -> Alcotest.fail "expected late search hit")

let test_graph_query_defers_database_read_until_run () =
  with_db (fun conn embedding ->
      let effect = Graph_query.tagged conn ~tag:"late-graph" in
      let document =
        match
          Project.of_source ~path:"late-graph.md"
            ~source:"# Late graph\n\n#late-graph\n"
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document -> document
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      match run_eta_effect effect with
      | Error error -> Alcotest.fail (Graph_query.show_error error)
      | Ok [] -> Alcotest.fail "expected late tagged document"
      | Ok rows ->
          Alcotest.(check bool)
            "late graph row" true
            (List.exists
               (fun (row : Graph_query.tagged) ->
                 String.equal row.document_path "late-graph.md")
               rows))

let test_search_rejects_corrupt_hydration_row () =
  with_db (fun conn embedding ->
      let source = "# Corrupt\n\nunique_corrupt_search_row\n" in
      let document =
        match
          Project.of_source ~path:"corrupt.md" ~source
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document -> document
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      (match
         Db.Connection.exec conn
           "MATCH (d:Document {path: 'corrupt.md'}) SET d.state = 'corrupt'"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      match
        search conn ~mode:Search.Bm25
          ~query:"unique_corrupt_search_row" ~top:5 ~filter:None ~query_vec:None
          ~embedding_ready:false ~embedding_compatible:true
          ~provider_available:false ~covered:0 ~total:1 ~worker_state:"idle"
          ~next_batch_at:None
      with
      | Error (Search.Invalid_value message) ->
          Alcotest.(check string)
            "error identifies corrupt document state"
            "Document corrupt.md has invalid state \"corrupt\"" message
      | Error error -> Alcotest.fail (Search.show_error error)
      | Ok _ -> Alcotest.fail "corrupt hydration row must fail the search")

let test_verify_config_mismatch () =
  with_db (fun conn _embedding ->
      match
        test_verify_embedding_ready conn ~expected_config_hash:"not-the-hash"
      with
      | Ok _ -> Alcotest.fail "expected config mismatch"
      | Error _ -> ())

let test_embedding_verify_incomplete () =
  with_db (fun conn embedding ->
      let source = "# N\n\nbody\n" in
      match
        Project.of_source ~path:"n.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> (
              match
                test_verify_embedding_ready conn
                  ~expected_config_hash:embedding.hash
              with
              | Ok _ -> Alcotest.fail "expected incomplete embeddings"
              | Error _ ->
                  match Nema__Corpus_store.embedding_coverage conn with
                  | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                  | Ok (covered, total) ->
                      Alcotest.(check int) "covered" 0 covered;
                      Alcotest.(check bool) "has chunks" true (total > 0))))

let test_embedding_verify_requires_matching_cache_rows () =
  with_db (fun conn embedding ->
      let doc =
        match
          Project.of_source ~path:"verify-cache.md"
            ~source:"body\n" ~embedding_config:embedding
        with
        | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:1_700_000_000. doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let chunk =
        match doc.search_chunks with
        | chunk :: _ -> chunk
        | [] -> Alcotest.fail "missing SearchChunk"
      in
      let vector = [ 0.1; 0.2; 0.3; 0.4; 0.5; 0.6; 0.7; 0.8 ] in
      (match
         publish_embeddings conn ~embedding_config:embedding
           ~items:[ (chunk.id, chunk.embedding_key, vector) ]
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let verify label should_succeed =
        match
          test_verify_embedding_ready conn
            ~expected_config_hash:embedding.hash
        with
        | Ok _ when should_succeed -> ()
        | Error _ when not should_succeed -> ()
        | Ok _ -> Alcotest.fail (label ^ " was accepted")
        | Error error -> Alcotest.fail (label ^ ": " ^ Nema__Corpus_store.show_error error)
      in
      let exec label cypher params =
        match Db.Connection.exec conn ~params cypher with
        | Ok () -> ()
        | Error error -> Alcotest.fail (label ^ ": " ^ Eta_ladybug.show_error error)
      in
      verify "matching cache" true;
      exec "change cache config hash"
        "MATCH (e:EmbeddingCache {key: $key}) SET e.embedding_config_hash = 'wrong'"
        [ Db.Param.string "key" chunk.embedding_key ];
      verify "cache config mismatch" false;
      exec "restore hash and change vector"
        "MATCH (e:EmbeddingCache {key: $key}) SET e.embedding_config_hash = $hash, e.vector = [0.0, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]"
        [
          Db.Param.string "key" chunk.embedding_key;
          Db.Param.string "hash" embedding.hash;
        ];
      verify "cache vector mismatch" false;
      exec "delete cache row"
        "MATCH (e:EmbeddingCache {key: $key}) DETACH DELETE e"
        [ Db.Param.string "key" chunk.embedding_key ];
      verify "missing cache row" false)

let test_health_rejects_stale_embedding_generation () =
  with_db (fun conn _embedding ->
      (match
         Db.Connection.exec conn
           "MATCH (m:Meta {id: 'meta'}) SET m.embedding_ready = true, m.embedding_generation = 1"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      match
        run_eta_effect
          (Health.collect conn ~pid:1 ~instance_id:"health-generation"
             ~ready:true ~watcher_status:Health.Watcher_healthy
             ~watcher_last_event_at:None ~watcher_last_error:None
             ~worker_state:Health.Idle ~next_batch_at:None
             ~embedding_last_error:None ~embedding_compatible:true
             ~unindexed_documents:0 ~reconciliation_errors:[]
             ~corpus_last_error:None ())
      with
      | Error message -> Alcotest.fail message
      | Ok health ->
          Alcotest.(check bool) "structurally ready" true health.ready;
          Alcotest.(check string)
            "corpus remains healthy" "healthy" (Health.corpus_status_to_string health.corpus_status);
          Alcotest.(check string)
            "stale generation is incomplete" "incomplete"
            (Health.embedding_status_to_string health.embedding_status))

let test_health_database_reads_are_lazy_effects () =
  with_db (fun conn _embedding ->
      let collect =
        Health.collect conn ~pid:1 ~instance_id:"health-lazy" ~ready:true
          ~watcher_status:Health.Watcher_healthy ~watcher_last_event_at:None
          ~watcher_last_error:None ~worker_state:Health.Idle
          ~next_batch_at:None ~embedding_last_error:None
          ~embedding_compatible:true ~unindexed_documents:0
          ~reconciliation_errors:[] ~corpus_last_error:None ()
      in
      let observe = Health.observe conn in
      (match Db.Connection.exec conn "DROP TABLE Meta" with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error));
      (match run_eta_effect collect with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "health collection read the database eagerly");
      match run_eta_effect observe with
      | Error _ -> Alcotest.fail "infallible health observation failed"
      | Ok (_, []) -> Alcotest.fail "health observation read the database eagerly"
      | Ok (_, _ :: _) -> ())

let test_meta_rejects_illegal_embedding_state () =
  with_db (fun conn _embedding ->
      (match
         Db.Connection.exec conn
           "MATCH (m:Meta {id: 'meta'}) SET m.embedding_ready = true, m.embedding_generation = NULL"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      match Nema__Corpus_store.read_meta conn with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "ready without a generation must be rejected")

let test_unavailable_health_uses_authoritative_unindexed_count () =
  let health =
    Health.unavailable ~pid:42 ~instance_id:"rebuilding"
      ~unindexed_documents:3 ~watcher_status:Health.Watcher_healthy
      ~watcher_last_event_at:None ~watcher_last_error:None
      ~worker_state:Health.Idle ~next_batch_at:None ~embedding_last_error:None
      ~check_id:"rebuild" ~reason:"rebuild is in progress" ()
  in
  Alcotest.(check bool) "not ready" false health.ready;
  Alcotest.(check string) "corpus unavailable" "unavailable" (Health.corpus_status_to_string health.corpus_status);
  Alcotest.(check int) "current unindexed count" 3 health.unindexed_documents

let test_filter_vector_precondition_errors () =
  with_db (fun conn _embedding ->
      let incomplete =
        search conn ~mode:Search.Vector ~query:"q" ~top:5 ~filter:None
          ~query_vec:None ~embedding_ready:false ~embedding_compatible:true
          ~provider_available:true ~covered:0 ~total:1 ~worker_state:"idle"
          ~next_batch_at:None
      in
      (match incomplete with
      | Error (Search.Api err) ->
          Alcotest.(check string)
            "code" "embedding_incomplete" (Error.code_to_string err.code);
          (match err.details with
          | Output.Json.Object fields ->
              Alcotest.(check bool)
                "covered_chunks detail" true
                (match List.assoc_opt "covered_chunks" fields with
                | Some (Output.Json.Int 0) -> true
                | _ -> false);
              Alcotest.(check bool)
                "total_chunks detail" true
                (match List.assoc_opt "total_chunks" fields with
                | Some (Output.Json.Int 1) -> true
                | _ -> false)
          | _ -> Alcotest.fail "expected details object")
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok _ -> Alcotest.fail "expected embedding_incomplete");
      (* Precedence: rebuild_required before provider/incomplete (srch-bxaz). *)
      let rebuild =
        search conn ~mode:Search.Hybrid ~query:"q" ~top:5 ~filter:None
          ~query_vec:None ~embedding_ready:false ~embedding_compatible:false
          ~provider_available:false ~covered:0 ~total:1 ~worker_state:"idle"
          ~next_batch_at:None
      in
      (match rebuild with
      | Error (Search.Api err) ->
          Alcotest.(check string)
            "rebuild wins" "rebuild_required" (Error.code_to_string err.code)
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok _ -> Alcotest.fail "expected rebuild_required");
      (* Precedence: provider_unavailable before incomplete when both apply. *)
      let provider =
        search conn ~mode:Search.Vector ~query:"q" ~top:5 ~filter:None
          ~query_vec:None ~embedding_ready:false ~embedding_compatible:true
          ~provider_available:false ~covered:0 ~total:2 ~worker_state:"idle"
          ~next_batch_at:None
      in
      (match provider with
      | Error (Search.Api err) ->
          Alcotest.(check string)
            "provider wins" "embedding_provider_unavailable"
            (Error.code_to_string err.code);
          (match err.details with
          | Output.Json.Object fields ->
              Alcotest.(check bool)
                "provider details include coverage" true
                (match
                   ( List.assoc_opt "covered_chunks" fields,
                     List.assoc_opt "total_chunks" fields )
                 with
                | Some (Output.Json.Int 0), Some (Output.Json.Int 2) -> true
                | _ -> false)
          | _ -> Alcotest.fail "expected provider details")
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok _ -> Alcotest.fail "expected embedding_provider_unavailable");
      let diagnostics : Search.embedding_diagnostics =
        {
          covered = 0;
          total = 2;
          worker_state = Search.Worker_idle;
          next_batch_at = None;
        }
      in
      let failure : Search.provider_failure =
        { message = "provider throttled"; retry_after_s = Some 12.5 }
      in
      match
        run_eta_effect
          (Search.search conn
          ~plan:
            (Search.Vector_plan
               (Search.Vector_provider_unavailable
                  (diagnostics, Some failure)))
          ~query:"q" ~top:5 ~filter:None)
      with
      | Error (Search.Api error) -> (
          match error.details with
          | Output.Json.Object fields ->
              Alcotest.(check (option string))
                "provider message preserved" (Some "provider throttled")
                (match List.assoc_opt "provider_message" fields with
                | Some (Output.Json.String message) -> Some message
                | _ -> None);
              Alcotest.(check (option (float 0.)))
                "retry delay preserved" (Some 12.5)
                (match List.assoc_opt "retry_after_seconds" fields with
                | Some (Output.Json.Float seconds) -> Some seconds
                | _ -> None)
          | _ -> Alcotest.fail "expected provider failure details")
      | Error error -> Alcotest.fail (Search.show_error error)
      | Ok _ -> Alcotest.fail "expected structured provider failure")

let test_rrf_and_candidate_depth () =
  let freshness =
    Filter.parse
      (Some (Output.Json.Object [ ("freshness", Output.Json.String "stale") ]))
  in
  (match freshness with
  | Ok (Some filter) when Filter.view filter = V_freshness Stale -> ()
  | Ok _ -> Alcotest.fail "unexpected filter"
  | Error e -> Alcotest.fail e);
  let oversized =
    Filter.parse
      (Some
         (Output.Json.Object
            [
              ( "all",
                Output.Json.List
                  (List.init 65 (fun _ ->
                       Output.Json.Object [ ("tag", Output.Json.String "x") ]))
              );
            ]))
  in
  (match oversized with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected node limit error");
  (match Search.candidate_depth ~top:5 ~eligible:1000 with
  | Ok depth -> Alcotest.(check int) "depth max(100,5*top)" 100 depth
  | Error e -> Alcotest.fail (Search.show_error e));
  (match Search.candidate_depth ~top:30 ~eligible:1000 with
  | Ok depth -> Alcotest.(check int) "depth 5*top" 150 depth
  | Error e -> Alcotest.fail (Search.show_error e));
  (match Search.candidate_depth ~top:30 ~eligible:40 with
  | Ok depth -> Alcotest.(check int) "depth capped by eligible" 40 depth
  | Error e -> Alcotest.fail (Search.show_error e));
  let fused =
    Search.rrf
      ~bm25:[ ("a", 1.0); ("b", 0.5); ("c", 0.1) ]
      ~vector:[ ("b", 0.9); ("a", 0.2); ("d", 0.05) ]
  in
  match fused with
  | (id0, _) :: (id1, _) :: (id2, _) :: (id3, _) :: [] ->
      (* a ranks 1 in BM25 and 2 in vector; b ranks 2 BM25 and 1 vector. *)
      Alcotest.(check bool)
        "top ids are a/b" true
        (List.sort String.compare [ id0; id1 ] = [ "a"; "b" ]);
      Alcotest.(check (list string))
        "full union preserved" [ "c"; "d" ]
        (List.sort String.compare [ id2; id3 ])
  | _ -> Alcotest.fail "expected the full four-row fused union"

let run_cypher effect =
  let effect =
    effect
    |> Eta.Effect.map_error (fun (err : Cypher.error) -> Cypher.show_error err)
  in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let runtime = Eta_eio.Runtime.create ~sw ~clock () in
  match Eta.Runtime.run runtime effect with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error cause -> (
      match Eta.Exit.to_result (Eta.Exit.Error cause) with
      | Some (Error message) -> Error message
      | Some (Ok _) -> Error "unexpected ok"
      | None -> Error "effect failed")

let test_cypher_classifier () =
  with_db (fun conn _embedding ->
      let classify cypher expected message =
        match Db.Connection.classify_read_only conn cypher with
        | Ok actual -> Alcotest.(check bool) message expected actual
        | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      in
      classify "MATCH (d:Document) RETURN d.path AS path" true
        "MATCH should be read-only";
      classify "CREATE (d:Document {path: 'x.md'}) RETURN d.path AS path" false
        "CREATE should be mutating";
      (match
         run_cypher
           (Cypher.query conn
              ~cypher:"MATCH (d:Document) RETURN count(d) AS n" ~params:[])
       with
      | Error message -> Alcotest.fail message
      | Ok rows -> Alcotest.(check bool) "rows" true (rows <> []));
      (match
         run_cypher
           (Cypher.query conn
              ~cypher:
                "CREATE (d:Document {path: 'nope.md'}) RETURN d.path AS path"
              ~params:[])
       with
      | Ok _ -> Alcotest.fail "expected cypher_not_read_only"
      | Error message ->
          let lower = String.lowercase_ascii message in
          let contains needle =
            let n = String.length needle in
            let rec loop i =
              i + n <= String.length lower
              && (String.sub lower i n = needle || loop (i + 1))
            in
            loop 0
          in
          Alcotest.(check bool)
            "rejected as mutating" true
            (contains "not read-only" || contains "mutating" || contains "create"));
      (match run_cypher (Cypher.query conn ~cypher:"MATCH (" ~params:[]) with
      | Ok _ -> Alcotest.fail "invalid Cypher unexpectedly succeeded"
      | Error _ -> ());
      match
        run_cypher
          (Cypher.query conn
             ~cypher:"MATCH (d:Document) RETURN count(d) AS n" ~params:[])
      with
      | Error message -> Alcotest.fail ("transaction was not rolled back: " ^ message)
      | Ok _ -> ())

let json_field name = function
  | Output.Json.Object fields -> List.assoc_opt name fields
  | _ -> None

let test_cypher_bare_relationship_endpoints () =
  with_db (fun conn embedding ->
      let source = "# Hub\n\nbody\n" in
      match
        Project.of_source ~path:"hub.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> (
              match
                run_cypher
                  (Cypher.query conn
                     ~cypher:
                       "MATCH (:Document {path: 'hub.md'})-[r:HasSection]->(:Section)\n\
                        RETURN r AS rel LIMIT 1"
                     ~params:[])
              with
              | Error message -> Alcotest.fail message
              | Ok [] -> Alcotest.fail "expected relationship row"
              | Ok (row :: _) -> (
                  match json_field "rel" row with
                  | Some (Output.Json.Object fields) ->
                      (match List.assoc_opt "source" fields with
                      | Some (Output.Json.String "hub.md") -> ()
                      | Some other ->
                          Alcotest.fail
                            ("expected source hub.md, got "
                           ^ Output.Json.to_string other)
                      | None -> Alcotest.fail "missing source");
                      (match List.assoc_opt "target" fields with
                      | Some (Output.Json.String target) ->
                          Alcotest.(check bool)
                            "section pk target" true (String.length target > 0)
                      | Some other ->
                          Alcotest.fail
                            ("expected string target, got "
                           ^ Output.Json.to_string other)
                      | None -> Alcotest.fail "missing target")
                  | Some other ->
                      Alcotest.fail
                        ("expected rel object, got " ^ Output.Json.to_string other)
                  | None -> Alcotest.fail "missing rel"))))

let test_cypher_relationship_endpoints () =
  (* Pure encoder coverage for cyph-tag2. Ladybug Arrow currently fails on some
     mixed node/rel result schemas, so we feed the row encoder constructed
     values that mirror the driver Value shape. *)
  let doc : Db.Value.node =
    {
      id = Some 1L;
      labels = [ "Document" ];
      properties = [ ("path", Db.Value.String "hub.md") ];
    }
  in
  let section : Db.Value.node =
    {
      id = Some 2L;
      labels = [ "Section" ];
      properties =
        [
          ("id", Db.Value.String "sec-1");
          ("document_path", Db.Value.String "hub.md");
        ];
    }
  in
  let rel : Db.Value.rel =
    {
      id = Some 9L;
      src = Some 1L;
      dst = Some 2L;
      label = Some "HasSection";
      properties = [];
    }
  in
  let row =
    [
      ("rel", Db.Value.Rel rel);
      ("doc", Db.Value.Node doc);
      ("section", Db.Value.Node section);
    ]
  in
  let encode row =
    match Db.cypher_row_to_json row with
    | Ok json -> json
    | Error error -> Alcotest.fail (Db.show_error error)
  in
  let encoded = encode row in
  (match json_field "rel" encoded with
  | Some (Output.Json.Object fields) ->
      Alcotest.(check bool)
        "tagged relationship" true
        (match List.assoc_opt "$type" fields with
        | Some (Output.Json.String "relationship") -> true
        | _ -> false);
      (match List.assoc_opt "source" fields with
      | Some (Output.Json.String "hub.md") -> ()
      | Some other ->
          Alcotest.fail
            ("expected source hub.md, got " ^ Output.Json.to_string other)
      | None -> Alcotest.fail "missing source");
      (match List.assoc_opt "target" fields with
      | Some (Output.Json.String "sec-1") -> ()
      | Some other ->
          Alcotest.fail
            ("expected target sec-1, got " ^ Output.Json.to_string other)
      | None -> Alcotest.fail "missing target")
  | Some other ->
      Alcotest.fail ("expected rel object, got " ^ Output.Json.to_string other)
  | None -> Alcotest.fail "missing rel column");
  let path_row =
    [ ("p", Db.Value.Path { nodes = [ doc; section ]; rels = [ rel ] }) ]
  in
  (match json_field "p" (encode path_row) with
  | Some (Output.Json.Object fields) -> (
      match List.assoc_opt "relationships" fields with
      | Some (Output.Json.List (Output.Json.Object rel_fields :: _)) -> (
          match List.assoc_opt "source" rel_fields with
          | Some (Output.Json.String "hub.md") -> ()
          | Some other ->
              Alcotest.fail
                ("path source expected hub.md, got "
               ^ Output.Json.to_string other)
          | None -> Alcotest.fail "path missing source")
      | _ -> Alcotest.fail "path missing relationships")
  | _ -> Alcotest.fail "path missing");
  let unresolved =
    Db.Value.Rel { rel with src = Some 99L; dst = Some 100L }
  in
  match Db.cypher_row_to_json [ ("rel", unresolved) ] with
  | Error error ->
      Alcotest.(check bool)
        "unresolved endpoints fail loudly" true
        (String.ends_with ~suffix:"endpoint has no public primary key"
           (Db.show_error error))
  | Ok json ->
      Alcotest.fail
        ("unresolved relationship was encoded: " ^ Output.Json.to_string json)

let test_graph_and_note_after_index () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "hub.md" "---\ntags: [alpha]\n---\n# Hub\n\nSee [[spoke]] and #beta.\n";
      upsert "spoke.md" "# Spoke\n\nleaf note\n";
      upsert "island.md" "# Island\n\nno links here\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      (match show_note conn ~ref:"hub.md" with
      | Error e -> Alcotest.fail (Note.show_error e)
      | Ok note -> Alcotest.(check string) "path" "hub.md" note.path);
      (match graph_links conn ~document_path:"hub.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows -> Alcotest.(check bool) "has links" true (rows <> []));
      (match run_eta_effect (Graph_query.links conn ~document_path:"hub.md") with
      | Error error -> Alcotest.fail (Graph_query.show_error error)
      | Ok [ { Graph_query.target = Document "spoke.md"; _ } ] -> ()
      | Ok _ -> Alcotest.fail "expected one typed Document graph target");
      (match graph_backlinks conn ~document_path:"spoke.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows -> Alcotest.(check bool) "has backlinks" true (rows <> []));
      (match graph_tagged conn ~tag:"alpha" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows -> Alcotest.(check bool) "tagged" true (rows <> []));
      (match graph_orphans conn with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let paths =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              rows
          in
          Alcotest.(check bool) "island orphan" true (List.mem "island.md" paths));
      match graph_neighborhood conn ~document_path:"hub.md" ~depth:1 with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let has_seed =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "document_path" fields,
                        List.assoc_opt "distance" fields )
                    with
                    | Some (Output.Json.String "hub.md"), Some (Output.Json.Int 0)
                      ->
                        true
                    | _ -> false)
                | _ -> false)
              rows
          in
          let has_spoke =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "document_path" fields,
                        List.assoc_opt "distance" fields )
                    with
                    | ( Some (Output.Json.String "spoke.md"),
                        Some (Output.Json.Int 1) ) ->
                        true
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool) "neighborhood seed" true has_seed;
          Alcotest.(check bool) "neighborhood spoke" true has_spoke)

let test_graph_links_reject_multiple_resolution_targets () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) document
            with
            | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
            | Ok () -> ())
      in
      upsert "hub.md" "# Hub\n\n[[spoke]]\n";
      upsert "spoke.md" "# Spoke\n";
      (match test_resolve_all_references conn with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      (match
         Db.Connection.exec conn
           "MATCH (r:Reference {document_path: 'hub.md'}), (s:Section {document_path: 'spoke.md'}) CREATE (r)-[:ResolvesToSection]->(s)"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      match graph_links conn ~document_path:"hub.md" with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "multiple resolution targets looked valid")

let body_of_string text =
  let bytes = Bytes.of_string text in
  let once = ref true in
  Eta_http.Server.Body.of_reader
    ~read_all:(fun ~max_bytes:_ -> Eta.Effect.pure bytes)
    (fun () ->
      if !once then (
        once := false;
        Eta.Effect.pure (Some bytes))
      else Eta.Effect.pure None)

let make_request ~method_ ~path ?(body = "") () : Eta_http.Server.Request.t =
  {
    id = lazy "test-req";
    version = Eta_http.Core.Version.H1_1;
    scheme = "http";
    authority = Some "127.0.0.1";
    method_;
    target = path;
    path;
    query = None;
    headers = Eta_http.Core.Header.empty;
    body = body_of_string body;
    trailers = (fun () -> Eta.Effect.pure Eta_http.Core.Header.empty);
    peer = { address = Some "127.0.0.1"; port = Some 0 };
    tls = false;
    alpn_protocol = None;
    stream_id = None;
    connection_id = "test-conn";
  }

let response_body_string response =
  match Eta_http.Server.Response.body response with
  | Eta_http.Server.Response.Body.Empty -> ""
  | Fixed parts ->
      parts |> List.map Bytes.to_string |> String.concat ""
  | Stream _ -> Alcotest.fail "unexpected streaming response body"

let run_handler effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let runtime = Eta_eio.Runtime.create ~sw ~clock () in
  match Eta.Runtime.run runtime effect with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error _ -> Error "handler effect failed"

let call_handler service ~method_ ~path ?body () =
  let request = make_request ~method_ ~path ?body () in
  match run_handler (Service.handler service request) with
  | Error message -> Alcotest.fail message
  | Ok response ->
      Alcotest.(check (option string))
        "JSON content type"
        (Some "application/json; charset=utf-8")
        (Eta_http.Core.Header.get "content-type"
           (Eta_http.Server.Response.headers response));
      ( Eta_http.Server.Response.status response,
        response_body_string response )

let test_http_api_decodes_typed_routes () =
  let decode path body =
    make_request ~method_:"POST" ~path ~body ()
    |> Nema__Http_api.decode |> run_handler
  in
  (match decode "/query" {|{"query":"needle","top":3}|} with
  | Ok
      (Ok
        (Nema__Http_api.Search
          { mode = Search.Hybrid; query = "needle"; top = 3; filter = None })) ->
      ()
  | _ -> Alcotest.fail "hybrid request did not decode to a typed Search route");
  (match decode "/graph/neighborhood" {|{"ref":"note.md","depth":2}|} with
  | Ok
      (Ok
        (Nema__Http_api.Graph_ref
          { op = Neighborhood 2; ref_ = "note.md" })) ->
      ()
  | _ -> Alcotest.fail "graph request did not decode to a typed route");
  match decode "/search" {|{"query":"one","query":"two"}|} with
  | Ok (Error { Error.code = Invalid_request; _ }) -> ()
  | _ -> Alcotest.fail "typed HTTP decoder accepted duplicate request members"

let parse_json_body body =
  match Output.Json.parse body with
  | Ok json -> json
  | Error message -> Alcotest.fail ("invalid JSON response: " ^ message)

let make_config ?(host = "127.0.0.1") ?(port = 6362)
    ?(model = "test-model") ?(dimensions = 8) ?(quiet_period_seconds = 0)
    vault =
  let bind =
    match Config.make_bind ~host ~port with
    | Ok bind -> bind
    | Error error -> Alcotest.fail (Config.show_error error)
  in
  let embedding =
    match Config.make_embedding ~model ~dimensions ~quiet_period_seconds with
    | Ok embedding -> embedding
    | Error error -> Alcotest.fail (Config.show_error error)
  in
  match Config.make ~vault ~bind ~embedding with
  | Ok config -> config
  | Error error -> Alcotest.fail (Config.show_error error)

let test_lifecycle_database_open_is_lazy () =
  let state_home = temp_dir "nema-lifecycle-db-state" in
  Unix.putenv "XDG_STATE_HOME" state_home;
  (match Paths.ensure_state_dir () with
  | Ok () -> ()
  | Error message -> Alcotest.fail message);
  let vault = temp_dir "nema-lifecycle-db-vault" in
  let config = make_config vault in
  let database_path = Paths.database_path () in
  let open_database = Lifecycle.open_database config in
  Alcotest.(check bool) "database absent before interpretation" false
    (Sys.file_exists database_path);
  match run_eta_effect open_database with
  | Error error -> Alcotest.fail (Db.show_error error)
  | Ok { conn; _ } ->
      Alcotest.(check bool) "database created during interpretation" true
        (Sys.file_exists database_path);
      (match run_eta_effect (Lifecycle.close_database conn) with
      | Ok () -> ()
      | Error message -> Alcotest.fail message);
      (match
         Db.open_existing ~path:database_path
           ~embedding_config:test_embedding_config
       with
      | Error error -> Alcotest.fail (Db.show_error error)
      | Ok reopened -> Db.close_connection reopened.conn)

let run_query_effect effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let runtime = Eta_eio.Runtime.create ~sw ~clock () in
  match Eta.Runtime.run runtime effect with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error cause -> (
      match Eta.Exit.to_result (Eta.Exit.Error cause) with
      | Some result -> result
      | None -> failwith "effect failed")

let create_service ~config ~conn ~embedding_compatible ?rebuild_required
    ?work_observer ?(effects : Service.effect_runner option)
    ?(planner : Service.planner_runner = { run = (fun f -> f ()) })
    ?(now_mono = Unix.gettimeofday)
    ?(embedding_provider =
      Service.Provider_unavailable "OPENROUTER_API_KEY is not set")
    ~instance_id ~base_url () =
  let persisted_state =
    match Service_state.load () with
    | Ok state -> state
    | Error message -> Alcotest.fail ("service-state load: " ^ message)
  in
  let work_observer : Service.work_observer =
    Option.value work_observer
      ~default:{ Service.run = (fun ~name:_ ~attrs:_ f -> f ()) }
  in
  let effects : Service.effect_runner =
    Option.value effects
      ~default:{ Service.run = run_query_effect; run_io = run_eta_effect }
  in
  let runtime : Service.runtime =
    { effects; planner; now_mono; embedding_provider }
  in
  Service.create ~config ~conn ~embedding_compatible ~persisted_state
    ?rebuild_required ~instance_id ~base_url ~runtime ~work_observer ()

let with_ready_service ?(startup = true) ?restart_state ?work_observer ?effects
    ?planner ?embedding_provider ~vault_contents f =
  (* [f] receives [service] and absolute [vault] path. *)
  let vault = temp_dir "nema-vault" in
  let state = temp_dir "nema-state" in
  let config_home = temp_dir "nema-config" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  let rec mkdir_p path =
    if path = "" || path = Filename.dir_sep || Sys.file_exists path then ()
    else (
      mkdir_p (Filename.dirname path);
      try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  List.iter
    (fun (name, contents) ->
      let absolute = Filename.concat vault name in
      mkdir_p (Filename.dirname absolute);
      write_file absolute contents)
    vault_contents;
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      match
        Db.open_fresh ~path:(Paths.database_path ()) ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn ->
          let service =
            create_service ~config:cfg ~conn ~embedding_compatible:true
              ?work_observer ?effects ?planner ?embedding_provider
              ~instance_id:"test-instance"
              ~base_url:"http://127.0.0.1:0" ()
          in
          let current_service = ref service in
          Fun.protect
            ~finally:(fun () ->
              Service.close !current_service;
              Db.close_connection conn)
            (fun () ->
              if startup then (
                match Service.startup_reconcile service with
                | Error message -> Alcotest.fail message
                | Ok () -> Service.resume_pending_jobs service);
              (match restart_state with
              | None -> ()
              | Some transform ->
                  let state =
                    match Service_state.load () with
                    | Ok state -> transform state
                    | Error message -> Alcotest.fail message
                  in
                  (match Service_state.save state with
                  | Ok () -> ()
                  | Error message -> Alcotest.fail message);
                  Service.close service;
                  current_service :=
                    create_service ~config:cfg ~conn ~embedding_compatible:true
                      ?work_observer ?effects ?planner ?embedding_provider
                      ~instance_id:"test-instance"
                      ~base_url:"http://127.0.0.1:0" ());
              f !current_service vault))

let with_background service f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let mono_clock = Eio.Stdenv.mono_clock env in
  let stop, stop_resolver = Eio.Promise.create () in
  let worker =
    Eio.Fiber.fork_promise ~sw (fun () ->
        Service.run_background service ~mono_clock ~stop)
  in
  Fun.protect
    ~finally:(fun () ->
      if not (Eio.Promise.is_resolved stop) then
        Eio.Promise.resolve stop_resolver ();
      Service.interrupt service;
      Eio.Promise.await_exn worker)
    (fun () -> f mono_clock)

let rec await_until mono_clock attempts predicate =
  if predicate () then true
  else if attempts <= 0 then false
  else (
    Eio.Time.Mono.sleep mono_clock 0.05;
    await_until mono_clock (attempts - 1) predicate)

let test_vector_search_empty_complete_corpus () =
  with_db (fun conn _embedding ->
      match
        search conn ~mode:Search.Vector ~query:"empty" ~top:1 ~filter:None
          ~query_vec:(Some [| 0.; 0.; 0.; 0.; 0.; 0.; 0.; 0. |])
          ~embedding_ready:true ~embedding_compatible:true
          ~provider_available:true ~covered:0 ~total:0 ~worker_state:"idle"
          ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits -> Alcotest.(check int) "empty result" 0 (List.length hits))

let test_rebuild_schema_changes_vector_dimensions () =
  with_db (fun conn _embedding ->
      let embedding =
        Embedding_config.openrouter ~model:"rebuild-dimensions" ~dimensions:16
      in
      (match Db.rebuild_schema_in_place conn ~embedding_config:embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok () -> ());
      let vector = List.init 16 (fun index -> float_of_int index) in
      let literal =
        match Db.vector_literal vector with
        | Error message -> Alcotest.fail message
        | Ok literal -> literal
      in
      match
        Db.Connection.exec conn
          ~params:
            [
              Db.Param.string "key" "dimension-proof";
              Db.Param.string "hash" embedding.hash;
            ]
          (Printf.sprintf
             "CREATE (:EmbeddingCache {key: $key, embedding_config_hash: $hash, vector: %s})"
             literal)
      with
      | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
      | Ok () -> ())

let test_rebuild_rejects_unexpected_physical_state () =
  with_db (fun conn embedding ->
      (match
         Db.Connection.exec conn
           "CREATE NODE TABLE Legacy(id STRING, PRIMARY KEY(id))"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      match Db.rebuild_schema_in_place conn ~embedding_config:embedding with
      | Error (Db.Rebuild_required message) ->
          Alcotest.(check bool)
            "action tells operator to recreate" true
            (String.ends_with ~suffix:"recreate it" message)
      | Error error -> Alcotest.fail (Db.show_error error)
      | Ok () -> Alcotest.fail "generic schema migration accepted an unknown table")

let test_partial_rebuild_requires_recreate () =
  let state = temp_dir "nema-state-partial-rebuild" in
  Unix.putenv "XDG_STATE_HOME" state;
  let embedding =
    Embedding_config.openrouter ~model:"partial-rebuild" ~dimensions:8
  in
  (match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> ());
  let path = Paths.database_path () in
  (match Db.open_fresh ~path ~embedding_config:embedding with
  | Error e -> Alcotest.fail (Db.show_error e)
  | Ok conn ->
      List.iter
        (fun statement ->
          match Db.Connection.exec conn statement with
          | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
          | Ok () -> ())
        [
          "DROP TABLE HasSection";
          "CREATE NODE TABLE HasSection(id STRING, PRIMARY KEY(id))";
        ];
      Db.close_connection conn);
  match Db.open_existing ~path ~embedding_config:embedding with
  | Error e -> Alcotest.fail (Db.show_error e)
  | Ok { conn; rebuild_required; _ } ->
      Fun.protect
        ~finally:(fun () -> Db.close_connection conn)
        (fun () ->
          Alcotest.(check bool)
            "rebuild required" true (Option.is_some rebuild_required);
          match Db.rebuild_schema_in_place conn ~embedding_config:embedding with
          | Error (Db.Rebuild_required message) ->
              Alcotest.(check bool)
                "partial state is not migrated" true
                (String.ends_with ~suffix:"recreate it" message)
          | Error error -> Alcotest.fail (Db.show_error error)
          | Ok () -> Alcotest.fail "partial schema was migrated in place")

let test_search_snapshot_db_failure_is_internal () =
  with_db (fun conn embedding ->
      let doc =
        match
          Project.of_source ~path:"snapshot.md"
            ~source:"# Snapshot\n\nsnapshot_boundary_token\n"
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let vault = temp_dir "nema-snapshot-vault" in
      let state = temp_dir "nema-snapshot-state" in
      Unix.putenv "XDG_STATE_HOME" state;
      let config =
        make_config vault
      in
      let service =
        create_service ~config ~conn ~embedding_compatible:true
          ~instance_id:"snapshot-corruption" ~base_url:"http://127.0.0.1:0" ()
      in
      Fun.protect
        ~finally:(fun () -> Service.close service)
        (fun () ->
          Service.resume_pending_rebuild service;
          (match Db.Connection.exec conn "MATCH (m:Meta) DETACH DELETE m" with
          | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
          | Ok () -> ());
          let bm25_status, bm25_body =
            call_handler service ~method_:"POST" ~path:"/search"
              ~body:{|{"query":"snapshot_boundary_token"}|} ()
          in
          Alcotest.(check int)
            "BM25 ignores embedding metadata" 200 bm25_status;
          (match parse_json_body bm25_body with
          | Output.Json.List (_ :: _) -> ()
          | _ -> Alcotest.fail "expected BM25 hit");
          let vector_status, vector_body =
            call_handler service ~method_:"POST" ~path:"/vsearch"
              ~body:{|{"query":"snapshot_boundary_token"}|} ()
          in
          Alcotest.(check int) "vector metadata failure" 500 vector_status;
          match parse_json_body vector_body with
          | Output.Json.Object [ ("error", Output.Json.Object error) ] ->
              Alcotest.(check bool)
                "internal_error" true
                (List.assoc_opt "code" error
                = Some (Output.Json.String "internal_error"))
          | _ -> Alcotest.fail "invalid vector error envelope"))

let test_service_startup_and_sync () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nunique_service_token\n") ]
    (fun service _vault_path ->
      (match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h -> Alcotest.(check bool) "ready" true h.Health.ready);
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          Alcotest.(check bool)
            "accepted" true
            (match Service_state.state job with
            | Service_state.Accepted | Running | Completed -> true
            | Failed -> false));
      Service.run_maintenance_once service;
      match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check bool)
            "has documents" true (h.Health.current_documents > 0))

let test_service_state_rejects_unknown_root_field () =
  let state = temp_dir "nema-ss" in
  Unix.putenv "XDG_STATE_HOME" state;
  (match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> ());
  let path = Paths.service_state_path () in
  Out_channel.with_open_bin path (fun oc ->
      output_string oc
        {|{"legacy":true,"instance":null,"sync":{"active":null,"history":[]},"rebuild":{"active":null,"history":[]}}|});
  match Service_state.load () with
  | Error message ->
      Alcotest.(check bool)
        "mentions unknown field" true
        (let lower = String.lowercase_ascii message in
         let contains needle =
           let n = String.length needle in
           let rec loop i =
             i + n <= String.length lower
             && (String.sub lower i n = needle || loop (i + 1))
           in
           loop 0
         in
         contains "legacy")
  | Ok _ -> Alcotest.fail "unknown service-state field was accepted"

let with_unwritable_state_dir f =
  let dir = Filename.dirname (Paths.service_state_path ()) in
  Unix.chmod dir 0o500;
  Fun.protect ~finally:(fun () -> Unix.chmod dir 0o700) f

let test_job_persistence_failure_is_internal_error () =
  with_ready_service ~vault_contents:[] (fun service _vault ->
      let status, body =
        with_unwritable_state_dir (fun () ->
            call_handler service ~method_:"POST" ~path:"/sync" ~body:"{}" ())
      in
      Alcotest.(check int) "accept persistence failure" 500 status;
      (match parse_json_body body with
      | Output.Json.Object [ ("error", Output.Json.Object fields) ] ->
          Alcotest.(check bool)
            "internal_error" true
            (List.assoc_opt "code" fields
            = Some (Output.Json.String "internal_error"))
      | _ -> Alcotest.fail "expected common error envelope");
      let status, _ =
        call_handler service ~method_:"GET" ~path:"/sync/not-accepted" ()
      in
      Alcotest.(check int) "failed acceptance was not published" 404 status)

let test_job_does_not_start_when_running_state_cannot_persist () =
  with_ready_service ~vault_contents:[] (fun service _vault ->
      let accepted =
        match Service.accept_sync service with
        | Ok job -> job
        | Error error -> Alcotest.fail error.Error.message
      in
      with_unwritable_state_dir (fun () -> Service.run_maintenance_once service);
      match
        Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id accepted)
      with
      | Error error -> Alcotest.fail error.Error.message
      | Ok job ->
          Alcotest.(check bool)
            "still accepted" true (Service_state.state job = Service_state.Accepted))

let test_job_does_not_complete_when_terminal_state_cannot_persist () =
  let made_unwritable = ref false in
  let armed = ref false in
  let effects_after_armed = ref 0 in
  let effects : Service.effect_runner =
    {
      run = run_eta_effect;
      run_io =
        (fun effect ->
          if !armed then incr effects_after_armed;
          (* Selection and Running publication are the first two durable effects.
             Fail the later rebuild work so only terminal publication is denied. *)
          if !effects_after_armed = 3 && not !made_unwritable then (
            made_unwritable := true;
            Unix.chmod (Filename.dirname (Paths.service_state_path ())) 0o500);
          run_eta_effect effect);
    }
  in
  with_ready_service ~effects ~vault_contents:[] (fun service _vault ->
      let accepted =
        match Service.accept_rebuild service with
        | Ok job -> job
        | Error error -> Alcotest.fail error.Error.message
      in
      armed := true;
      Fun.protect
        ~finally:(fun () ->
          Unix.chmod (Filename.dirname (Paths.service_state_path ())) 0o700)
        (fun () -> Service.run_maintenance_once service);
      match
        Service.job_status service ~kind:Service_state.Rebuild ~id:(Service_state.id accepted)
      with
      | Error error -> Alcotest.fail error.Error.message
      | Ok job ->
          Alcotest.(check bool)
            "persisted state remains running" true
            (Service_state.state job = Service_state.Running);
          Alcotest.(check bool) "not falsely ready" false (Service.ready service))

let test_document_delete_on_missing_file () =
  with_ready_service
    ~vault_contents:
      [
        ("keep.md", "# Keep\n\nunique_keep_token lives here.\n");
        ("gone.md", "# Gone\n\nunique_gone_token lives here.\n");
      ]
    (fun service vault_path ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:"{\"ref\":\"gone.md\"}" ()
      in
      Alcotest.(check int) "gone note exists" 200 status;
      ignore body;
      Unix.unlink (Filename.concat vault_path "gone.md");
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _job ->
          (* Structural reconcile runs on maintenance even if embeddings keep
             the Sync job Running. *)
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:"{\"ref\":\"gone.md\"}" ()
      in
      Alcotest.(check int) "gone note deleted" 404 status;
      ignore body;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:"{\"ref\":\"keep.md\"}" ()
      in
      Alcotest.(check int) "keep note remains" 200 status;
      ignore body)

let test_path_under_filter_search () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "notes/a.md" "# A\n\nunique_under_token nested.\n";
      upsert "notes/b.md" "# B\n\nunique_under_token also.\n";
      upsert "root.md" "# Root\n\nunique_under_token top.\n";
      let filter =
        match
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
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_under_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hits" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check bool)
                "under notes/" true
                (String.starts_with ~prefix:"notes/" h.Search.document_path))
            hits)

let test_path_under_excludes_equal_document_path () =
  with_db (fun conn embedding ->
      let document =
        match
          Project.of_source ~path:"a.md"
            ~source:"# A\n\nunique_under_equal_token\n"
            ~embedding_config:embedding
        with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok document -> document
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "path",
                      Output.Json.Object
                        [
                          ("op", Output.Json.String "under");
                          ("value", Output.Json.String "a.md");
                        ] );
                  ]))
        with
        | Ok filter -> filter
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_under_equal_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits -> Alcotest.(check int) "equal path excluded" 0 (List.length hits))

let test_incoming_reference_filter_search () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "hub.md" "# Hub\n\nunique_in_token links [[spoke]].\n";
      upsert "spoke.md" "# Spoke\n\nunique_in_token target.\n";
      upsert "other.md" "# Other\n\nunique_in_token alone.\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "reference",
                      Output.Json.Object
                        [
                          ("direction", Output.Json.String "incoming");
                          ("document_path", Output.Json.String "hub.md");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_in_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string)
                "only spoke has incoming from hub" "spoke.md"
                h.Search.document_path)
            hits)

let test_embedding_quiet_period_eligibility () =
  with_db (fun conn embedding ->
      let source = "# Quiet\n\nneeds embedding.\n" in
      match
        Project.of_source ~path:"q.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          let now = Time_util.now_unix () in
          (match
             test_upsert_document conn ~embedding_config:embedding ~now doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          (match
             test_pending_embeddings conn ~quiet_period_seconds:300
               ~bypass_quiet:false ~now
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok items ->
              Alcotest.(check bool)
                "quiet blocks fresh demand" true (items = []));
          (match
             test_pending_embeddings conn ~quiet_period_seconds:300
               ~bypass_quiet:true ~now
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok items ->
              Alcotest.(check bool)
                "bypass includes demand" true (items <> []));
          match
            test_pending_embeddings conn ~quiet_period_seconds:300
              ~bypass_quiet:false ~now:(now +. 400.)
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok items ->
              Alcotest.(check bool)
                "elapsed quiet includes demand" true (items <> [])))

let test_reference_filter_search () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "hub.md" "# Hub\n\nunique_ref_token and [[spoke]].\n";
      upsert "spoke.md" "# Spoke\n\nunique_ref_token leaf.\n";
      upsert "other.md" "# Other\n\nunique_ref_token alone.\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let filter =
        match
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
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_ref_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string)
                "only hub outgoing to spoke" "hub.md" h.Search.document_path)
            hits)

let test_note_rejects_absolute_path () =
  with_db (fun conn _embedding ->
      List.iter
        (fun ref_ ->
          match show_note conn ~ref:ref_ with
          | Error (Note.Api err) ->
              Alcotest.(check string)
                ("invalid_request " ^ ref_) "invalid_request"
                (Error.code_to_string err.code)
          | Error e -> Alcotest.fail (Note.show_error e)
          | Ok _ -> Alcotest.fail ("expected absolute path rejected: " ^ ref_))
        [ "/tmp/secret.md"; "C:\\secret.md"; "C:/secret.md"; "\\\\server\\note.md" ])

let test_block_fragment_resolution () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\nParagraph ^bid\n";
      upsert "source.md" "# Source\n\nSee [[target#^bid]].\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_links conn ~document_path:"source.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let resolved_block =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "target" fields with
                    | Some (Output.Json.Object target) -> (
                        match
                          ( List.assoc_opt "document_path" target,
                            List.assoc_opt "block_id" target )
                        with
                        | ( Some (Output.Json.String "target.md"),
                            Some (Output.Json.String "bid") ) ->
                            true
                        | _ -> false)
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool) "block resolves" true resolved_block)

let test_external_url_not_document_reference () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> doc)
      in
      let doc =
        upsert "ext.md"
          "# Ext\n\nSee [site](https://example.com/page.md) and [[local]].\n"
      in
      Alcotest.(check bool)
        "no external markdown_link ref" true
        (not
           (List.exists
              (fun (r : Project.reference) ->
                r.origin = "markdown_link"
                && String.starts_with ~prefix:"https:" r.raw_target)
              doc.references));
      ignore (upsert "local.md" "# Local\n\nx\n");
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_links conn ~document_path:"ext.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          List.iter
            (function
              | Output.Json.Object fields -> (
                  match List.assoc_opt "raw_target" fields with
                  | Some (Output.Json.String t) ->
                      Alcotest.(check bool)
                        "no https target" true
                        (not (String.starts_with ~prefix:"https:" t))
                  | _ -> ())
              | _ -> ())
            rows)

let test_not_tag_filter_search () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "keep.md" "# Keep\n\n#keepme unique_not_token\n";
      upsert "drop.md" "# Drop\n\n#dropme unique_not_token\n";
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "not",
                      Output.Json.Object [ ("tag", Output.Json.String "dropme") ]
                    );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_not_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only keep" "keep.md" h.Search.document_path)
            hits)

let test_http_invalid_json_body () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nx\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search" ~body:"{not-json"
          ()
      in
      Alcotest.(check int) "invalid json http" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "missing error")
      | _ -> Alcotest.fail "envelope")

let test_property_number_and_boolean_eq () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "num.md"
        "---\ncount: 3\ndone: true\n---\n# Num\n\nunique_numbool_token\n";
      upsert "other.md"
        "---\ncount: 1\ndone: false\n---\n# Other\n\nunique_numbool_token\n";
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "all",
                      Output.Json.List
                        [
                          Output.Json.Object
                            [
                              ( "property",
                                Output.Json.Object
                                  [
                                    ( "origin",
                                      Output.Json.String "frontmatter" );
                                    ("path", Output.Json.String "/count");
                                    ("op", Output.Json.String "eq");
                                    ("value_type", Output.Json.String "number");
                                    ("value", Output.Json.Float 3.0);
                                  ] );
                            ];
                          Output.Json.Object
                            [
                              ( "property",
                                Output.Json.Object
                                  [
                                    ( "origin",
                                      Output.Json.String "frontmatter" );
                                    ("path", Output.Json.String "/done");
                                    ("op", Output.Json.String "eq");
                                    ( "value_type",
                                      Output.Json.String "boolean" );
                                    ("value", Output.Json.Bool true);
                                  ] );
                            ];
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_numbool_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only num.md" "num.md" h.Search.document_path)
            hits)

let test_large_frontmatter_number_is_lossless () =
  with_db (fun conn embedding ->
      let number = "9007199254740993.0" in
      let canonical_number = "9007199254740993" in
      let document =
        match
          Project.of_source ~path:"large.md"
            ~source:("---\nn: " ^ number ^ "\n---\n# Large\n\nlarge_number_token\n")
            ~embedding_config:embedding
        with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok document -> document
      in
      (match document.frontmatter_json with
      | Output.Json.Object fields ->
          Alcotest.(check bool)
            "frontmatter exact" true
            (List.assoc_opt "n" fields = Some (Output.Json.Number number))
      | _ -> Alcotest.fail "frontmatter object");
      Alcotest.(check bool)
        "property exact" true
        (List.exists
           (fun (property : Property.t) ->
             property.path = "/n"
             && property.value = Output.Json.Number canonical_number)
           document.properties);
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "property",
                      Output.Json.Object
                        [
                          ("origin", Output.Json.String "frontmatter");
                          ("path", Output.Json.String "/n");
                          ("op", Output.Json.String "eq");
                          ("value_type", Output.Json.String "number");
                          ("value", Output.Json.Number number);
                        ] );
                  ]))
        with
        | Error e -> Alcotest.fail e
        | Ok filter -> filter
      in
      match
        search conn ~mode:Search.Bm25 ~query:"large_number_token" ~top:1
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [ hit ] -> Alcotest.(check string) "matched" "large.md" hit.document_path
      | Ok _ -> Alcotest.fail "large number filter did not match")

let test_generation_bumps_on_sync_change () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nunique_gen_token\n") ]
    (fun service vault ->
      let generation_of body =
        match parse_json_body body with
        | Output.Json.Object fields -> (
            match List.assoc_opt "corpus" fields with
            | Some (Output.Json.Object corpus) -> (
                match List.assoc_opt "generation" corpus with
                | Some (Output.Json.Int n) -> n
                | Some (Output.Json.String s) -> int_of_string s
                | _ -> Alcotest.fail "missing generation")
            | _ -> Alcotest.fail "missing corpus")
        | _ -> Alcotest.fail "health shape"
      in
      let status, body =
        call_handler service ~method_:"GET" ~path:"/health" ()
      in
      Alcotest.(check int) "health" 200 status;
      let g0 = generation_of body in
      write_file (Filename.concat vault "b.md") "# B\n\nunique_gen_token two\n";
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      let status, body =
        call_handler service ~method_:"GET" ~path:"/health" ()
      in
      Alcotest.(check int) "health2" 200 status;
      let g1 = generation_of body in
      Alcotest.(check bool) "generation increased" true (g1 > g0))

let test_invalid_utf8_marks_unindexed () =
  with_ready_service ~vault_contents:[] (fun service vault ->
      let path = Filename.concat vault "bad.md" in
      (* Invalid UTF-8 byte sequence. *)
      Out_channel.with_open_bin path (fun oc ->
          output_string oc "# Bad\n\n";
          output_string oc "\xff\xfe not utf8\n");
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check bool)
            "unindexed present" true (h.Health.unindexed_documents >= 1))

let test_incremental_reconcile_preserves_unindexed_health () =
  let malformed = "---\nvalue: &anchor 1\n---\n# Bad\n" in
  with_ready_service
    ~vault_contents:
      [
        ("bad.md", malformed);
        ("good.md", "# Good\n\ninitial\n");
        ("stale.md", "# Stale\n\nlast valid\n");
      ]
    (fun service vault ->
      let reconcile ?(kind = Watcher.Modified) path =
        Service.observe_watch_event service
          { Watcher.vault_path = Some path; kind };
        Unix.sleepf 0.55;
        Service.run_maintenance_once service;
        Unix.sleepf 0.55;
        Service.run_maintenance_once service
      in
      let health () =
        match Service.health service with
        | Ok health -> health
        | Error message -> Alcotest.fail message
      in
      let initial = health () in
      Alcotest.(check int)
        "initial omitted file" 1 initial.unindexed_documents;
      write_file (Filename.concat vault "good.md") "# Good\n\nchanged\n";
      reconcile "good.md";
      let after_unrelated = health () in
      Alcotest.(check int)
        "unrelated edit retains omitted file" 1
        after_unrelated.unindexed_documents;
      Alcotest.(check bool)
        "omitted path check retained" true
        (List.exists
           (function
             | Output.Json.Object fields ->
                 List.assoc_opt "id" fields
                 = Some (Output.Json.String "unindexed:bad.md")
             | _ -> false)
           after_unrelated.checks);
      write_file (Filename.concat vault "stale.md") malformed;
      reconcile "stale.md";
      let after_stale = health () in
      Alcotest.(check int) "one stale document" 1 after_stale.stale_documents;
      Alcotest.(check int)
        "stale is not double-counted as unindexed" 1
        after_stale.unindexed_documents;
      Unix.unlink (Filename.concat vault "bad.md");
      reconcile ~kind:Watcher.Deleted "bad.md";
      let after_delete = health () in
      Alcotest.(check int)
        "deleted omitted file clears diagnostic" 0
        after_delete.unindexed_documents;
      Alcotest.(check int64)
        "diagnostic deletion does not change Corpus generation"
        after_stale.generation after_delete.generation)

let test_property_date_eq_filter () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "day.md"
        "---\ndue: 2024-05-01\n---\n# Day\n\nunique_date_token\n";
      upsert "other.md"
        "---\ndue: 2024-05-02\n---\n# Other\n\nunique_date_token\n";
      let filter =
        match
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
                          ("value", Output.Json.String "2024-05-01");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_date_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only day.md" "day.md" h.Search.document_path)
            hits)

let test_health_check_fields () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nx\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"GET" ~path:"/health" ()
      in
      Alcotest.(check int) "health" 200 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "checks" fields with
          | Some (Output.Json.List checks) when checks <> [] ->
              List.iter
                (function
                  | Output.Json.Object check ->
                      let req =
                        [ "id"; "status"; "severity"; "message"; "remediation" ]
                      in
                      List.iter
                        (fun key ->
                          match List.assoc_opt key check with
                          | Some (Output.Json.String _) -> ()
                          | _ -> Alcotest.fail ("missing check field " ^ key))
                        req
                  | _ -> Alcotest.fail "check not object")
                checks
          | _ -> Alcotest.fail "expected non-empty checks")
      | _ -> Alcotest.fail "health object")

let test_sync_detects_content_change_with_same_mtime () =
  with_ready_service
    ~vault_contents:
      [ ("same.md", "# Same\n\nunique_mtime_token original\n") ]
    (fun service vault ->
      let path = Filename.concat vault "same.md" in
      let stats = Unix.stat path in
      let mtime = stats.Unix.st_mtime in
      write_file path "# Same\n\nunique_mtime_token changed body\n";
      (* Preserve mtime so metadata-only skip would miss the edit. *)
      Unix.utimes path mtime mtime;
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"unique_mtime_token changed","top":5}|} ()
      in
      Alcotest.(check int) "search" 200 status;
      match parse_json_body body with
      | Output.Json.List hits ->
          Alcotest.(check bool) "found changed content" true (hits <> [])
      | _ -> Alcotest.fail "search array")

let test_http_default_top_is_twenty () =
  with_ready_service
    ~vault_contents:
      (List.init 25 (fun i ->
           ( Printf.sprintf "n%02d.md" i,
             Printf.sprintf "# N%d\n\nunique_default_top_token item%d\n" i i )))
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"unique_default_top_token"}|} ()
      in
      Alcotest.(check int) "search" 200 status;
      match parse_json_body body with
      | Output.Json.List hits ->
          Alcotest.(check bool)
            "at most default top 20" true
            (List.length hits <= 20);
          Alcotest.(check bool) "has hits" true (hits <> [])
      | _ -> Alcotest.fail "search array")

let test_sync_job_summary_fields () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nx\n") ]
    (fun service vault ->
      write_file (Filename.concat vault "b.md") "# B\n\ny\n";
      match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          (* Structural summary is attached after reconcile. Without a provider,
             Sync fails with embedding_provider_unavailable rather than hanging. *)
          Service.run_maintenance_once service;
          Service.run_maintenance_once service;
          let status, body =
            call_handler service ~method_:"GET"
              ~path:("/sync/" ^ (Service_state.id job)) ()
          in
          Alcotest.(check int) "status http" 200 status;
          match parse_json_body body with
          | Output.Json.Object fields -> (
              (match List.assoc_opt "state" fields with
              | Some (Output.Json.String state) ->
                  Alcotest.(check bool)
                    "terminal or running" true
                    (state = "running" || state = "completed" || state = "failed")
              | _ -> Alcotest.fail "missing state");
              match List.assoc_opt "summary" fields with
              | Some (Output.Json.Object s) ->
                  Alcotest.(check bool)
                    "http documents_added" true
                    (match List.assoc_opt "documents_added" s with
                    | Some (Output.Json.Int 1) -> true
                    | _ -> false);
                  Alcotest.(check bool)
                    "http documents_failed" true
                    (match List.assoc_opt "documents_failed" s with
                    | Some (Output.Json.Int 0) -> true
                    | _ -> false)
              | _ -> Alcotest.fail "http summary")
          | _ -> Alcotest.fail "status object")

let test_watch_path_delete_removes_document () =
  with_ready_service
    ~vault_contents:
      [
        ("keep.md", "# Keep\n\nkeep_alive_token\n");
        ("gone.md", "# Gone\n\ngone_path_delete_token\n");
      ]
    (fun service vault ->
      Unix.unlink (Filename.concat vault "gone.md");
      Service.observe_watch_event service
        { Watcher.vault_path = Some "gone.md"; kind = Watcher.Deleted };
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, _body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"gone.md"}|} ()
      in
      Alcotest.(check int) "gone deleted" 404 status;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"keep.md"}|} ()
      in
      Alcotest.(check int) "keep remains" 200 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "path" fields with
          | Some (Output.Json.String "keep.md") -> ()
          | _ -> Alcotest.fail "keep path")
      | _ -> Alcotest.fail "keep object")

let test_rebuild_omits_malformed_documents () =
  with_ready_service
    ~vault_contents:
      [
        ("good.md", "# Good\n\nrebuild_good_token\n");
        ("bad.md", "# Bad\n\n");
        ("also-bad.md", "# Also bad\n\n");
      ]
    (fun service vault ->
      (* Corrupt bad.md with invalid UTF-8 after initial index. *)
      Out_channel.with_open_bin (Filename.concat vault "bad.md") (fun oc ->
          output_string oc "# Bad\n\n";
          output_string oc "\xff\xfe not utf8\n");
      Out_channel.with_open_bin (Filename.concat vault "also-bad.md") (fun oc ->
          output_string oc "# Also bad\n\n";
          output_string oc "\xff\xfe also not utf8\n");
      match Service.accept_rebuild service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          let rec pump n =
            if n <= 0 then Alcotest.fail "rebuild did not complete"
            else (
              Service.run_maintenance_once service;
              match
                Service.job_status service ~kind:Service_state.Rebuild
                  ~id:(Service_state.id job)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j -> (
                  match Service_state.state j with
                  | Service_state.Completed -> j
                  | Failed ->
                      Alcotest.fail
                        (match Service_state.error j with
                        | Some err -> err.message
                        | None -> "rebuild failed")
                  | Accepted | Running -> pump (n - 1)))
          in
          let _finished = pump 40 in
          let status, _body =
            call_handler service ~method_:"POST" ~path:"/note/show"
              ~body:{|{"ref":"good.md"}|} ()
          in
          Alcotest.(check int) "good present" 200 status;
          let status, _body =
            call_handler service ~method_:"POST" ~path:"/note/show"
              ~body:{|{"ref":"bad.md"}|} ()
          in
          Alcotest.(check int) "bad omitted" 404 status;
          match Service.health service with
          | Error message -> Alcotest.fail message
          | Ok h ->
              Alcotest.(check bool) "ready" true h.Health.ready;
              Alcotest.(check string)
                "degraded" "degraded" (Health.corpus_status_to_string h.Health.corpus_status);
              Alcotest.(check int)
                "two unindexed" 2 h.Health.unindexed_documents;
              let omitted_paths =
                List.filter_map
                  (function
                    | Output.Json.Object fields -> (
                        match
                          ( List.assoc_opt "id" fields,
                            List.assoc_opt "message" fields )
                        with
                        | ( Some (Output.Json.String id),
                            Some (Output.Json.String message) )
                          when String.starts_with ~prefix:"unindexed:" id ->
                            Some (id, message)
                        | _ -> None)
                    | _ -> None)
                  h.Health.checks
              in
              Alcotest.(check (list string))
                "one explicit check per omitted path"
                [ "unindexed:also-bad.md"; "unindexed:bad.md" ]
                (List.map fst omitted_paths);
              List.iter
                (fun (id, message) ->
                  let path =
                    String.sub id 10 (String.length id - 10)
                  in
                  Alcotest.(check bool)
                    (path ^ " appears in message") true
                    (String.starts_with ~prefix:(path ^ ": ") message))
                omitted_paths)

let test_rebuild_fails_when_vault_unavailable_preserves_corpus () =
  with_ready_service
    ~vault_contents:[ ("keep.md", "# Keep\n\nrebuild_vault_unavail_token\n") ]
    (fun service vault ->
      (* Remove the Vault after a healthy corpus exists. *)
      let rec rm p =
        match Unix.lstat p with
        | exception _ -> ()
        | { st_kind = S_DIR; _ } ->
            Sys.readdir p
            |> Array.iter (fun n -> rm (Filename.concat p n));
            (try Unix.rmdir p with _ -> ())
        | _ -> (try Unix.unlink p with _ -> ())
      in
      rm vault;
      match Service.accept_rebuild service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          let rec pump n =
            if n <= 0 then Alcotest.fail "rebuild did not terminate"
            else (
              Service.run_maintenance_once service;
              match
                Service.job_status service ~kind:Service_state.Rebuild
                  ~id:(Service_state.id job)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j -> (
                  match Service_state.state j with
                  | Service_state.Failed -> j
                  | Completed ->
                      Alcotest.fail "rebuild should fail without vault"
                  | Accepted | Running -> pump (n - 1)))
          in
          let finished = pump 20 in
          (match Service_state.error finished with
          | None -> Alcotest.fail "missing error"
          | Some err ->
              Alcotest.(check bool)
                "error code" true (String.length err.code > 0);
              Alcotest.(check bool)
                "error message" true (String.length err.message > 0);
              let status, body =
                call_handler service ~method_:"GET"
                  ~path:("/rebuild/" ^ (Service_state.id job)) ()
              in
              Alcotest.(check int) "failed status http" 200 status;
              match parse_json_body body with
              | Output.Json.Object fields -> (
                  match List.assoc_opt "error" fields with
                  | Some (Output.Json.Object efields) ->
                      let names =
                        List.map fst efields |> List.sort String.compare
                      in
                      Alcotest.(check bool)
                        "has code" true (List.mem "code" names);
                      Alcotest.(check bool)
                        "has message" true (List.mem "message" names);
                      Alcotest.(check bool)
                        "has details" true (List.mem "details" names);
                      Alcotest.(check bool)
                        "state failed" true
                        (match List.assoc_opt "state" fields with
                        | Some (Output.Json.String "failed") -> true
                        | _ -> false)
                  | _ -> Alcotest.fail "error object")
              | _ -> Alcotest.fail "status object");
          (* Vault unavailability keeps the previous corpus stored, but the
             availability gate must not expose it until enumeration recovers. *)
          let status, body =
            call_handler service ~method_:"POST" ~path:"/note/show"
              ~body:{|{"ref":"keep.md"}|} ()
          in
          Alcotest.(check int) "query gated" 503 status;
          match parse_json_body body with
          | Output.Json.Object [ ("error", Output.Json.Object fields) ] ->
              Alcotest.(check bool)
                "service unavailable" true
                (List.assoc_opt "code" fields
                = Some (Output.Json.String "service_unavailable"))
          | _ -> Alcotest.fail "error envelope")

let test_sync_vault_unavailable_does_not_delete () =
  with_ready_service
    ~vault_contents:[ ("keep.md", "# Keep\n\nsync_vault_unavail_token\n") ]
    (fun service vault ->
      let rec rm p =
        match Unix.lstat p with
        | exception _ -> ()
        | { st_kind = S_DIR; _ } ->
            Sys.readdir p
            |> Array.iter (fun n -> rm (Filename.concat p n));
            (try Unix.rmdir p with _ -> ())
        | _ -> (try Unix.unlink p with _ -> ())
      in
      rm vault;
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      (* Enumeration failure must not report readiness or expose the retained
         generation through query endpoints. *)
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"keep.md"}|} ()
      in
      Alcotest.(check int) "query gated" 503 status;
      (match parse_json_body body with
      | Output.Json.Object [ ("error", Output.Json.Object fields) ] ->
          Alcotest.(check bool)
            "service unavailable" true
            (List.assoc_opt "code" fields
            = Some (Output.Json.String "service_unavailable"))
      | _ -> Alcotest.fail "error envelope");
      match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check bool)
            "not ready while Vault unavailable" false h.Health.ready;
          Alcotest.(check string)
            "corpus unavailable" "unavailable" (Health.corpus_status_to_string h.Health.corpus_status))

let test_bm25_tie_breaks_by_search_chunk_id () =
  (* Equal scores must order by ascending search_chunk_id (srch-ord1). *)
  let ranked =
    [ ("chunk-b", 1.0); ("chunk-a", 1.0); ("chunk-c", 0.5) ]
    |> List.sort (fun (id1, s1) (id2, s2) ->
           match Float.compare s2 s1 with
           | 0 -> String.compare id1 id2
           | c -> c)
  in
  Alcotest.(check (list string))
    "tie break id asc"
    [ "chunk-a"; "chunk-b"; "chunk-c" ]
    (List.map fst ranked)

let test_filtered_bm25_keeps_unfiltered_scores () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "keep.md" "# Keep\n\nunique_bm25_score_token alpha\n";
      upsert "drop.md" "# Drop\n\nunique_bm25_score_token beta\n";
      let unfiltered =
        match
          search conn ~mode:Search.Bm25 ~query:"unique_bm25_score_token"
            ~top:10 ~filter:None ~query_vec:None ~embedding_ready:false
            ~embedding_compatible:true ~provider_available:false ~covered:0
            ~total:2 ~worker_state:"idle" ~next_batch_at:None
        with
        | Error e -> Alcotest.fail (Search.show_error e)
        | Ok hits -> hits
      in
      let keep_score =
        List.find_map
          (fun h ->
            if h.Search.document_path = "keep.md" then h.score else None)
          unfiltered
      in
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "path",
                      Output.Json.Object
                        [
                          ("op", Output.Json.String "eq");
                          ("value", Output.Json.String "keep.md");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_bm25_score_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "only keep" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "path" "keep.md" h.Search.document_path;
              match (keep_score, h.score) with
              | Some expected, Some actual ->
                  Alcotest.(check (float 1e-9))
                    "score unchanged by filter" expected actual
              | _ -> Alcotest.fail "missing scores")
            hits)

let test_graph_links_sorted_by_raw_target () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "z.md" "# Z\n\nbody\n";
      upsert "a.md" "# A\n\nbody\n";
      upsert "hub.md" "# Hub\n\n[[z]] then [[a]] and [[missing]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_links conn ~document_path:"hub.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let targets =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "raw_target" fields with
                    | Some (Output.Json.String t) -> Some t
                    | _ -> None)
                | _ -> None)
              rows
          in
          Alcotest.(check (list string))
            "sorted raw_target"
            (List.sort String.compare targets)
            targets)

let test_empty_vault_sync_completes_without_provider () =
  with_ready_service ~vault_contents:[] (fun service _vault ->
      match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          Service.run_maintenance_once service;
          match
            Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
          with
          | Error e -> Alcotest.fail e.Error.message
          | Ok finished ->
              Alcotest.(check bool)
                "completed" true
                (Service_state.state finished = Service_state.Completed);
              match Service_state.summary finished with
              | Some (Service_state.Sync_summary s) ->
                  Alcotest.(check int) "no chunks" 0 s.total_chunks;
                  Alcotest.(check int) "none embedded" 0 s.embedded_chunks
              | _ -> Alcotest.fail "expected sync summary")

let test_startup_rebuild_resume_leaves_sync_for_maintenance () =
  with_ready_service ~startup:false ~vault_contents:[]
    (fun service _vault ->
      match Service.accept_sync service with
      | Error error -> Alcotest.fail error.Error.message
      | Ok job ->
              Service.resume_pending_rebuild service;
          Alcotest.(check bool)
            "structurally ready" true (Service.ready service);
          match
            Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
          with
          | Error error -> Alcotest.fail error.Error.message
          | Ok pending ->
              Alcotest.(check bool)
                "sync remains accepted" true
                (Service_state.state pending = Service_state.Accepted))

let test_sync_fails_when_embedding_provider_unavailable () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nsync_unavail_token\n") ]
    (fun service _vault ->
      (* No OPENROUTER_API_KEY / http client: worker is unavailable. *)
      match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          Service.run_maintenance_once service;
          match
            Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
          with
          | Error e -> Alcotest.fail e.Error.message
          | Ok finished ->
              Alcotest.(check bool)
                "failed" true
                (Service_state.state finished = Service_state.Failed);
              (match Service_state.error finished with
              | None -> Alcotest.fail "expected error"
              | Some err ->
                  Alcotest.(check string)
                    "code" "embedding_provider_unavailable" err.code);
              (* Structural BM25 still available. *)
              let status, body =
                call_handler service ~method_:"POST" ~path:"/search"
                  ~body:"{\"query\":\"sync_unavail_token\"}" ()
              in
              Alcotest.(check int) "bm25 ok" 200 status;
              match parse_json_body body with
              | Output.Json.List hits ->
                  Alcotest.(check bool) "has hits" true (hits <> [])
              | _ -> Alcotest.fail "expected list")

let test_neighborhood_shortest_hop_unique () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      (* seed -> mid -> leaf, plus direct seed -> leaf for a shorter hop. *)
      upsert "seed.md" "# Seed\n\n[[mid]] and [[leaf]]\n";
      upsert "mid.md" "# Mid\n\n[[leaf]]\n";
      upsert "leaf.md" "# Leaf\n\nbody\n";
      upsert "self.md" "# Self\n\n[[self]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_neighborhood conn ~document_path:"seed.md" ~depth:2 with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let pairs =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "document_path" fields,
                        List.assoc_opt "distance" fields )
                    with
                    | Some (Output.Json.String p), Some (Output.Json.Int d) ->
                        Some (p, d)
                    | _ -> None)
                | _ -> None)
              rows
          in
          let paths = List.map fst pairs in
          Alcotest.(check bool)
            "unique paths" true
            (List.length paths = List.length (List.sort_uniq String.compare paths));
          Alcotest.(check (option int))
            "seed distance 0" (Some 0) (List.assoc_opt "seed.md" pairs);
          Alcotest.(check (option int))
            "leaf shortest hop 1" (Some 1) (List.assoc_opt "leaf.md" pairs);
          Alcotest.(check (option int))
            "mid distance 1" (Some 1) (List.assoc_opt "mid.md" pairs);
          Alcotest.(check bool)
            "self not included" true (not (List.mem_assoc "self.md" pairs)))

let test_resume_preserves_sync_waiter_during_rebuild () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nwaiter_token\n") ]
    (fun service _vault ->
      let rebuild =
        match Service.accept_rebuild service with
        | Error e -> Alcotest.fail e.Error.message
        | Ok job -> job
      in
      let sync =
        match Service.accept_sync service with
        | Error e -> Alcotest.fail e.Error.message
        | Ok job -> job
      in
      Alcotest.(check bool)
        "both accepted before resume" true
        (Service_state.state rebuild = Service_state.Accepted
        && Service_state.state sync = Service_state.Accepted);
      (* Simulate restart: rebuild resumes first and finishes; sync waiter must
         keep the same accepted id until later maintenance starts it. *)
      Service.resume_pending_jobs service;
      (match
         Service.job_status service ~kind:Service_state.Rebuild ~id:(Service_state.id rebuild)
       with
      | Error e -> Alcotest.fail e.Error.message
      | Ok j ->
          Alcotest.(check string) "same rebuild id" (Service_state.id rebuild) (Service_state.id j);
          Alcotest.(check bool)
            "rebuild settled" true
            (Service_state.state j = Service_state.Completed || Service_state.state j = Service_state.Failed));
      (match Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync) with
      | Error e -> Alcotest.fail e.Error.message
      | Ok j ->
          Alcotest.(check string) "same sync id" (Service_state.id sync) (Service_state.id j);
          Alcotest.(check bool)
            "sync still accepted after rebuild resume" true
            (Service_state.state j = Service_state.Accepted));
      let rec start_sync n =
        Service.run_maintenance_once service;
        match Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync) with
        | Error e -> Alcotest.fail e.Error.message
        | Ok j when Service_state.state j = Service_state.Accepted && n > 0 -> start_sync (n - 1)
        | Ok j -> j
      in
      let j = start_sync 10 in
      Alcotest.(check string) "sync id preserved" (Service_state.id sync) (Service_state.id j);
      Alcotest.(check bool)
        "sync started or finished" true (Service_state.state j <> Service_state.Accepted))

let pending_job ~kind ~state ~id ~accepted_at =
  let accepted = Service_state.accepted_job ~kind ~id ~accepted_at in
  match state with
  | Service_state.Accepted -> accepted
  | Running -> (
      match Service_state.start_job ~started_at:accepted_at accepted with
      | Ok job -> job
      | Error message -> Alcotest.fail message)
  | Completed | Failed -> Alcotest.fail "pending fixture must be active"

let transitioned = function
  | Ok job -> job
  | Error message -> Alcotest.fail message

let valid_test_state = function
  | Ok state -> state
  | Error message -> Alcotest.fail message

let install_test_active state kind job =
  Service_state.install_active ~kind ~job state |> valid_test_state

let install_test_history state kind history =
  Service_state.with_history ~kind history state |> valid_test_state

let save_test_state state =
  match Service_state.save state with
  | Ok () -> ()
  | Error message -> Alcotest.fail message

let load_test_state () =
  match Service_state.load () with
  | Ok state -> state
  | Error message -> Alcotest.fail message

let failed_sync_retry ~id ~not_before ~attempts ~covered ~total =
  let accepted =
    Service_state.accepted_job ~kind:Service_state.Sync ~id
      ~accepted_at:(not_before -. 10.)
  in
  let running =
    match Service_state.start_job ~started_at:(not_before -. 9.) accepted with
    | Ok job -> job
    | Error message -> Alcotest.fail message
  in
  match
    Service_state.fail_job ~finished_at:(not_before -. 8.) ~generation:None
      ~summary:None
      ~error:
        {
          code = "embedding_provider_unavailable";
          message = "provider down";
          details =
            Output.Json.Object
              [
                ("covered_chunks", Output.Json.Int covered);
                ("total_chunks", Output.Json.Int total);
              ];
        }
      ~operational:
        (Some
           (Service_state.Sync_retry
              {
                attempts_in_cycle = attempts;
                not_before;
                retry_after_until = None;
                bypass_quiet = false;
                message = "provider down";
              }))
      running
  with
  | Ok job -> job
  | Error message -> Alcotest.fail message

let test_resume_running_sync_before_accepted_rebuild () =
  let now = Time_util.now_unix () in
  let sync =
    pending_job ~kind:Service_state.Sync ~state:Service_state.Running
      ~id:"running-sync" ~accepted_at:now
  in
  let rebuild =
    pending_job ~kind:Service_state.Rebuild ~state:Service_state.Accepted
      ~id:"older-accepted-rebuild" ~accepted_at:(now -. 10.)
  in
  with_ready_service ~vault_contents:[]
    ~restart_state:(fun persisted ->
      persisted
      |> fun state -> install_test_active state Service_state.Sync sync
      |> fun state -> install_test_active state Service_state.Rebuild rebuild)
    (fun service _vault ->
      Service.resume_pending_jobs service;
      let rebuild_after =
        match
          Service.job_status service ~kind:Service_state.Rebuild ~id:(Service_state.id rebuild)
        with
        | Ok job -> job
        | Error error -> Alcotest.fail error.Error.message
      in
      Alcotest.(check bool)
        "accepted rebuild still waits" true
        (Service_state.state rebuild_after = Service_state.Accepted);
      let sync_after =
        match Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync) with
        | Ok job -> job
        | Error error -> Alcotest.fail error.Error.message
      in
      Alcotest.(check bool)
        "running sync resumed" true (Service_state.state sync_after <> Service_state.Running))

let test_running_sync_reconciles_watch_before_completion () =
  let sync =
    pending_job ~kind:Service_state.Sync ~state:Service_state.Running
      ~id:"watch-during-sync" ~accepted_at:(Time_util.now_unix ())
  in
  with_ready_service ~vault_contents:[]
    ~restart_state:(fun persisted ->
      install_test_active persisted Service_state.Sync sync)
    (fun service vault ->
      (match Service.startup_reconcile service with
      | Ok () -> ()
      | Error message -> Alcotest.fail message);
      Service.resume_pending_rebuild service;
      write_file (Filename.concat vault "during.md")
        "# During\n\nwatch_during_running_sync_token\n";
      Alcotest.(check bool)
        "watched file exists" true
        (Sys.file_exists (Filename.concat vault "during.md"));
      Service.observe_watch_event service
        { Watcher.vault_path = Some "during.md"; kind = Watcher.Created };
      Service.run_maintenance_once service;
      (match Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync) with
      | Ok job ->
          Alcotest.(check bool)
            "pending manifest blocks completion" true
            (Service_state.state job = Service_state.Running)
      | Error error -> Alcotest.fail error.Error.message);
      Unix.sleepf 0.6;
      Alcotest.(check bool)
        "watched file still exists" true
        (Sys.file_exists (Filename.concat vault "during.md"));
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:"{\"ref\":\"during.md\"}" ()
      in
      Alcotest.(check int) "watched document queryable" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields ->
          Alcotest.(check bool)
            "watched document indexed" true
            (match List.assoc_opt "path" fields with
            | Some (Output.Json.String "during.md") -> true
            | _ -> false)
      | _ -> Alcotest.fail "expected note object");
      match Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync) with
      | Error error -> Alcotest.fail error.Error.message
      | Ok job ->
          Alcotest.(check bool)
            "did not complete pre-watch generation" true
            (Service_state.state job <> Service_state.Completed))

let test_resume_pending_sync_job () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nresume_sync_token\n") ]
    (fun service vault ->
      write_file (Filename.concat vault "b.md") "# B\n\nresume_sync_token\n";
      match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          Alcotest.(check bool)
            "accepted" true
            (Service_state.state job = Service_state.Accepted);
          (* Simulate restart before the accepted Sync runs. *)
              Service.resume_pending_jobs service;
          let rec pump n =
            Service.run_maintenance_once service;
            match
              Service.job_status service ~kind:Service_state.Sync
                ~id:(Service_state.id job)
            with
            | Error e -> Alcotest.fail e.Error.message
            | Ok j -> (
                match Service_state.state j with
                | Service_state.Accepted when n > 0 -> pump (n - 1)
                | _ -> j)
          in
          let finished = pump 20 in
          Alcotest.(check string) "same id" (Service_state.id job) (Service_state.id finished);
          Alcotest.(check bool)
            "left accepted" true
            (Service_state.state finished <> Service_state.Accepted);
          Alcotest.(check bool) "ready" true (Service.ready service);
          (* Structural resume indexed the new file. *)
          let status, body =
            call_handler service ~method_:"POST" ~path:"/search"
              ~body:"{\"query\":\"resume_sync_token\"}" ()
          in
          Alcotest.(check int) "search ok" 200 status;
          match parse_json_body body with
          | Output.Json.List hits ->
              let paths =
                List.filter_map
                  (function
                    | Output.Json.Object fields -> (
                        match List.assoc_opt "document_path" fields with
                        | Some (Output.Json.String p) -> Some p
                        | _ -> None)
                    | _ -> None)
                  hits
                |> List.sort_uniq String.compare
              in
              Alcotest.(check bool)
                "includes b.md" true (List.mem "b.md" paths)
          | _ -> Alcotest.fail "expected hit list")

let test_resume_pending_rebuild_job () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nresume_rebuild_token\n") ]
    (fun service _vault ->
      match Service.accept_rebuild service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          (* Simulate restart: resume_pending_jobs should continue the same id. *)
              Service.resume_pending_jobs service;
          let rec pump n =
            if n <= 0 then Alcotest.fail "rebuild did not complete"
            else (
              Service.run_maintenance_once service;
              match
                Service.job_status service ~kind:Service_state.Rebuild
                  ~id:(Service_state.id job)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j -> (
                  match Service_state.state j with
                  | Service_state.Completed -> j
                  | Failed ->
                      Alcotest.fail
                        (match Service_state.error j with
                        | Some err -> err.message
                        | None -> "rebuild failed")
                  | Accepted | Running -> pump (n - 1)))
          in
          let finished = pump 40 in
          Alcotest.(check string) "same id" (Service_state.id job) (Service_state.id finished);
          Alcotest.(check bool) "ready" true (Service.ready service))

let test_resume_running_rebuild_preserves_started_at () =
  let service_ref = ref None in
  let job_ref = ref None in
  let probed_http = ref false in
  let planner : Service.planner_runner =
    {
      run =
        (fun f ->
          (match (!probed_http, !service_ref, !job_ref) with
          | false, Some service, Some job ->
              probed_http := true;
              let health_status, _ =
                call_handler service ~method_:"GET" ~path:"/health" ()
              in
              Alcotest.(check int)
                "health available before resumed planning" 200 health_status;
              let job_status, _ =
                call_handler service ~method_:"GET"
                  ~path:("/rebuild/" ^ Service_state.id job) ()
              in
              Alcotest.(check int)
                "job status available before resumed planning" 200 job_status
          | _ -> ());
          f ());
    }
  in
  let started_at = 1_700_000_000. in
  let job =
    pending_job ~kind:Service_state.Rebuild ~state:Service_state.Running
      ~id:"running-rebuild-started-at" ~accepted_at:started_at
    |> Service_state.with_rebuild_mutation_started
    |> transitioned
  in
  job_ref := Some job;
  with_ready_service ~planner
    ~restart_state:(fun persisted ->
      install_test_active persisted Service_state.Rebuild job)
    ~vault_contents:[ ("a.md", "# A\n\nresume_started_at\n") ]
    (fun service _vault ->
      service_ref := Some service;
      Service.resume_pending_rebuild service;
      match
        Service.job_status service ~kind:Service_state.Rebuild ~id:(Service_state.id job)
      with
      | Error error -> Alcotest.fail error.Error.message
      | Ok resumed ->
          Alcotest.(check bool) "HTTP probed" true !probed_http;
          Alcotest.(check (option (float 0.001)))
            "original started_at" (Some started_at)
            (Service_state.started_at resumed);
          Alcotest.(check bool)
            "marked resume completed" true
            (Service_state.state resumed = Service_state.Completed);
          Alcotest.(check (option string))
            "terminal output clears marker" None
            (Option.map
               (fun error -> error.Service_state.code)
               (Service_state.error resumed)))

let check_failed_resumed_rebuild_recovery ~marked ~expect_rebuild_required =
  let unmarked_job =
    pending_job ~kind:Service_state.Rebuild ~state:Service_state.Running
      ~id:"running-rebuild-pre-mutation-failure"
      ~accepted_at:(Time_util.now_unix ())
  in
  let job =
    if marked then
      Service_state.with_rebuild_mutation_started unmarked_job |> transitioned
    else unmarked_job
  in
  with_ready_service
    ~restart_state:(fun persisted ->
      install_test_active persisted Service_state.Rebuild job)
    ~vault_contents:[ ("a.md", "# A\n\nresume_failure\n") ]
    (fun service vault ->
      let baseline =
        match Service.health service with
        | Ok health -> health
        | Error message -> Alcotest.fail message
      in
      Service.close service;
      Unix.unlink (Filename.concat vault "a.md");
      Unix.rmdir vault;
      Service.resume_pending_rebuild service;
      (match
         Service.job_status service ~kind:Service_state.Rebuild ~id:(Service_state.id job)
       with
      | Error error -> Alcotest.fail error.Error.message
      | Ok failed ->
          Alcotest.(check bool)
            "resumed rebuild failed" true
            (Service_state.state failed = Service_state.Failed);
          (match Service_state.error failed with
          | Some error ->
              Alcotest.(check string)
                "terminal error replaces mutation marker" "internal_error"
                error.code
          | None -> Alcotest.fail "failed Rebuild must expose its error"));
      Alcotest.(check bool)
        "failed resumed rebuild remains unready" false (Service.ready service);
      let status, body =
        call_handler service ~method_:"GET" ~path:"/health" ()
      in
      Alcotest.(check int) "recovery health status" 200 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "checks" fields with
          | Some (Output.Json.List checks) ->
              Alcotest.(check bool)
                "rebuild-required recovery matches durable phase"
                expect_rebuild_required
                (List.exists
                   (function
                     | Output.Json.Object check ->
                         List.assoc_opt "id" check
                         = Some (Output.Json.String "schema")
                         && List.assoc_opt "status" check
                            = Some (Output.Json.String "unhealthy")
                     | _ -> false)
                   checks);
              (match List.assoc_opt "corpus" fields with
              | Some (Output.Json.Object corpus) ->
                  Alcotest.(check bool)
                    "prior generation is preserved" true
                    (List.assoc_opt "generation" corpus
                    = Some
                        (Output.Json.Int
                           (Int64.to_int baseline.Health.generation)));
                  Alcotest.(check bool)
                    "prior document count is preserved" true
                    (List.assoc_opt "current_documents" corpus
                    = Some (Output.Json.Int baseline.current_documents))
              | _ -> Alcotest.fail "missing corpus health")
          | _ -> Alcotest.fail "missing health checks")
      | _ -> Alcotest.fail "health response must be an object")

let test_unmarked_resumed_rebuild_failure_preserves_corpus () =
  check_failed_resumed_rebuild_recovery ~marked:false
    ~expect_rebuild_required:false

let test_marked_resumed_rebuild_failure_requires_recovery () =
  check_failed_resumed_rebuild_recovery ~marked:true
    ~expect_rebuild_required:true

let test_health_nested_shape_and_ready_when_degraded () =
  with_ready_service
    ~vault_contents:[ ("ok.md", "# Ok\n\nhealth_nested_token\n") ]
    (fun service vault ->
      (* Create a stale document so corpus becomes degraded while ready. *)
      write_file (Filename.concat vault "stale.md") "# Stale\n\nbody\n";
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      (* Corrupt stale.md after index, then sync to mark stale. *)
      Out_channel.with_open_bin (Filename.concat vault "stale.md") (fun oc ->
          output_string oc "# Stale\n\n";
          output_string oc "\xff\xfe bad\n");
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      let status, body =
        call_handler service ~method_:"GET" ~path:"/health" ()
      in
      Alcotest.(check int) "health" 200 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          let top =
            List.map fst fields |> List.sort String.compare
          in
          Alcotest.(check (list string))
            "top keys"
            [
              "checks";
              "corpus";
              "embedding";
              "instance_id";
              "pid";
              "ready";
              "watcher";
            ]
            top;
          Alcotest.(check bool)
            "ready true" true
            (match List.assoc_opt "ready" fields with
            | Some (Output.Json.Bool true) -> true
            | _ -> false);
          (match List.assoc_opt "corpus" fields with
          | Some (Output.Json.Object corpus) ->
              let names =
                List.map fst corpus
                |> List.filter (fun n -> n <> "last_error")
                |> List.sort String.compare
              in
              Alcotest.(check (list string))
                "corpus keys"
                [
                  "current_documents";
                  "generation";
                  "stale_documents";
                  "status";
                  "unindexed_documents";
                ]
                names;
              Alcotest.(check bool)
                "degraded" true
                (match List.assoc_opt "status" corpus with
                | Some (Output.Json.String "degraded") -> true
                | Some (Output.Json.String "healthy") -> true
                | _ -> false)
          | _ -> Alcotest.fail "corpus");
          (match List.assoc_opt "watcher" fields with
          | Some (Output.Json.Object watcher) ->
              Alcotest.(check bool)
                "watcher status" true
                (match List.assoc_opt "status" watcher with
                | Some (Output.Json.String ("healthy" | "degraded")) -> true
                | _ -> false)
          | _ -> Alcotest.fail "watcher");
          match List.assoc_opt "embedding" fields with
          | Some (Output.Json.Object emb) ->
              let required =
                [
                  "covered_chunks";
                  "queue_size";
                  "status";
                  "total_chunks";
                  "worker_state";
                ]
              in
              List.iter
                (fun key ->
                  match List.assoc_opt key emb with
                  | None -> Alcotest.fail ("missing embedding." ^ key)
                  | Some _ -> ())
                required;
              (match List.assoc_opt "worker_state" emb with
              | Some (Output.Json.String state) ->
                  Alcotest.(check bool)
                    "worker_state enum" true
                    (List.mem state
                       [ "idle"; "waiting"; "running"; "backoff"; "unavailable" ])
              | _ -> Alcotest.fail "worker_state");
              (match List.assoc_opt "status" emb with
              | Some (Output.Json.String status) ->
                  Alcotest.(check bool)
                    "embedding status enum" true
                    (List.mem status [ "ready"; "incomplete"; "unavailable" ])
              | _ -> Alcotest.fail "embedding status")
          | _ -> Alcotest.fail "embedding")
      | _ -> Alcotest.fail "health object")

let test_search_hit_backlinks_cap_five () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\nunique_backlink_cap_token\n";
      List.iter
        (fun i ->
          let name = Printf.sprintf "src%02d.md" i in
          upsert name (Printf.sprintf "# Src%d\n\n[[target]]\n" i))
        (List.init 7 (fun i -> i + 1));
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match
        search conn ~mode:Search.Bm25 ~query:"unique_backlink_cap_token"
          ~top:5 ~filter:None ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [] -> Alcotest.fail "expected hit"
      | Ok (hit :: _) ->
          Alcotest.(check int) "cap five" 5 (List.length hit.backlinks);
          List.iter
            (fun (path, title) ->
              Alcotest.(check bool) "path" true (String.length path > 0);
              Alcotest.(check bool) "title" true (String.length title > 0))
            hit.backlinks)

let test_embedding_ready_requires_matching_generation () =
  with_db (fun conn embedding ->
      let source = "# GenMatch\n\nunique_gen_match_token\n" in
      match
        Project.of_source ~path:"g.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match doc.search_chunks with
          | [] -> Alcotest.fail "chunk"
          | chunk :: _ ->
              let vector = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items:[ (chunk.id, chunk.embedding_key, vector) ]
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              let generation =
                match Nema__Corpus_store.read_generation conn with
                | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                | Ok g -> g
              in
              (match
                 test_publish_embedding_state conn (Nema__Corpus_store.Ready generation)
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              (* Bump corpus generation: embeddings become generation-stale. *)
              (match test_bump_generation conn ~from_generation:generation with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok _ -> ());
              let embedding_ready =
                match Nema__Corpus_store.read_meta conn with
                | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                | Ok meta -> (
                    match meta.embedding with
                    | Nema__Corpus_store.Ready embedding_generation ->
                        Int64.equal embedding_generation meta.corpus_generation
                    | Incomplete -> false)
              in
              Alcotest.(check bool)
                "not ready after generation bump" true (not embedding_ready);
              let query_vec = [| 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. |] in
              match
                search conn ~mode:Search.Vector
                  ~query:"unique_gen_match_token" ~top:5 ~filter:None
                  ~query_vec:(Some query_vec) ~embedding_ready
                  ~embedding_compatible:true ~provider_available:true ~covered:1
                  ~total:1 ~worker_state:"idle" ~next_batch_at:None
              with
              | Error (Search.Api err) ->
                  Alcotest.(check string)
                    "incomplete" "embedding_incomplete"
                    (Error.code_to_string err.code)
              | Error e -> Alcotest.fail (Search.show_error e)
              | Ok _ -> Alcotest.fail "expected embedding_incomplete"))

let test_gate_writer_blocks_new_readers () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let gate = Nema__Gate.create () in
  let writer_holding = Atomic.make false in
  let reader_entered = Atomic.make false in
  let release_writer = Atomic.make false in
  Eio.Fiber.fork ~sw (fun () ->
      ignore
        (Nema__Gate.with_write gate (fun () ->
             Atomic.set writer_holding true;
             while not (Atomic.get release_writer) do
               Eio.Fiber.yield ()
             done;
             ())));
  while not (Atomic.get writer_holding) do
    Eio.Fiber.yield ()
  done;
  Eio.Fiber.fork ~sw (fun () ->
      ignore
        (Nema__Gate.with_read gate (fun () ->
             Atomic.set reader_entered true;
             ())));
  Eio.Time.sleep clock 0.05;
  Alcotest.(check bool)
    "reader waits for writer" false (Atomic.get reader_entered);
  Atomic.set release_writer true;
  let deadline = Unix.gettimeofday () +. 2.0 in
  while (not (Atomic.get reader_entered)) && Unix.gettimeofday () < deadline do
    Eio.Fiber.yield ()
  done;
  Alcotest.(check bool) "reader proceeds after write" true (Atomic.get reader_entered)

let test_frontmatter_rejects_unsupported_yaml_features () =
  let cases =
    [
      ( "anchor",
        "---\nvalue: &anchor 1\n---\n# A\n",
        "frontmatter anchors are not supported" );
      ( "yaml alias",
        "---\nvalue: *anchor\n---\n# A\n",
        "frontmatter aliases are not supported" );
      ( "yaml tag",
        "---\nvalue: !custom tagged\n---\n# A\n",
        "frontmatter tags are not supported" );
      ( "block scalar",
        "---\nvalue: |\n  multi\n---\n# A\n",
        "frontmatter block scalars are not supported" );
	      ( "invalid quoted escape",
	        "---\nvalue: \"a\\q\"\n---\n# A\n",
	        "frontmatter double-quoted escape \\q is invalid" );
    ]
  in
  List.iter
    (fun (name, source, needle) ->
      match Parser.parse source with
      | Ok _ -> Alcotest.fail (name ^ " should fail parse")
      | Error err ->
          Alcotest.(check int)
            (name ^ " source line") 4
            (Position.start_offset (Parse_error.position err));
          let message = Format.asprintf "%a" Parse_error.pp err in
          Alcotest.(check bool)
            (name ^ " message") true
            (let n = String.length needle in
             let rec loop i =
               i + n <= String.length message
               && (String.sub message i n = needle || loop (i + 1))
             in
             loop 0))
    cases

let test_ambiguous_frontmatter_alias_ref () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "a.md" "---\naliases: [Shared]\n---\n# A\n\nbody\n";
      upsert "b.md" "---\naliases: [Shared]\n---\n# B\n\nbody\n";
      match show_note conn ~ref:"Shared" with
      | Error (Note.Api err) ->
          Alcotest.(check string)
            "ambiguous" "ambiguous_reference"
            (Error.code_to_string err.code)
      | Error e -> Alcotest.fail (Note.show_error e)
      | Ok record ->
          Alcotest.fail ("expected ambiguous, got " ^ record.path))

let test_embedding_generation_still_current () =
  Alcotest.(check bool)
    "same generation" true
    (Nema__Corpus_store.generation_still_current ~generation_at_prepare:(Some 3L)
       ~generation_now:(Some 3L));
  Alcotest.(check bool)
    "superseded" false
    (Nema__Corpus_store.generation_still_current ~generation_at_prepare:(Some 3L)
       ~generation_now:(Some 4L));
  Alcotest.(check bool)
    "unknown prepare refuses publish" false
    (Nema__Corpus_store.generation_still_current ~generation_at_prepare:None
       ~generation_now:(Some 1L));
  Alcotest.(check bool)
    "unknown now refuses publish" false
    (Nema__Corpus_store.generation_still_current ~generation_at_prepare:(Some 1L)
       ~generation_now:None);
  Alcotest.(check bool)
    "both unknown refuses publish" false
    (Nema__Corpus_store.generation_still_current ~generation_at_prepare:None
       ~generation_now:None)

let test_frontmatter_alias_resolves_wikilink () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "notes/real.md"
        "---\naliases: [Nickname, Other Name]\n---\n# Real\n\nbody\n";
      upsert "src.md" "# Src\n\n[[Nickname]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let q =
        Db.Query.raw
          ~cypher:
            "MATCH (d:Document {path: $path})-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(t:Document) RETURN t.path AS target"
          ~params:[ Db.Param.string "path" "src.md" ]
          ~decode:Db.Decode.(string "target")
          ()
      in
      (match Db.Connection.query conn q with
      | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
      | Ok [ "notes/real.md" ] -> ()
      | Ok [] -> Alcotest.fail "alias wikilink unresolved"
      | Ok other ->
          Alcotest.fail
            ("expected notes/real.md, got " ^ String.concat "," other));
      match show_note conn ~ref:"Nickname" with
      | Error e -> Alcotest.fail (Note.show_error e)
      | Ok record ->
          Alcotest.(check string) "note show alias" "notes/real.md" record.path)

let test_health_compact_json_drops_checks () =
  let full =
    Output.Json.Object
      [
        ("pid", Output.Json.Int 1);
        ("instance_id", Output.Json.String "i");
        ("ready", Output.Json.Bool true);
        ( "checks",
          Output.Json.List
            [
              Output.Json.Object
                [ ("id", Output.Json.String "corpus") ];
            ] );
      ]
  in
  match Health.compact_json full with
  | Output.Json.Object fields ->
      Alcotest.(check bool)
        "no checks" true
        (not (List.mem_assoc "checks" fields));
      Alcotest.(check bool) "keeps pid" true (List.mem_assoc "pid" fields);
      Alcotest.(check bool)
        "keeps ready" true (List.mem_assoc "ready" fields)
  | _ -> Alcotest.fail "expected object"

let test_search_payload_omits_empty_breadcrumb () =
  let title = "Note Title" in
  let with_bc =
    Search_payload.make_search_text ~title ~breadcrumb:"Parent > Child"
      ~text:"body"
  in
  let without_bc =
    Search_payload.make_search_text ~title ~breadcrumb:"" ~text:"body"
  in
  Alcotest.(check string)
    "with breadcrumb" "Note Title\nParent > Child\n\nbody" with_bc;
  Alcotest.(check string) "omit empty breadcrumb" "Note Title\n\nbody" without_bc

let test_search_payload_clips_with_ellipsis () =
  let title = String.make 2000 'x' in
  let breadcrumb = String.make 2000 'y' in
  (* Multibyte codepoint near the cut so clipping stays UTF-8 safe. *)
  let title_utf8 = String.make 1020 'a' ^ "éééé" in
  let clipped_title = Search_payload.clip_utf8 ~max_bytes:1024 title_utf8 in
  Alcotest.(check bool)
    "title clipped" true
    (String.length clipped_title <= Search_payload.max_title_bytes);
  Alcotest.(check bool)
    "ellipsis suffix" true
    (String.ends_with ~suffix:"…" clipped_title);
  let search_text =
    Search_payload.make_search_text ~title ~breadcrumb ~text:"body"
  in
  Alcotest.(check bool)
    "payload bound" true
    (String.length search_text <= Search_payload.max_payload_bytes);
  Alcotest.(check bool)
    "title line clipped" true
    (let line =
       match String.split_on_char '\n' search_text with
       | h :: _ -> h
       | [] -> ""
     in
     String.length line <= Search_payload.max_title_bytes
     && String.ends_with ~suffix:"…" line)

let test_graph_links_accept_basename_ref () =
  with_ready_service
    ~vault_contents:
      [
        ("folder/target.md", "# Target\n\nbody\n");
        ("notes/src.md", "# Src\n\n[[target]]\n");
      ]
    (fun service _vault ->
      (* Basename ref resolves like note show (grph-ref1). *)
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/links"
          ~body:"{\"ref\":\"src\"}" ()
      in
      Alcotest.(check int) "status" 200 status;
      match Output.Json.parse body with
      | Error message -> Alcotest.fail message
      | Ok (Output.Json.List rows) ->
          Alcotest.(check bool) "has rows" true (rows <> []);
          let has_link =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "kind" fields,
                        List.assoc_opt "resolved" fields,
                        List.assoc_opt "target" fields )
                    with
                    | ( Some (Output.Json.String "link"),
                        Some (Output.Json.Bool true),
                        Some (Output.Json.Object target) ) -> (
                        match List.assoc_opt "document_path" target with
                        | Some (Output.Json.String "folder/target.md") -> true
                        | _ -> false)
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool) "resolved link via basename" true has_link
      | Ok _ -> Alcotest.fail "expected array")

let test_rebuild_required_blocks_queries () =
  let vault = temp_dir "nema-vault-rbld-req" in
  let state = temp_dir "nema-state-rbld-req" in
  let config_home = temp_dir "nema-config-rbld-req" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  write_file (Filename.concat vault "a.md")
    "# A\n\nunique_rebuild_required_token\n";
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      match
        Db.open_fresh ~path:(Paths.database_path ()) ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn -> (
          Db.close_connection conn;
          match
            Db.open_existing ~path:(Paths.database_path ())
              ~embedding_config:embedding
          with
          | Error e -> Alcotest.fail (Db.show_error e)
          | Ok { conn; embedding_compatible; rebuild_required = _ } ->
              Fun.protect
                ~finally:(fun () -> Db.close_connection conn)
                (fun () ->
                  let rebuild_required =
                    Some "database does not satisfy the fixed physical schema"
                  in
                  let service =
                    create_service ~config:cfg ~conn ~embedding_compatible
                      ?rebuild_required ~instance_id:"rbld-req"
                      ~base_url:"http://127.0.0.1:0" ()
                  in
                  Service.resume_pending_jobs service;
                  Alcotest.(check bool)
                    "resume cannot override rebuild requirement" false
                    (Service.ready service);
                  (* Rebuild-required is one closed unavailable state, not a
                     second flag layered on top of generic unreadiness. *)
                  let status, body =
                    call_handler service ~method_:"POST" ~path:"/search"
                      ~body:"{\"query\":\"unique_rebuild_required_token\"}" ()
                  in
                  Alcotest.(check int) "http status" 409 status;
                  match Output.Json.parse body with
                  | Error message -> Alcotest.fail message
                  | Ok (Output.Json.Object fields) -> (
                      match List.assoc_opt "error" fields with
                      | Some (Output.Json.Object err) -> (
                          match List.assoc_opt "code" err with
                          | Some (Output.Json.String code) ->
                              Alcotest.(check string)
                                "rebuild_required" "rebuild_required" code
                          | _ -> Alcotest.fail "missing code")
                      | _ -> Alcotest.fail "missing error")
                  | Ok _ -> Alcotest.fail "expected object")))

let test_local_markdown_link_resolves () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "dir/child/target.md" "# Target\n\nbody\n";
      upsert "dir/source.md"
        "# Source\n\nSee [note](child/target.md) and [section](child/target.md#Target).\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let q =
        Db.Query.raw
          ~cypher:
            "MATCH (d:Document {path: $path})-[:HasReference]->(r:Reference) WHERE r.origin = 'markdown_link' OPTIONAL MATCH (r)-[:ResolvesToDocument]->(td:Document) OPTIONAL MATCH (r)-[:ResolvesToSection]->(ts:Section) RETURN r.raw_target AS raw_target, r.kind AS kind, td.path AS doc_path, ts.heading AS heading ORDER BY r.raw_target"
          ~params:[ Db.Param.string "path" "dir/source.md" ]
          ~decode:
            Db.Decode.(
              tuple2
                (tuple2 (string "raw_target") (string "kind"))
                (tuple2 (value "doc_path") (value "heading")))
          ()
      in
      match Db.Connection.query conn q with
      | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
      | Ok rows ->
          Alcotest.(check bool) "has markdown_link refs" true (rows <> []);
          List.iter
            (fun ((raw_target, kind), (doc_path, heading)) ->
              Alcotest.(check string) "kind link" "link" kind;
              match raw_target with
              | "child/target.md" -> (
                  match doc_path with
                  | Db.Value.String "dir/child/target.md" -> ()
                  | _ -> Alcotest.fail "doc link unresolved")
              | "child/target.md#Target" -> (
                  match (doc_path, heading) with
                  | _, Db.Value.String "Target" -> ()
                  | Db.Value.String "dir/child/target.md", _ -> ()
                  | _ -> Alcotest.fail "heading link unresolved")
              | other -> Alcotest.fail ("unexpected raw_target: " ^ other))
            rows;
          match graph_links conn ~document_path:"dir/source.md" with
          | Error e -> Alcotest.fail (Graph_query.show_error e)
          | Ok links ->
              let resolved =
                List.exists
                  (function
                    | Output.Json.Object fields -> (
                        match
                          ( List.assoc_opt "resolved" fields,
                            List.assoc_opt "kind" fields )
                        with
                        | ( Some (Output.Json.Bool true),
                            Some (Output.Json.String "link") ) ->
                            true
                        | _ -> false)
                    | _ -> false)
                  links
              in
              Alcotest.(check bool) "graph links resolved" true resolved)

let test_sync_honors_embedding_retry_delay () =
  let vault = temp_dir "nema-vault-sync-fail" in
  let state = temp_dir "nema-state-sync-fail" in
  let config_home = temp_dir "nema-config-sync-fail" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  Unix.putenv "OPENROUTER_API_KEY" "test-key-for-sync-fail";
  write_file (Filename.concat vault "a.md") "# A\n\nneeds_embed_sync_fail\n";
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      match
        Db.open_fresh ~path:(Paths.database_path ()) ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn ->
          Eio_main.run @@ fun env ->
          Eio.Switch.run @@ fun sw ->
              let client =
                Eta_http_eio.Client.make_h1 ~sw ~net:(Eio.Stdenv.net env) ()
              in
              let effects : Service.effect_runner =
                {
                  run =
                    (fun _effect ->
                      Error
                        (Query_embed.make_error ~retry_after_s:60.
                           "provider down"));
                  run_io = run_eta_effect;
                }
              in
              let embedding_provider =
                Service.Openrouter
                  { api_key = Eta_ai.api_key "test-key-for-sync-fail"; http = client }
              in
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible:true
                  ~effects ~embedding_provider ~instance_id:"sync-fail-instance"
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Fun.protect
                ~finally:(fun () ->
                  Service.close service;
                  Db.close_connection conn;
                  Unix.putenv "OPENROUTER_API_KEY" "")
                (fun () ->
              (match Service.startup_reconcile service with
              | Error message -> Alcotest.fail message
              | Ok () -> ());
              Service.resume_pending_rebuild service;
              let job =
                match Service.accept_sync service with
                | Error e -> Alcotest.fail e.Error.message
                | Ok j -> j
              in
              (* Start Sync (structural + first embed attempt). *)
              Service.run_maintenance_once service;
              let next_batch_at =
                match Service.health service with
                | Error message -> Alcotest.fail message
                | Ok h -> (
                    match h.Health.next_batch_at with
                    | Some value -> value
                    | None -> Alcotest.fail "expected scheduled retry")
              in
              let persisted = load_test_state () in
              (match persisted.sync.active with
              | Some job -> (
                  match
                    (Service_state.error job, Service_state.operational job)
                  with
                  | None, Some (Service_state.Sync_retry retry) ->
                  Alcotest.(check int)
                    "retry attempt persisted" 1 retry.attempts_in_cycle;
                  Alcotest.(check string)
                    "retry deadline persisted" next_batch_at
                    (Time_util.to_rfc3339 retry.not_before);
                  Alcotest.(check (option string))
                    "provider deadline persisted" (Some next_batch_at)
                    (Option.map Time_util.to_rfc3339 retry.retry_after_until);
                  Alcotest.(check bool)
                    "quiet bypass persisted" true retry.bypass_quiet
                  | _ -> Alcotest.fail "running Sync retry was not persisted")
              | None -> Alcotest.fail "running Sync retry was not persisted");
              let restarted =
                create_service ~config:cfg ~conn ~embedding_compatible:true
                  ~effects ~embedding_provider
                  ~instance_id:"sync-fail-restarted"
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Fun.protect ~finally:(fun () -> Service.close restarted) (fun () ->
                  match Service.health restarted with
                  | Error message -> Alcotest.fail message
                  | Ok h ->
                      Alcotest.(check string)
                        "restart restores deadline" next_batch_at
                        (Option.value h.Health.next_batch_at ~default:"");
                      Alcotest.(check string)
                        "restart restores backoff" "backoff"
                        (Health.worker_state_to_string h.worker_state));
              let status, body =
                call_handler service ~method_:"POST" ~path:"/vsearch"
                  ~body:{|{"query":"needs_embed_sync_fail"}|} ()
              in
              Alcotest.(check int) "incomplete http" 409 status;
              (match parse_json_body body with
              | Output.Json.Object fields -> (
                  match List.assoc_opt "error" fields with
                  | Some (Output.Json.Object error) -> (
                      match List.assoc_opt "details" error with
                      | Some (Output.Json.Object details) ->
                          Alcotest.(check bool)
                            "next retry in incomplete details" true
                            (List.assoc_opt "next_batch_at" details
                            = Some (Output.Json.String next_batch_at))
                      | _ -> Alcotest.fail "missing details")
                  | _ -> Alcotest.fail "missing error")
              | _ -> Alcotest.fail "expected error object");
              Service.process_embeddings_once service ~bypass_quiet:true;
              Service.process_embeddings_once service ~bypass_quiet:true;
              Service.process_embeddings_once service ~bypass_quiet:true;
              match
                Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok running ->
                  Alcotest.(check bool)
                    "sync remains running during Retry-After" true
                    (Service_state.state running = Service_state.Running);
                  match Service.health service with
                  | Error message -> Alcotest.fail message
                  | Ok h ->
                      Alcotest.(check string)
                        "retry deadline unchanged" next_batch_at
                        (Option.value h.Health.next_batch_at ~default:"")))

let test_repeated_retry_after_attempts_are_bounded () =
  let vault = temp_dir "nema-vault-repeated-retry-after" in
  let state = temp_dir "nema-state-repeated-retry-after" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "OPENROUTER_API_KEY" "repeated-retry-after-key";
  write_file (Filename.concat vault "a.md") "# A\n\nrepeated_retry_after\n";
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      match
        Db.open_fresh ~path:(Paths.database_path ()) ~embedding_config:embedding
      with
      | Error error -> Alcotest.fail (Db.show_error error)
      | Ok conn ->
          Eio_main.run @@ fun env ->
          Eio.Switch.run @@ fun sw ->
              let client =
                Eta_http_eio.Client.make_h1 ~sw ~net:(Eio.Stdenv.net env) ()
              in
              let calls = ref 0 in
              let effects : Service.effect_runner =
                {
                  run =
                    (fun _effect ->
                      incr calls;
                      Error
                        (Query_embed.make_error ~retry_after_s:0.001
                           (Printf.sprintf "provider failure %d" !calls)));
                  run_io = run_eta_effect;
                }
              in
              let embedding_provider =
                Service.Openrouter
                  {
                    api_key = Eta_ai.api_key "repeated-retry-after-key";
                    http = client;
                  }
              in
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible:true
                  ~effects ~embedding_provider
                  ~instance_id:"repeated-retry-after"
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Fun.protect
                ~finally:(fun () ->
                  Service.close service;
                  Db.close_connection conn;
                  Unix.putenv "OPENROUTER_API_KEY" "")
                (fun () ->
              (match Service.startup_reconcile service with
              | Error message -> Alcotest.fail message
              | Ok () -> ());
              Service.resume_pending_rebuild service;
              let job =
                match Service.accept_sync service with
                | Error error -> Alcotest.fail error.Error.message
                | Ok job -> job
              in
              Service.run_maintenance_once service;
              for _ = 2 to 4 do
                Unix.sleepf 0.01;
                Service.process_embeddings_once service ~bypass_quiet:true
              done;
              Alcotest.(check int) "four provider responses" 4 !calls;
              match
                Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
              with
              | Error error -> Alcotest.fail error.Error.message
              | Ok running ->
                  Alcotest.(check bool)
                    "Retry-After keeps Sync running" true
                    (Service_state.state running = Service_state.Running);
                  (match Service_state.sync_retry running with
                  | Some retry ->
                      Alcotest.(check string)
                        "newest error persisted"
                        "provider failure 4" retry.message;
                      Alcotest.(check int)
                        "attempt counter saturates at three" 3
                        retry.attempts_in_cycle
                  | None -> Alcotest.fail "missing running retry error")))

let test_restart_restores_failed_sync_cooldown () =
  with_db (fun conn embedding ->
      let state_home = temp_dir "nema-failed-sync-cooldown" in
      let vault = temp_dir "nema-failed-sync-vault" in
      Unix.putenv "XDG_STATE_HOME" state_home;
      Unix.putenv "OPENROUTER_API_KEY" "failed-sync-cooldown-key";
      let doc =
        match
          Project.of_source ~path:"retry.md"
            ~source:"# Retry\n\nautomatic_retry_after_restart\n"
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let not_before = Time_util.now_unix () -. 1. in
      let not_before_text = Time_util.to_rfc3339 not_before in
      let failed =
        failed_sync_retry ~id:"failed-sync-cooldown" ~not_before ~attempts:0
          ~covered:0 ~total:1
      in
      save_test_state
        (install_test_history Service_state.empty Service_state.Sync [ failed ]);
      let cfg =
        make_config vault
      in
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
          let client =
            Eta_http_eio.Client.make_h1 ~sw ~net:(Eio.Stdenv.net env) ()
          in
          let effects : Service.effect_runner =
            {
              run =
                (fun _effect ->
                  Error
                    (Query_embed.make_error ~retry_after_s:120.
                       "newest automatic failure"));
              run_io = run_eta_effect;
            }
          in
          let embedding_provider =
            Service.Openrouter
              {
                api_key = Eta_ai.api_key "failed-sync-cooldown-key";
                http = client;
              }
          in
          let service =
            create_service ~config:cfg ~conn ~embedding_compatible:true
              ~effects ~embedding_provider ~instance_id:"failed-sync-restart"
              ~base_url:"http://127.0.0.1:0" ()
          in
          Fun.protect
            ~finally:(fun () ->
              Service.close service;
              Unix.putenv "OPENROUTER_API_KEY" "")
            (fun () ->
          Service.process_embeddings_once service ~bypass_quiet:false;
          let persisted = load_test_state () in
          let refreshed_deadline, refreshed_message =
            match persisted.sync.history with
            | job :: _ -> (
                match Service_state.sync_retry job with
                | Some retry ->
                    (Time_util.to_rfc3339 retry.not_before, retry.message)
                | None -> Alcotest.fail "failed retry state is missing")
            | _ -> Alcotest.fail "missing failed Sync history"
          in
          Alcotest.(check string)
            "new automatic error persisted"
            "newest automatic failure" refreshed_message;
          Alcotest.(check bool)
            "automatic cooldown refreshed" true
            (refreshed_deadline <> not_before_text);
          let restarted =
            create_service ~config:cfg ~conn ~embedding_compatible:true
              ~effects ~embedding_provider
              ~instance_id:"failed-sync-restarted"
              ~base_url:"http://127.0.0.1:0" ()
          in
          Fun.protect ~finally:(fun () -> Service.close restarted) (fun () ->
              match Service.health restarted with
              | Error message -> Alcotest.fail message
              | Ok health ->
                  Alcotest.(check string)
                    "refreshed cooldown survives restart" refreshed_deadline
                    (Option.value health.Health.next_batch_at ~default:"");
                  Alcotest.(check string)
                    "worker remains in cooldown" "backoff"
                    (Health.worker_state_to_string health.worker_state))))

let test_automatic_retry_success_clears_failed_sync_cooldown () =
  with_db (fun conn embedding ->
      let state_home = temp_dir "nema-auto-retry-success" in
      let vault = temp_dir "nema-auto-retry-success-vault" in
      Unix.putenv "XDG_STATE_HOME" state_home;
      Unix.putenv "OPENROUTER_API_KEY" "auto-retry-success-key";
      let doc =
        match
          Project.of_source ~path:"retry.md"
            ~source:"# Retry\n\nautomatic_retry_success\n"
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let chunks = doc.search_chunks in
      if chunks = [] then Alcotest.fail "missing retry SearchChunk";
      let vector = List.init embedding.dimensions (fun _ -> 0.25) in
      let literal =
        match Db.vector_literal vector with
        | Ok literal -> literal
        | Error message -> Alcotest.fail message
      in
      List.iter
        (fun (chunk : Project.search_chunk) ->
          match
            Db.Connection.exec conn
              ~params:
                [
                  Db.Param.string "key" chunk.embedding_key;
                  Db.Param.string "hash" embedding.hash;
                ]
              (Printf.sprintf
                 "CREATE (:EmbeddingCache {key: $key, embedding_config_hash: $hash, vector: %s})"
                 literal)
          with
          | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
          | Ok () -> ())
        chunks;
      let failed =
        failed_sync_retry ~id:"auto-retry-success"
          ~not_before:(Time_util.now_unix () -. 1.) ~attempts:1 ~covered:0
          ~total:(List.length chunks)
      in
      save_test_state
        (install_test_history Service_state.empty Service_state.Sync [ failed ]);
      let cfg =
        make_config vault
      in
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
          let client =
            Eta_http_eio.Client.make_h1 ~sw ~net:(Eio.Stdenv.net env) ()
          in
          let effects : Service.effect_runner =
            {
              run =
                (fun _effect ->
                  Error
                    (Query_embed.make_error
                       "provider must not be called after cache hit"));
              run_io = run_eta_effect;
            }
          in
          let embedding_provider =
            Service.Openrouter
              {
                api_key = Eta_ai.api_key "auto-retry-success-key";
                http = client;
              }
          in
          let service =
            create_service ~config:cfg ~conn ~embedding_compatible:true
              ~effects ~embedding_provider ~instance_id:"auto-retry-success"
              ~base_url:"http://127.0.0.1:0" ()
          in
          Fun.protect
            ~finally:(fun () ->
              Service.close service;
              Unix.putenv "OPENROUTER_API_KEY" "")
            (fun () ->
          Service.process_embeddings_once service ~bypass_quiet:false;
          let persisted = load_test_state () in
          (match persisted.sync.history with
          | job :: _ -> (
              match Service_state.error job with
              | Some error -> (
                  match error.details with
                  | Output.Json.Object fields ->
                      Alcotest.(check (list string))
                        "successful automatic retry clears cooldown fields"
                        [ "covered_chunks"; "total_chunks" ]
                        (List.map fst fields |> List.sort String.compare)
                  | _ -> Alcotest.fail "failed Sync details must be an object")
              | None -> Alcotest.fail "failed Sync history has no error")
          | _ -> Alcotest.fail "missing failed Sync history");
          let restarted =
            create_service ~config:cfg ~conn ~embedding_compatible:true
              ~effects ~embedding_provider
              ~instance_id:"auto-retry-success-restarted"
              ~base_url:"http://127.0.0.1:0" ()
          in
          Fun.protect ~finally:(fun () -> Service.close restarted) (fun () ->
              match Service.health restarted with
              | Error message -> Alcotest.fail message
              | Ok health ->
                  Alcotest.(check (option string))
                    "restart has no stale retry deadline" None
                    health.Health.next_batch_at;
                  Alcotest.(check (option string))
                    "restart has no stale retry error" None
                    health.embedding_last_error)))

let test_persisted_retry_does_not_override_missing_api_key () =
  with_db (fun conn _embedding ->
      let state_home = temp_dir "nema-retry-no-key" in
      let vault = temp_dir "nema-retry-no-key-vault" in
      Unix.putenv "XDG_STATE_HOME" state_home;
      Unix.putenv "OPENROUTER_API_KEY" "";
      let failed =
        failed_sync_retry ~id:"retry-no-key"
          ~not_before:(Time_util.now_unix () +. 300.) ~attempts:1 ~covered:0
          ~total:1
      in
      save_test_state
        (install_test_history Service_state.empty Service_state.Sync [ failed ]);
      let cfg =
        make_config vault
      in
      let service =
        create_service ~config:cfg ~conn ~embedding_compatible:true
          ~instance_id:"retry-no-key" ~base_url:"http://127.0.0.1:0" ()
      in
      Fun.protect ~finally:(fun () -> Service.close service) (fun () ->
          match Service.health service with
          | Error message -> Alcotest.fail message
          | Ok health ->
              Alcotest.(check string)
                "missing key remains intrinsically unavailable" "unavailable"
                (Health.worker_state_to_string health.Health.worker_state);
              Alcotest.(check (option string))
                "persisted deadline is not active" None health.next_batch_at;
              Alcotest.(check (option string))
                "intrinsic error is preserved"
                (Some "OPENROUTER_API_KEY is not set")
                health.embedding_last_error))

let test_embedding_provider_is_fixed_at_construction () =
  with_db (fun conn _embedding ->
      let state_home = temp_dir "nema-fixed-provider-state" in
      let vault = temp_dir "nema-fixed-provider-vault" in
      Unix.putenv "XDG_STATE_HOME" state_home;
      let cfg = make_config vault in
      (match Paths.ensure_state_dir () with
      | Error message -> Alcotest.fail message
      | Ok () -> ());
      Unix.putenv "OPENROUTER_API_KEY" "added-after-construction";
      let service =
        create_service ~config:cfg ~conn ~embedding_compatible:true
          ~embedding_provider:
            (Service.Provider_unavailable "provider unavailable at startup")
          ~instance_id:"fixed-provider" ~base_url:"http://127.0.0.1:0" ()
      in
      Fun.protect
        ~finally:(fun () ->
          Service.close service;
          Unix.putenv "OPENROUTER_API_KEY" "")
        (fun () ->
          match Service.health service with
          | Error message -> Alcotest.fail message
          | Ok health ->
              Alcotest.(check string)
                "runtime remains unavailable" "unavailable"
                (Health.worker_state_to_string health.worker_state);
              Alcotest.(check (option string))
                "construction-time reason is retained"
                (Some "provider unavailable at startup")
                health.embedding_last_error))

let test_no_pending_embeddings_clear_retry_without_provider () =
  with_db (fun conn embedding ->
      let state_home = temp_dir "nema-no-pending-retry" in
      let vault = temp_dir "nema-no-pending-vault" in
      Unix.putenv "XDG_STATE_HOME" state_home;
      Unix.putenv "OPENROUTER_API_KEY" "";
      let doc =
        match
          Project.of_source ~path:"cached.md" ~source:"cached body\n"
            ~embedding_config:embedding
        with
        | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let chunk =
        match doc.search_chunks with
        | chunk :: _ -> chunk
        | [] -> Alcotest.fail "expected cached SearchChunk"
      in
      (match
         publish_embeddings conn ~embedding_config:embedding
           ~items:
             [
               ( chunk.id,
                 chunk.embedding_key,
                 [ 0.1; 0.2; 0.3; 0.4; 0.5; 0.6; 0.7; 0.8 ] );
             ]
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      (match
         Db.Connection.exec conn
           ~params:[ Db.Param.string "id" chunk.id ]
           "MATCH (c:SearchChunk {id: $id}) DETACH DELETE c"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      (match
         Db.Connection.exec conn
           ~params:
             [
               Db.Param.string "id" chunk.id;
               Db.Param.string "section_id" chunk.section_id;
               Db.Param.int "byte_start" (Int64.of_int chunk.byte_start);
               Db.Param.int "byte_end" (Int64.of_int chunk.byte_end);
               Db.Param.string "text" chunk.text;
               Db.Param.string "search_text" chunk.search_text;
               Db.Param.string "embedding_key" chunk.embedding_key;
             ]
           "MATCH (s:Section {id: $section_id}) CREATE (c:SearchChunk {id: $id, section_id: $section_id, byte_start: $byte_start, byte_end: $byte_end, text: $text, search_text: $search_text, embedding_key: $embedding_key, embedding_input_changed_at: timestamp('2020-01-01T00:00:00Z'), embedding: NULL}) CREATE (s)-[:HasSearchChunk]->(c)"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      let not_before = Time_util.now_unix () +. 300. in
      let running =
        let accepted =
          Service_state.accepted_job ~kind:Service_state.Sync
            ~id:"no-pending-retry" ~accepted_at:(not_before -. 10.)
        in
        let running =
          match Service_state.start_job ~started_at:(not_before -. 9.) accepted with
          | Ok job -> job
          | Error message -> Alcotest.fail message
        in
        Service_state.with_sync_retry running
          {
            attempts_in_cycle = 1;
            not_before;
            retry_after_until = None;
            bypass_quiet = true;
            message = "provider cooldown";
          }
        |> transitioned
      in
      save_test_state
        (install_test_active Service_state.empty Service_state.Sync running);
      let cfg =
        make_config vault
      in
      let service =
        create_service ~config:cfg ~conn ~embedding_compatible:true
          ~instance_id:"no-pending" ~base_url:"http://127.0.0.1:0" ()
      in
      Fun.protect ~finally:(fun () -> Service.close service) (fun () ->
          Service.process_embeddings_once service ~bypass_quiet:true;
          (match Service.health service with
          | Error message -> Alcotest.fail message
          | Ok health ->
              Alcotest.(check string) "worker unavailable" "unavailable"
                (Health.worker_state_to_string health.worker_state);
              Alcotest.(check (option string)) "retry deadline cleared" None
                health.next_batch_at;
              Alcotest.(check (option string)) "intrinsic provider error"
                (Some "OPENROUTER_API_KEY is not set")
                health.embedding_last_error;
              Alcotest.(check string) "provider remains unavailable" "unavailable"
                (Health.embedding_status_to_string health.embedding_status));
          match (load_test_state ()).sync.active with
          | Some job when Option.is_none (Service_state.error job) -> ()
          | _ -> Alcotest.fail "persisted retry details were not cleared"))

let test_property_wikilink_reference_resolves () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\nbody\n";
      upsert "source.md"
        "---\nrelated: \"[[target]]\"\n---\n# Source\n\nunique_prop_ref_token\n";
      upsert "other.md" "# Other\n\nunique_prop_ref_token\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let q =
        Db.Query.raw
          ~cypher:
            "MATCH (d:Document {path: $path})-[:HasReference]->(r:Reference)-[:ResolvesToDocument]->(t:Document) WHERE r.kind = 'property' RETURN r.property_path AS property_path, t.path AS target_path, r.origin AS origin"
          ~params:[ Db.Param.string "path" "source.md" ]
          ~decode:
            Db.Decode.(
              tuple3 (string "property_path") (string "target_path")
                (string "origin"))
          ()
      in
      (match Db.Connection.query conn q with
      | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
      | Ok [] -> Alcotest.fail "expected resolved property reference"
      | Ok ((property_path, target_path, origin) :: _) ->
          Alcotest.(check string) "property path" "/related" property_path;
          Alcotest.(check string) "target" "target.md" target_path;
          Alcotest.(check string) "origin frontmatter" "frontmatter" origin);
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "reference",
                      Output.Json.Object
                        [
                          ("direction", Output.Json.String "outgoing");
                          ("document_path", Output.Json.String "target.md");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_prop_ref_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string)
                "source only" "source.md" h.Search.document_path)
            hits)

let test_repeated_property_references_have_distinct_ids () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok document -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) document
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n";
      let source =
	        "---\nleft: \"[[target]]\"\nright: \"[[target]]\"\nnoise: \"[[wrong]] suffix\"\nescaped: \"[[ta\\u0072get]]\"\nfully_escaped: \"\\u005b\\u005btarget\\u005d\\u005d\"\nmany:\n  - \"[[target]]\"\n  - \"[[target]]\"\nescaped_many:\n  - \"[[ta\\u0072get]]\"\nroot:\n  left: \"[[target]]\"\n  right: \"[[target]]\"\nobjects:\n  - left: \"[[target]]\"\n    right: \"[[target]]\"\n  - left: \"[[target]]\"\n    right: \"[[target]]\"\n\"quoted key\": \"[[target]]\"\n---\n# Source\n\n[[target]]\n"
      in
      upsert "source.md" source;
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let q =
        Db.Query.raw
          ~cypher:
            "MATCH (d:Document {path: $path})-[:HasReference]->(r:Reference) WHERE r.kind = 'property' RETURN r.id AS id, r.property_path AS property_path, r.byte_start AS byte_start, r.byte_end AS byte_end ORDER BY r.id"
          ~params:[ Db.Param.string "path" "source.md" ]
          ~decode:
            Db.Decode.
              (tuple2
                 (tuple2 (string "id") (string "property_path"))
                 (tuple2 (int "byte_start") (int "byte_end")))
          ()
      in
      match Db.Connection.query conn q with
      | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
      | Ok references ->
	          Alcotest.(check int)
	            "fourteen property references" 14 (List.length references);
          let ids = List.map (fun ((id, _), _) -> id) references in
          Alcotest.(check int)
	            "distinct ids" 14
            (List.length (List.sort_uniq String.compare ids));
          let ranges =
            List.map (fun (_, range) -> range) references
            |> List.sort_uniq compare
          in
	          Alcotest.(check int) "distinct source ranges" 14 (List.length ranges);
          List.iter
            (fun ((_, property_path), (byte_start, byte_end)) ->
              let byte_start = Int64.to_int byte_start in
              let byte_end = Int64.to_int byte_end in
              let slice = String.sub source byte_start (byte_end - byte_start) in
	              if property_path = "/fully_escaped" then
	                Alcotest.(check string)
	                  "fully escaped reference remains source-grounded"
	                  "\"\\u005b\\u005btarget\\u005d\\u005d\"" slice
	              else
	                Alcotest.(check bool)
	                  "reference source slice" true
	                  (String.starts_with ~prefix:"[[" slice
	                  && String.ends_with ~suffix:"]]" slice
	                  && not (String.equal slice "[[wrong]]"));
              if
                property_path = "/escaped"
                || property_path = "/escaped_many/0"
              then
                Alcotest.(check string)
                  "escaped reference source" "[[ta\\u0072get]]" slice;
	              if property_path = "/quoted key" then
	                Alcotest.(check string) "quoted key source" "[[target]]" slice)
            references)

let test_property_array_exists_not_eq () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "arr.md"
        "---\nitems: [a, b]\n---\n# Arr\n\nunique_array_exists_token\n";
      upsert "other.md"
        "---\nitems: solo\n---\n# Other\n\nunique_array_exists_token\n";
      let exists =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "property",
                      Output.Json.Object
                        [
                          ("origin", Output.Json.String "frontmatter");
                          ("path", Output.Json.String "/items");
                          ("op", Output.Json.String "exists");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      (match
         search conn ~mode:Search.Bm25 ~query:"unique_array_exists_token"
           ~top:10 ~filter:exists ~query_vec:None ~embedding_ready:false
           ~embedding_compatible:true ~provider_available:false ~covered:0
           ~total:2 ~worker_state:"idle" ~next_batch_at:None
       with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          let paths =
            hits
            |> List.map (fun h -> h.Search.document_path)
            |> List.sort_uniq String.compare
          in
          Alcotest.(check (list string))
            "both have /items" [ "arr.md"; "other.md" ] paths);
      match
        Filter.parse
          (Some
             (Output.Json.Object
                [
                  ( "property",
                    Output.Json.Object
                      [
                        ("origin", Output.Json.String "frontmatter");
                        ("path", Output.Json.String "/items");
                        ("op", Output.Json.String "eq");
                        ("value_type", Output.Json.String "array");
                        ( "value",
                          Output.Json.List
                            [
                              Output.Json.String "a";
                              Output.Json.String "b";
                            ] );
                      ] );
                ]))
      with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "array equality must be rejected")

let test_property_date_not_coerced_from_string () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      (* YAML unquoted YYYY-MM-DD becomes a date; quoted stays a string. *)
      upsert "date.md"
        "---\ndue: 2024-05-01\n---\n# Date\n\nunique_date_string_token\n";
      upsert "str.md"
        "---\ndue: \"2024-05-01\"\n---\n# Str\n\nunique_date_string_token\n";
      let date_filter =
        match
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
                          ("value", Output.Json.String "2024-05-01");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      let string_filter =
        match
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
                          ("value_type", Output.Json.String "string");
                          ("value", Output.Json.String "2024-05-01");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      let paths_for filter =
        match
          search conn ~mode:Search.Bm25 ~query:"unique_date_string_token"
            ~top:10 ~filter ~query_vec:None ~embedding_ready:false
            ~embedding_compatible:true ~provider_available:false ~covered:0
            ~total:2 ~worker_state:"idle" ~next_batch_at:None
        with
        | Error e -> Alcotest.fail (Search.show_error e)
        | Ok hits ->
            hits
            |> List.map (fun h -> h.Search.document_path)
            |> List.sort_uniq String.compare
      in
      Alcotest.(check (list string))
        "date eq only date.md" [ "date.md" ] (paths_for date_filter);
      Alcotest.(check (list string))
        "string eq only str.md" [ "str.md" ] (paths_for string_filter))

let test_pending_applies_embedding_cache_before_dispatch () =
  with_db (fun conn embedding ->
      let source = "# CacheHit\n\nshared_pending_cache_body\n" in
      match
        Project.of_source ~path:"cache_hit.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () ->
              let chunks = doc.Project.search_chunks in
              Alcotest.(check bool) "has chunks" true (chunks <> []);
              let vector =
                List.init embedding.dimensions (fun i -> float_of_int (i + 1))
              in
              let items =
                List.map
                  (fun (c : Project.search_chunk) ->
                    (c.id, c.embedding_key, vector))
                  chunks
              in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              List.iter
                (fun (c : Project.search_chunk) ->
                  (match
                     Db.Connection.exec conn
                       ~params:[ Db.Param.string "id" c.id ]
                       "MATCH (x:SearchChunk {id: $id}) DETACH DELETE x"
                   with
                  | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
                  | Ok () -> ());
                  match
                    Db.Connection.exec conn
                      ~params:
                        [
                          Db.Param.string "id" c.id;
                          Db.Param.string "section_id" c.section_id;
                          Db.Param.int "byte_start" (Int64.of_int c.byte_start);
                          Db.Param.int "byte_end" (Int64.of_int c.byte_end);
                          Db.Param.string "text" c.text;
                          Db.Param.string "search_text" c.search_text;
                          Db.Param.string "embedding_key" c.embedding_key;
                        ]
                      "MATCH (s:Section {id: $section_id}) CREATE (x:SearchChunk {id: $id, section_id: $section_id, byte_start: $byte_start, byte_end: $byte_end, text: $text, search_text: $search_text, embedding_key: $embedding_key, embedding_input_changed_at: timestamp('2020-01-01T00:00:00Z'), embedding: NULL}) CREATE (s)-[:HasSearchChunk]->(x)"
                  with
                  | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
                  | Ok () -> ())
                chunks;
              (match
                 run_eta_effect
                   (Nema__Corpus_store.materialize_cached_embeddings conn)
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok applied ->
                  Alcotest.(check int)
                    "cached chunks materialized" (List.length chunks) applied);
              let rel_q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (:Section)-[:HasSearchChunk]->(c:SearchChunk) RETURN count(c) AS count"
                  ~decode:Db.Decode.(int "count") ()
              in
              (match Db.Connection.query conn rel_q with
              | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
              | Ok [ count ] ->
                  Alcotest.(check int64)
                    "one parent relationship per cached chunk"
                    (Int64.of_int (List.length chunks)) count
              | Ok _ -> Alcotest.fail "unexpected relationship count");
              match
                test_pending_embeddings conn ~quiet_period_seconds:0
                  ~bypass_quiet:true ~now:(Time_util.now_unix ())
              with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok pending ->
                  Alcotest.(check int)
                    "no provider demand" 0 (List.length pending);
                  match Nema__Corpus_store.embedding_coverage conn with
                  | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                  | Ok (covered, total) ->
                      Alcotest.(check int)
                        "total chunks" (List.length chunks) total;
                      Alcotest.(check int) "covered via cache" total covered))

let test_structural_publication_owns_generation () =
  with_db (fun conn embedding ->
      let project path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Ok document -> document
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
      in
      let a = project "a.md" "# A\n\nalpha\n" in
      let b = project "b.md" "# B\n\nbeta\n" in
      let publish changes =
        match
          run_eta_effect
            (Nema__Corpus_store.publish_structural conn
               ~embedding_config:embedding ~now:(Time_util.now_unix ()) ~changes
               ~tag_displays:[] ~force_generation_bump:false)
        with
        | Ok result -> result
        | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      in
      let generation, _ =
        publish [ Nema__Corpus_store.Upsert a; Nema__Corpus_store.Upsert b ]
      in
      Alcotest.(check int64) "one atomic generation" 1L generation;
      let generation, _ =
        publish [ Nema__Corpus_store.Mark_stale "a.md"; Nema__Corpus_store.Delete "b.md" ]
      in
      Alcotest.(check int64) "second atomic generation" 2L generation;
      match test_read_document_hashes conn with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok rows ->
          Alcotest.(check (list string))
            "all structural changes committed"
            [ "a.md:stale" ]
            (List.map (fun (path, _, state) -> path ^ ":" ^ state) rows))

let test_corpus_publication_defers_transaction_until_run () =
  with_db (fun conn embedding ->
      let document =
        match
          Project.of_source ~path:"deferred-publication.md"
            ~source:"# Deferred\n\npublication_effect_token\n"
            ~embedding_config:embedding
        with
        | Ok document -> document
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
      in
      let effect =
        Nema__Corpus_store.publish_structural conn
          ~embedding_config:embedding ~now:(Time_util.now_unix ())
          ~changes:[ Nema__Corpus_store.Upsert document ] ~tag_displays:[]
          ~force_generation_bump:false
      in
      (match test_read_document_hashes conn with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok rows ->
          Alcotest.(check int) "no transaction during effect assembly" 0
            (List.length rows));
      (match run_eta_effect effect with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok (generation, _) ->
          Alcotest.(check int64) "published generation" 1L generation);
      match test_read_document_hashes conn with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok [ ("deferred-publication.md", _, "current") ] -> ()
      | Ok rows ->
          Alcotest.failf "expected one deferred publication row, got %d"
            (List.length rows))

let test_corpus_reconciliation_reads_are_lazy () =
  with_db (fun conn embedding ->
      let hashes = Nema__Corpus_store.read_document_hashes conn in
      let sources = Nema__Corpus_store.read_document_sources conn in
      let resolve_index = Nema__Corpus_store.load_resolve_index conn in
      let document =
        match
          Project.of_source ~path:"late-read.md"
            ~source:"---\naliases: [LateRead]\n---\n# Late Read\n"
            ~embedding_config:embedding
        with
        | Ok document -> document
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      (match run_eta_effect hashes with
      | Ok [ ("late-read.md", _, "current") ] -> ()
      | Ok _ -> Alcotest.fail "document hashes were read during effect assembly"
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      (match run_eta_effect sources with
      | Ok [ ("late-read.md", _) ] -> ()
      | Ok _ -> Alcotest.fail "document sources were read during effect assembly"
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      match run_eta_effect resolve_index with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok index -> (
          match Nema__Resolve.resolve_ref index "LateRead" with
          | Ok "late-read.md" -> ()
          | _ -> Alcotest.fail "resolve index was loaded during effect assembly"))

let test_embedding_state_publication_is_lazy () =
  with_db (fun conn _embedding ->
      let effect =
        Nema__Corpus_store.publish_embedding_state conn
          (Nema__Corpus_store.Ready 0L)
      in
      (match Nema__Corpus_store.read_meta conn with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok { embedding = Incomplete; _ } -> ()
      | Ok _ -> Alcotest.fail "embedding state changed during effect assembly");
      match run_eta_effect effect with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> (
          match Nema__Corpus_store.read_meta conn with
          | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
          | Ok { embedding = Ready generation; _ } ->
              Alcotest.(check int64) "published readiness" 0L generation
          | Ok _ -> Alcotest.fail "embedding readiness was not published"))

let test_embedding_worker_reads_are_lazy () =
  with_db (fun conn embedding ->
      let pending =
        Nema__Corpus_store.pending_embeddings conn ~quiet_period_seconds:0
          ~bypass_quiet:false ~now:Float.max_float
      in
      let demand =
        Nema__Corpus_store.queued_embedding_demand conn ~quiet_period_seconds:0
          ~now:Float.max_float
      in
      let verify =
        Nema__Corpus_store.verify_embedding_ready conn
          ~expected_config_hash:embedding.hash
      in
      let document =
        match
          Project.of_source ~path:"lazy-embedding-read.md"
            ~source:"# Lazy Embedding Read\n\nworker_read_token\n"
            ~embedding_config:embedding
        with
        | Ok document -> document
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      let chunk =
        match document.search_chunks with
        | chunk :: _ -> chunk
        | [] -> Alcotest.fail "expected one search chunk"
      in
      (match run_eta_effect pending with
      | Ok rows
        when List.exists (fun (id, _, _) -> String.equal id chunk.id) rows ->
          ()
      | Ok _ -> Alcotest.fail "pending embeddings were read during effect assembly"
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      (match run_eta_effect demand with
      | Ok (eligible, 0, None) when eligible > 0 -> ()
      | Ok _ -> Alcotest.fail "queued demand was read during effect assembly"
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      (match
         publish_embeddings conn ~embedding_config:embedding
           ~items:
             (List.map
                (fun (chunk : Project.search_chunk) ->
                  (chunk.id, chunk.embedding_key, List.init 8 float_of_int))
                document.search_chunks)
       with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      match run_eta_effect verify with
      | Ok 1L -> ()
      | Ok generation -> Alcotest.failf "unexpected generation %Ld" generation
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error))

let test_cached_embedding_materialization_is_transactional () =
  with_db (fun conn embedding ->
      let source = "# First\n\nfirst cache body\n\n## Second\n\nsecond cache body\n" in
      match
        Project.of_source ~path:"cache_tx.md" ~source
          ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc ->
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let chunks =
            doc.Project.search_chunks
            |> List.sort (fun a b -> String.compare a.Project.id b.Project.id)
          in
          (match chunks with
          | first :: second :: _ ->
              let vector =
                List.init embedding.dimensions (fun i -> float_of_int (i + 1))
              in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items:
                     [
                       (first.id, first.embedding_key, vector);
                       (second.id, second.embedding_key, vector);
                     ]
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              List.iter
                (fun (c : Project.search_chunk) ->
                  let params =
                    [
                      Db.Param.string "id" c.id;
                      Db.Param.string "section_id" c.section_id;
                      Db.Param.int "byte_start" (Int64.of_int c.byte_start);
                      Db.Param.int "byte_end" (Int64.of_int c.byte_end);
                      Db.Param.string "text" c.text;
                      Db.Param.string "search_text" c.search_text;
                      Db.Param.string "embedding_key" c.embedding_key;
                    ]
                  in
                  (match
                     Db.Connection.exec conn
                       ~params:[ Db.Param.string "id" c.id ]
                       "MATCH (x:SearchChunk {id: $id}) DETACH DELETE x"
                   with
                  | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
                  | Ok () -> ());
                  match
                    Db.Connection.exec conn ~params
                      "MATCH (s:Section {id: $section_id}) CREATE (x:SearchChunk {id: $id, section_id: $section_id, byte_start: $byte_start, byte_end: $byte_end, text: $text, search_text: $search_text, embedding_key: $embedding_key, embedding_input_changed_at: timestamp('2020-01-01T00:00:00Z'), embedding: NULL}) CREATE (s)-[:HasSearchChunk]->(x)"
                  with
                  | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
                  | Ok () -> ())
                [ first; second ];
              (match
                 Db.Connection.exec conn
                   ~params:[ Db.Param.string "id" second.id ]
                   "MATCH (c:SearchChunk {id: $id}) SET c.section_id = 'missing-section'"
               with
              | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
              | Ok () -> ());
              (match
                 run_eta_effect
                   (Nema__Corpus_store.materialize_cached_embeddings conn)
               with
              | Ok _ -> Alcotest.fail "expected invalid cached vector failure"
              | Error _ -> ());
              let q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (c:SearchChunk) WHERE c.embedding IS NOT NULL RETURN count(c) AS covered"
                  ~decode:Db.Decode.(int "covered") ()
              in
              (match Db.Connection.query conn q with
              | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
              | Ok [ covered ] ->
                  Alcotest.(check int64)
                    "first replacement rolled back" 0L covered
              | Ok _ -> Alcotest.fail "unexpected coverage rows");
              let rows_q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (c:SearchChunk) WHERE c.id = $first OR c.id = $second RETURN c.id AS id, c.section_id AS section_id, c.embedding AS embedding ORDER BY c.id"
                  ~params:
                    [
                      Db.Param.string "first" first.id;
                      Db.Param.string "second" second.id;
                    ]
                  ~decode:
                    Db.Decode.(tuple3 (string "id") (string "section_id") (value "embedding"))
                  ()
              in
              (match Db.Connection.query conn rows_q with
              | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
              | Ok rows ->
                  Alcotest.(check int) "both chunks restored" 2 (List.length rows);
                  List.iter
                    (fun (id, section_id, embedding) ->
                      let expected_section =
                        if String.equal id first.id then first.section_id
                        else if String.equal id second.id then "missing-section"
                        else Alcotest.fail ("unexpected restored chunk " ^ id)
                      in
                      Alcotest.(check string)
                        "section restored" expected_section section_id;
                      Alcotest.(check bool)
                        "vector remains null" true (embedding = Db.Value.Null))
                    rows);
              let rel_q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (:Section)-[:HasSearchChunk]->(c:SearchChunk) WHERE c.id = $first OR c.id = $second RETURN count(c) AS count"
                  ~params:
                    [
                      Db.Param.string "first" first.id;
                      Db.Param.string "second" second.id;
                    ]
                  ~decode:Db.Decode.(int "count") ()
              in
              (match Db.Connection.query conn rel_q with
              | Error cause -> Alcotest.fail (Eta_ladybug.show_error cause)
              | Ok [ count ] ->
                  Alcotest.(check int64)
                    "parent relationships restored" 2L count
              | Ok _ -> Alcotest.fail "unexpected relationship rows")
          | _ -> Alcotest.fail "expected at least two chunks"))

let test_worker_waiting_during_quiet_period () =
  let vault = temp_dir "nema-vault-wait" in
  let state = temp_dir "nema-state-wait" in
  let config_home = temp_dir "nema-config-wait" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  Unix.putenv "OPENROUTER_API_KEY" "test-key-not-used";
  write_file (Filename.concat vault "wait.md")
    "# Wait\n\nneeds_embedding_while_quiet\n";
  let cfg =
    make_config ~quiet_period_seconds:300 vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      match
        Db.open_fresh ~path:(Paths.database_path ()) ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn ->
          Eio_main.run @@ fun env ->
          Eio.Switch.run @@ fun sw ->
              let client =
                Eta_http_eio.Client.make_h1 ~sw ~net:(Eio.Stdenv.net env) ()
              in
              let effects : Service.effect_runner =
                {
                  run =
                    (fun _effect ->
                      Error
                        (Query_embed.make_error "provider must not be called"));
                  run_io = run_eta_effect;
                }
              in
              let embedding_provider =
                Service.Openrouter
                  { api_key = Eta_ai.api_key "test-key-not-used"; http = client }
              in
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible:true
                  ~effects ~embedding_provider ~instance_id:"wait-instance"
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Fun.protect
                ~finally:(fun () ->
                  Service.close service;
                  Db.close_connection conn;
                  Unix.putenv "OPENROUTER_API_KEY" "")
                (fun () ->
              (match Service.startup_reconcile service with
              | Error message -> Alcotest.fail message
              | Ok () -> ());
              Service.resume_pending_rebuild service;
              Service.process_embeddings_once service ~bypass_quiet:false;
              Service.process_embeddings_once service ~bypass_quiet:false;
              match Service.health service with
              | Error message -> Alcotest.fail message
              | Ok h ->
                  Alcotest.(check string)
                    "worker waiting" "waiting"
                    (Health.worker_state_to_string h.Health.worker_state);
                  Alcotest.(check bool)
                    "queue has demand" true (h.Health.queue_size > 0);
                  match h.Health.next_batch_at with
                  | None -> Alcotest.fail "missing quiet-period eligibility time"
                  | Some value -> (
                      match Time_util.of_rfc3339 value with
                      | Error message -> Alcotest.fail message
                      | Ok next ->
                          Alcotest.(check bool)
                            "next batch is scheduled" true
                            (next > Time_util.now_unix ()))))

let test_any_filter_union_search () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "alpha.md" "# Alpha\n\n#alpha unique_any_union_token\n";
      upsert "beta.md" "# Beta\n\n#beta unique_any_union_token\n";
      upsert "gamma.md" "# Gamma\n\n#gamma unique_any_union_token\n";
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "any",
                      Output.Json.List
                        [
                          Output.Json.Object
                            [ ("tag", Output.Json.String "alpha") ];
                          Output.Json.Object
                            [ ("tag", Output.Json.String "beta") ];
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_any_union_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          let paths =
            hits
            |> List.map (fun h -> h.Search.document_path)
            |> List.sort_uniq String.compare
          in
          Alcotest.(check (list string))
            "alpha and beta only" [ "alpha.md"; "beta.md" ] paths)

let test_tag_filter_matches_descendants () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "child.md" "# Child\n\n#parent/child unique_tag_desc_token\n";
      upsert "other.md" "# Other\n\n#unrelated unique_tag_desc_token\n";
      let filter =
        match
          Filter.parse
            (Some (Output.Json.Object [ ("tag", Output.Json.String "parent") ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_tag_desc_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string)
                "only child" "child.md" h.Search.document_path)
            hits)

let test_neighborhood_sorted_by_distance_then_path () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "hub.md" "# Hub\n\n[[zulu]] and [[alpha]]\n";
      upsert "alpha.md" "# Alpha\n\nbody\n";
      upsert "zulu.md" "# Zulu\n\nbody\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_neighborhood conn ~document_path:"hub.md" ~depth:1 with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let pairs =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "document_path" fields,
                        List.assoc_opt "distance" fields )
                    with
                    | Some (Output.Json.String p), Some (Output.Json.Int d) ->
                        Some (d, p)
                    | _ -> None)
                | _ -> None)
              rows
          in
          Alcotest.(check (list (pair int string)))
            "distance then path"
            [ (0, "hub.md"); (1, "alpha.md"); (1, "zulu.md") ]
            pairs)

let test_orphans_sorted_ascending () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "zulu.md" "# Zulu\n\nalone\n";
      upsert "alpha.md" "# Alpha\n\nalone\n";
      upsert "mike.md" "# Mike\n\nalone\n";
      match graph_orphans conn with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let paths =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              rows
          in
          Alcotest.(check (list string))
            "sorted"
            [ "alpha.md"; "mike.md"; "zulu.md" ]
            paths)

let test_backlinks_sort_by_count_then_title () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\nunique_bl_sort_token\n";
      (* Charlie links once, Alpha twice, Bravo once; titles drive secondary sort. *)
      upsert "src_alpha.md" "# Alpha\n\n[[target]] and [[target]]\n";
      upsert "src_bravo.md" "# Bravo\n\n[[target]]\n";
      upsert "src_charlie.md" "# Charlie\n\n[[target]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match
        search conn ~mode:Search.Bm25 ~query:"unique_bl_sort_token" ~top:5
          ~filter:None ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [] -> Alcotest.fail "expected hit"
      | Ok (hit :: _) ->
          let paths = List.map fst hit.backlinks in
          Alcotest.(check (list string))
            "alpha first by count"
            [ "src_alpha.md"; "src_bravo.md"; "src_charlie.md" ]
            paths)

let test_search_hit_backlinks_include_self_reference () =
  with_db (fun conn embedding ->
      let source = "# Self\n\nunique_self_backlink_token [[self]]\n" in
      let document =
        match
          Project.of_source ~path:"self.md" ~source ~embedding_config:embedding
        with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok document -> document
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) document
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match
        search conn ~mode:Search.Bm25 ~query:"unique_self_backlink_token"
          ~top:1 ~filter:None ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [ hit ] ->
          Alcotest.(check (list (pair string string)))
            "self backlink" [ ("self.md", "Self") ] hit.backlinks
      | Ok _ -> Alcotest.fail "expected one search hit")

let test_queued_embedding_demand_waiting_vs_eligible () =
  with_db (fun conn embedding ->
      let source = "# QuietWait\n\nneeds_embedding_for_waiting_state\n" in
      match
        Project.of_source ~path:"qw.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          let now = Time_util.now_unix () in
          (match
             test_upsert_document conn ~embedding_config:embedding ~now doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          (match
             test_queued_embedding_demand conn ~quiet_period_seconds:300 ~now
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok (eligible, waiting, next_eligible_at) ->
              Alcotest.(check int) "none eligible yet" 0 eligible;
              Alcotest.(check bool) "waiting demand" true (waiting > 0);
              (match next_eligible_at with
              | None -> Alcotest.fail "expected next eligibility time"
              | Some next ->
                  Alcotest.(check bool)
                    "eligible after configured quiet period" true
                    (next > now +. 298. && next <= now +. 301.)));
          match
            test_queued_embedding_demand conn ~quiet_period_seconds:300
              ~now:(now +. 400.)
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok (eligible, waiting, next_eligible_at) ->
              Alcotest.(check bool) "eligible after quiet" true (eligible > 0);
              Alcotest.(check int) "not waiting" 0 waiting;
              Alcotest.(check bool)
                "no future eligibility" true
                (Option.is_none next_eligible_at));
  Alcotest.(check string)
    "waiting label" "waiting"
    (Health.worker_state_to_string Health.Waiting))

let test_shared_embedding_cache_keeps_distinct_chunks () =
  with_db (fun conn embedding ->
      let upsert path =
        let source = "# SameTitle\n\nshared_body_for_embedding_key\n" in
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> doc)
      in
      let doc_a = upsert "a.md" in
      let doc_b = upsert "b.md" in
      let chunk_of doc =
        match
          List.find_opt
            (fun (c : Project.search_chunk) -> String.trim c.text <> "")
            doc.Project.search_chunks
        with
        | Some c -> c
        | None -> Alcotest.fail "body chunk"
      in
      let ca = chunk_of doc_a in
      let cb = chunk_of doc_b in
      Alcotest.(check bool)
        "shared key" true
        (String.equal ca.embedding_key cb.embedding_key);
      Alcotest.(check bool)
        "distinct ids" true
        (not (String.equal ca.id cb.id));
      let pending =
        match
          test_pending_embeddings conn ~quiet_period_seconds:300
            ~bypass_quiet:true ~now:(Time_util.now_unix ())
        with
        | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
        | Ok pending -> pending
      in
      let pending_keys = List.map (fun (_, key, _) -> key) pending in
      Alcotest.(check int)
        "one provider input per key"
        (List.length (List.sort_uniq String.compare pending_keys))
        (List.length pending_keys);
      let vector = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
      (match
         publish_embeddings conn ~embedding_config:embedding
           ~items:[ (ca.id, ca.embedding_key, vector) ]
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let generation =
        match Nema__Corpus_store.read_generation conn with
        | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
        | Ok g -> g
      in
      (match
         test_publish_embedding_state conn (Nema__Corpus_store.Ready generation)
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let query_vec = [| 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. |] in
      match
        search conn ~mode:Search.Vector ~query:"shared_body_for_embedding_key"
          ~top:10 ~filter:None ~query_vec:(Some query_vec) ~embedding_ready:true
          ~embedding_compatible:true ~provider_available:true ~covered:2 ~total:2
          ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          let ids =
            List.map (fun h -> h.Search.search_chunk_id) hits
            |> List.sort_uniq String.compare
          in
          Alcotest.(check bool) "hit a" true (List.mem ca.id ids);
          Alcotest.(check bool) "hit b" true (List.mem cb.id ids);
          Alcotest.(check bool)
            "at least two distinct" true (List.length ids >= 2))

let test_rrf_k_is_sixty () =
  (* Rank-1 contribution is 1/(60+1). *)
  let fused =
    Search.rrf ~bm25:[ ("only", 1.0) ] ~vector:[ ("only", 0.0) ]
  in
  match fused with
  | [ ("only", score) ] ->
      Alcotest.(check (float 1e-9))
        "rrf k=60" (1.0 /. 61. +. 1.0 /. 61.) score
  | _ -> Alcotest.fail "expected single fused row"

let test_search_chunk_embedding_matches_cache () =
  with_db (fun conn embedding ->
      let source = "# MatchCache\n\nunique_cache_eq_token\n" in
      match
        Project.of_source ~path:"mc.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match doc.search_chunks with
          | [] -> Alcotest.fail "chunk"
          | chunk :: _ ->
              let vector = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items:[ (chunk.id, chunk.embedding_key, vector) ]
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              let q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (c:SearchChunk {id: $id}), (e:EmbeddingCache {key: c.embedding_key})\n\
                     RETURN c.embedding_key AS key, c.embedding = e.vector AS same"
                  ~params:[ Db.Param.string "id" chunk.id ]
                  ~decode:Db.Decode.(tuple2 (string "key") (bool "same"))
                  ()
              in
              match Db.Connection.query conn q with
              | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
              | Ok [ (key, same) ] ->
                  Alcotest.(check string) "key" chunk.embedding_key key;
                  Alcotest.(check bool) "vector equals cache" true same
              | Ok _ -> Alcotest.fail "unexpected rows"))

let test_embedding_input_changed_at_updates_on_key_change () =
  with_db (fun conn embedding ->
      let path = "chg.md" in
      let upsert source now =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding ~now doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> doc)
      in
      let doc1 =
        upsert "# Chg\n\nfirst_unique_embedding_text\n" 1_700_000_000.123
      in
      let pick_body_chunk (doc : Project.t) =
        match
          List.find_opt
            (fun (c : Project.search_chunk) -> String.trim c.text <> "")
            doc.search_chunks
        with
        | Some c -> c
        | None -> Alcotest.fail "body chunk"
      in
      let c1 = pick_body_chunk doc1 in
      let q =
        Db.Query.raw
          ~cypher:
            "MATCH (c:SearchChunk {id: $id}) RETURN c.embedding_key AS key, c.embedding_input_changed_at AS ts"
          ~params:[ Db.Param.string "id" c1.id ]
          ~decode:Db.Decode.(tuple2 (string "key") (value "ts"))
          ()
      in
      let key1, ts1 =
        match Db.Connection.query conn q with
        | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
        | Ok [ row ] -> row
        | Ok _ -> Alcotest.fail "ts1"
      in
      Alcotest.(check string) "stored key1" c1.embedding_key key1;
      ignore
        (upsert "# Chg\n\nfirst_unique_embedding_text\n"
           (Time_util.now_unix () +. 5.));
      let ts_same =
        match Db.Connection.query conn q with
        | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
        | Ok [ (_key, timestamp) ] -> timestamp
        | Ok _ -> Alcotest.fail "same-key timestamp"
      in
      Alcotest.(check bool)
        "same key preserves timestamp" true (ts1 = ts_same);
      (match
         publish_embeddings conn ~embedding_config:embedding
           ~items:
             [
               ( c1.id,
                 c1.embedding_key,
                 [ 0.1; 0.2; 0.3; 0.4; 0.5; 0.6; 0.7; 0.8 ] );
             ]
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let ts_vector =
        match Db.Connection.query conn q with
        | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
        | Ok [ (_key, timestamp) ] -> timestamp
        | Ok _ -> Alcotest.fail "vector timestamp"
      in
      Alcotest.(check bool)
        "vector publication preserves timestamp" true (ts_same = ts_vector);
      let doc2 =
        upsert "# Chg\n\nsecond_unique_embedding_text\n"
          (Time_util.now_unix () +. 10.)
      in
      let c2 = pick_body_chunk doc2 in
      Alcotest.(check bool)
        "key changed" true
        (not (String.equal c1.embedding_key c2.embedding_key));
      let q2 =
        Db.Query.raw
          ~cypher:
            "MATCH (c:SearchChunk {id: $id}) RETURN c.embedding_key AS key, c.embedding_input_changed_at AS ts"
          ~params:[ Db.Param.string "id" c2.id ]
          ~decode:Db.Decode.(tuple2 (string "key") (value "ts"))
          ()
      in
      match Db.Connection.query conn q2 with
      | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
      | Ok [ (key2, ts2) ] ->
          Alcotest.(check string) "stored key2" c2.embedding_key key2;
          Alcotest.(check bool) "timestamp changed" true (ts1 <> ts2)
      | Ok _ -> Alcotest.fail "ts2")

let test_embedding_input_changed_at_requires_same_chunk_identity () =
  with_db (fun conn embedding ->
      let path = "stable-identity.md" in
      let upsert source now =
        let doc =
          match Project.of_source ~path ~source ~embedding_config:embedding with
          | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
          | Ok doc -> doc
        in
        (match test_upsert_document conn ~embedding_config:embedding ~now doc with
        | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
        | Ok () -> ());
        match
          List.find_opt
            (fun (chunk : Project.search_chunk) ->
              String.starts_with ~prefix:"# Stable identity" chunk.text)
            doc.search_chunks
        with
        | Some chunk -> chunk
        | None -> Alcotest.fail "missing heading SearchChunk"
      in
      let timestamp id =
        let query =
          Db.Query.raw
            ~cypher:
              "MATCH (c:SearchChunk {id: $id}) RETURN c.embedding_input_changed_at AS changed_at"
            ~params:[ Db.Param.string "id" id ]
            ~decode:Db.Decode.(value "changed_at") ()
        in
        match Db.Connection.query conn query with
        | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
        | Ok [ changed_at ] -> changed_at
        | Ok _ -> Alcotest.fail "missing SearchChunk timestamp"
      in
      let first =
        upsert "# Stable identity\n\nsame provider input\n" 1_700_000_000.
      in
      let first_timestamp = timestamp first.id in
      let second =
        upsert
          "---\nalias: shifted-offset\n---\n# Stable identity\n\nsame provider input\n"
          1_700_000_100.
      in
      Alcotest.(check bool) "chunk identity changed" true
        (not (String.equal first.id second.id));
      Alcotest.(check string) "embedding key reused" first.embedding_key
        second.embedding_key;
      Alcotest.(check bool) "new chunk gets fresh timestamp" true
        (first_timestamp <> timestamp second.id))

let test_invalid_embedding_changed_at_rejected () =
  with_db (fun conn embedding ->
      let path = "invalid-changed-at.md" in
      let doc =
        match
          Project.of_source ~path
            ~source:"# Invalid changed at\n\nqueued embedding\n"
            ~embedding_config:embedding
        with
        | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let chunk =
        match doc.search_chunks with
        | chunk :: _ -> chunk
        | [] -> Alcotest.fail "missing SearchChunk"
      in
      (match
         Db.Connection.exec conn
           ~params:[ Db.Param.string "id" chunk.id ]
           "MATCH (c:SearchChunk {id: $id}) SET c.embedding_input_changed_at = NULL"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      (match
         test_pending_embeddings conn ~quiet_period_seconds:300
           ~bypass_quiet:false ~now:(Time_util.now_unix ())
       with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "malformed queue timestamp was accepted");
      (match
         test_queued_embedding_demand conn ~quiet_period_seconds:300
           ~now:(Time_util.now_unix ())
       with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "malformed queued demand timestamp was accepted");
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix () +. 10.) doc
       with
      | Error _ -> ()
      | Ok () -> Alcotest.fail "reindex replaced malformed timestamp");
      let query =
        Db.Query.raw
          ~cypher:"MATCH (d:Document {path: $path}) RETURN count(d) AS count"
          ~params:[ Db.Param.string "path" path ]
          ~decode:Db.Decode.(int "count") ()
      in
      match Db.Connection.query conn query with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok [ 1L ] -> ()
      | Ok _ -> Alcotest.fail "reindex deleted Document before validation")

let test_bm25_http_exposes_score_not_distance () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nbm25_score_http_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"bm25_score_http_token","top":5}|} ()
      in
      Alcotest.(check int) "search" 200 status;
      match parse_json_body body with
      | Output.Json.List (Output.Json.Object fields :: _) ->
          Alcotest.(check bool)
            "has score" true
            (match List.assoc_opt "score" fields with
            | Some (Output.Json.Float _ | Output.Json.Int _ | Output.Json.Number _) -> true
            | _ -> false);
          Alcotest.(check bool)
            "no distance" true
            (match List.assoc_opt "distance" fields with None -> true | _ -> false)
      | Output.Json.List [] -> Alcotest.fail "expected hit"
      | _ -> Alcotest.fail "array")

let test_search_null_and_empty_filter_rejected () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nfilter_null_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"filter_null_token","filter":null}|} ()
      in
      Alcotest.(check int) "null filter" 400 status;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"filter_null_token","filter":{}}|} ()
      in
      Alcotest.(check int) "empty filter" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope")

let test_search_rejects_invalid_property_json_pointers () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\npointer_filter_token\n") ]
    (fun service _vault ->
      List.iter
        (fun pointer ->
          let body =
            Printf.sprintf
              {|{"query":"pointer_filter_token","filter":{"property":{"origin":"any","path":%s,"op":"exists"}}}|}
              (Output.Json.to_string (Output.Json.String pointer))
          in
          let status, response =
            call_handler service ~method_:"POST" ~path:"/search" ~body ()
          in
          Alcotest.(check int) (pointer ^ " status") 400 status;
          match parse_json_body response with
          | Output.Json.Object fields -> (
              match List.assoc_opt "error" fields with
              | Some (Output.Json.Object error) ->
                  Alcotest.(check bool)
                    (pointer ^ " invalid_request") true
                    (List.assoc_opt "code" error
                    = Some (Output.Json.String "invalid_request"))
              | _ -> Alcotest.fail "missing error envelope")
          | _ -> Alcotest.fail "expected error object")
        [ "status"; "~0"; "/bad~"; "/bad~2"; "/bad~~0" ])

let test_job_history_newest_first () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nhistory_order_token\n") ]
    (fun service _vault ->
      let run_rebuild () =
        match Service.accept_rebuild service with
        | Error e -> Alcotest.fail e.Error.message
        | Ok job ->
            let rec pump n =
              if n <= 0 then Alcotest.fail "rebuild incomplete"
              else (
                Service.run_maintenance_once service;
                match
                  Service.job_status service ~kind:Service_state.Rebuild
                    ~id:(Service_state.id job)
                with
                | Error e -> Alcotest.fail e.Error.message
                | Ok j -> (
                    match Service_state.state j with
                    | Service_state.Completed -> (Service_state.id job)
                    | Failed ->
                        Alcotest.fail
                          (match Service_state.error j with
                          | Some err -> err.message
                          | None -> "failed")
                    | Accepted | Running -> pump (n - 1)))
            in
            pump 40
      in
      let id1 = run_rebuild () in
      let id2 = run_rebuild () in
      match Service_state.load () with
      | Error e -> Alcotest.fail e
      | Ok state -> (
          match state.rebuild.history with
          | first :: second :: _ ->
              Alcotest.(check string) "newest first" id2
                (Service_state.id first);
              Alcotest.(check string) "second" id1 (Service_state.id second)
          | _ -> Alcotest.fail "expected at least two history entries"))

let test_unknown_route_and_no_cancel () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nx\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"GET" ~path:"/nope" ()
      in
      Alcotest.(check int) "unknown get" 404 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "not_found" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "not_found") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope");
      (* No cancel endpoints in V1. *)
      let status, body =
        call_handler service ~method_:"POST" ~path:"/sync/cancel" ~body:"{}" ()
      in
      Alcotest.(check int) "no sync cancel" 404 status;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/rebuild/cancel" ~body:"{}"
          ()
      in
      Alcotest.(check int) "no rebuild cancel" 404 status;
      ignore body)

let test_empty_object_endpoint_bodies () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nempty_object_contract\n") ]
    (fun service _vault ->
      List.iter
        (fun (path, body) ->
          let status, response =
            call_handler service ~method_:"POST" ~path ~body ()
          in
          Alcotest.(check int) (path ^ " rejects body") 400 status;
          match parse_json_body response with
          | Output.Json.Object fields -> (
              match List.assoc_opt "error" fields with
              | Some (Output.Json.Object error) ->
                  Alcotest.(check bool)
                    (path ^ " invalid_request") true
                    (List.assoc_opt "code" error
                    = Some (Output.Json.String "invalid_request"))
              | _ -> Alcotest.fail "missing error envelope")
          | _ -> Alcotest.fail "expected error object")
        [
	          ("/sync", "");
          ("/sync", "{");
          ("/sync", {|{"unexpected":true}|});
          ("/rebuild", {|{"unexpected":true}|});
          ("/graph/orphans", "[]");
          ("/graph/orphans", {|{"unexpected":true}|});
	          ("/search", {|{"query":"a","query":"b"}|});
	          ("/search", {|{"query":"a","unexpected":true}|});
	          ("/note/show", {|{"ref":"a","unexpected":true}|});
	          ( "/cypher",
	            {|{"query":"RETURN $x","params":{"x":1,"x":2}}|} );
        ];
      (match Service_state.load () with
      | Error message -> Alcotest.fail message
      | Ok state ->
          Alcotest.(check bool)
            "invalid Sync was not accepted" true
            (Option.is_none state.sync.active);
          Alcotest.(check bool)
            "invalid Rebuild was not accepted" true
            (Option.is_none state.rebuild.active));
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/orphans" ~body:"{}"
          ()
      in
      Alcotest.(check int) "empty object accepted" 200 status;
      match parse_json_body body with
      | Output.Json.List _ -> ()
      | _ -> Alcotest.fail "expected orphan array")

let test_filter_missing_target_is_empty_set () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nunique_missing_target_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:
            {|{"query":"unique_missing_target_token","filter":{"tag":"does-not-exist-zzz"}}|}
          ()
      in
      Alcotest.(check int) "search" 200 status;
      match parse_json_body body with
      | Output.Json.List [] -> ()
      | Output.Json.List _ -> Alcotest.fail "expected empty hits"
      | _ -> Alcotest.fail "array")

let test_cross_kind_job_waits_while_other_runs () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\ncross_kind_token\n") ]
    (fun service _vault ->
      match Service.accept_rebuild service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok rebuild -> (
          match Service.accept_sync service with
          | Error e -> Alcotest.fail e.Error.message
          | Ok sync ->
              Alcotest.(check bool)
                "different ids" true (Service_state.id rebuild <> (Service_state.id sync));
              (* Before maintenance, both should be accepted. *)
              (match
                 Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync)
               with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j ->
                  Alcotest.(check bool)
                    "sync still accepted" true
                    (match Service_state.state j with
                    | Service_state.Accepted -> true
                    | _ -> false));
              (* Drive rebuild to completion; sync must not finish first. *)
              let rec pump_rebuild n =
                if n <= 0 then Alcotest.fail "rebuild did not complete"
                else (
                  Service.run_maintenance_once service;
                  match
                    Service.job_status service ~kind:Service_state.Rebuild
                      ~id:(Service_state.id rebuild)
                  with
                  | Error e -> Alcotest.fail e.Error.message
                  | Ok j -> (
                      match Service_state.state j with
                      | Service_state.Completed -> ()
                      | Failed ->
                          Alcotest.fail
                            (match Service_state.error j with
                            | Some err -> err.message
                            | None -> "rebuild failed")
                      | Accepted | Running -> (
                          (* While rebuild active, sync should remain accepted. *)
                          (match
                             Service.job_status service ~kind:Service_state.Sync
                               ~id:(Service_state.id sync)
                           with
                          | Error e -> Alcotest.fail e.Error.message
                          | Ok sj ->
                              Alcotest.(check bool)
                                "sync waits" true
                                (match Service_state.state sj with
                                | Service_state.Accepted -> true
                                | Service_state.Running
                                  when Service_state.state j = Service_state.Running ->
                                    false
                                | Service_state.Completed
                                  when Service_state.state j <> Service_state.Completed ->
                                    false
                                | _ -> true));
                          pump_rebuild (n - 1))))
              in
              pump_rebuild 40;
              (* After rebuild completes, sync can progress. *)
              let rec pump_sync n =
                if n <= 0 then ()
                else (
                  Service.run_maintenance_once service;
                  match
                    Service.job_status service ~kind:Service_state.Sync
                      ~id:(Service_state.id sync)
                  with
                  | Error e -> Alcotest.fail e.Error.message
                  | Ok j -> (
                      match Service_state.state j with
                      | Service_state.Accepted -> pump_sync (n - 1)
                      | Running | Completed | Failed -> ()))
              in
              pump_sync 20;
              match
                Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id sync)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j ->
                  Alcotest.(check bool)
                    "sync advanced" true
                    (match Service_state.state j with
                    | Service_state.Accepted -> false
                    | _ -> true)))

let test_graph_tagged_rejects_hash_and_empty () =
  with_ready_service
    ~vault_contents:[ ("a.md", "---\ntags: [alpha]\n---\n# A\n\nx\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/tagged"
          ~body:{|{"tag":"#alpha"}|} ()
      in
      Alcotest.(check int) "hash tag" 400 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/tagged"
          ~body:{|{"tag":""}|} ()
      in
      Alcotest.(check int) "empty tag" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request empty" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope")

let test_search_missing_query_rejected () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nx\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search" ~body:"{}" ()
      in
      Alcotest.(check int) "missing query" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope")

let test_property_object_exists_not_eq () =
  with_db (fun conn embedding ->
      let source =
        "---\nmeta:\n  nested: true\n---\n# Obj\n\nunique_obj_prop_token\n"
      in
      match
        Project.of_source ~path:"obj.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let exists =
            match
              Filter.parse
                (Some
                   (Output.Json.Object
                      [
                        ( "property",
                          Output.Json.Object
                            [
                              ("origin", Output.Json.String "frontmatter");
                              ("path", Output.Json.String "/meta");
                              ("op", Output.Json.String "exists");
                            ] );
                      ]))
            with
            | Ok f -> f
            | Error e -> Alcotest.fail e
          in
          (match
             search conn ~mode:Search.Bm25 ~query:"unique_obj_prop_token"
               ~top:5 ~filter:exists ~query_vec:None ~embedding_ready:false
               ~embedding_compatible:true ~provider_available:false ~covered:0
               ~total:1 ~worker_state:"idle" ~next_batch_at:None
           with
          | Error e -> Alcotest.fail (Search.show_error e)
          | Ok hits ->
              Alcotest.(check bool) "exists hits" true (hits <> []));
          match
            Filter.parse
              (Some
                 (Output.Json.Object
                    [
                      ( "property",
                        Output.Json.Object
                          [
                            ("origin", Output.Json.String "frontmatter");
                            ("path", Output.Json.String "/meta");
                            ("op", Output.Json.String "eq");
                            ("value_type", Output.Json.String "object");
                            ( "value",
                              Output.Json.Object
                                [ ("nested", Output.Json.Bool true) ] );
                          ] );
                    ]))
          with
          | Error _ -> ()
          | Ok _ -> Alcotest.fail "object equality should be rejected"))

let test_graph_links_row_shape_http () =
  with_ready_service
    ~vault_contents:
      [
        ("target.md", "# Target\n\nbody\n");
        ("src.md", "# Src\n\n[[target]], [[missing]], and ![[missing-embed]]\n");
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/links"
          ~body:{|{"ref":"src.md"}|} ()
      in
      Alcotest.(check int) "links" 200 status;
      match parse_json_body body with
      | Output.Json.List rows ->
          Alcotest.(check bool) "has rows" true (rows <> []);
          List.iter
            (function
              | Output.Json.Object fields ->
                  let names =
                    List.map fst fields |> List.sort String.compare
                  in
                  Alcotest.(check (list string))
                    "link fields"
                    [ "kind"; "raw_target"; "reference_id"; "resolved"; "target" ]
                    names
              | _ -> Alcotest.fail "row")
            rows;
          let find raw_target =
            List.find_opt
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "raw_target" fields with
                    | Some (Output.Json.String value) -> value = raw_target
                    | _ -> false)
                | _ -> false)
              rows
          in
          let check_unresolved raw_target expected_kind =
            match find raw_target with
            | Some (Output.Json.Object fields) ->
                Alcotest.(check (option string))
                  (raw_target ^ " kind") (Some expected_kind)
                  (match List.assoc_opt "kind" fields with
                  | Some (Output.Json.String value) -> Some value
                  | _ -> None);
                Alcotest.(check bool)
                  (raw_target ^ " unresolved") false
                  (match List.assoc_opt "resolved" fields with
                  | Some (Output.Json.Bool value) -> value
                  | _ -> Alcotest.fail "missing resolved flag");
                Alcotest.(check bool)
                  (raw_target ^ " target null") true
                  (List.assoc_opt "target" fields = Some Output.Json.Null)
            | _ -> Alcotest.fail ("missing unresolved reference row: " ^ raw_target)
          in
          (match find "target" with
          | Some (Output.Json.Object fields) ->
              Alcotest.(check bool)
                "resolved true" true
                (match List.assoc_opt "resolved" fields with
                | Some (Output.Json.Bool value) -> value
                | _ -> Alcotest.fail "missing resolved flag");
              (match List.assoc_opt "target" fields with
              | Some (Output.Json.Object target) ->
                  Alcotest.(check (option string))
                    "resolved target path" (Some "target.md")
                    (match List.assoc_opt "document_path" target with
                    | Some (Output.Json.String value) -> Some value
                    | _ -> None)
              | _ -> Alcotest.fail "missing resolved target")
          | _ -> Alcotest.fail "missing resolved reference row");
          check_unresolved "missing" "link";
          check_unresolved "missing-embed" "embed"
      | _ -> Alcotest.fail "array")

let test_note_show_vault_relative_path_http () =
  with_ready_service
    ~vault_contents:[ ("notes/a.md", "# A\n\nbody\n") ]
    (fun service vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"notes/a.md"}|} ()
      in
      Alcotest.(check int) "show" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "path" fields with
          | Some (Output.Json.String path) ->
              Alcotest.(check string) "relative" "notes/a.md" path;
              Alcotest.(check bool)
                "vault-relative" true (Filename.is_relative path)
          | _ -> Alcotest.fail "path")
      | _ -> Alcotest.fail "object");
      let abs = Filename.concat vault "notes/a.md" in
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:
            (Output.Json.to_string
               (Output.Json.Object [ ("ref", Output.Json.String abs) ]))
          ()
      in
      Alcotest.(check int) "absolute rejected" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope")

let test_search_filter_unknown_member_rejected () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nfilter_unknown_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:
            {|{"query":"filter_unknown_token","filter":{"nope":true}}|}
          ()
      in
      Alcotest.(check int) "unknown filter" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "error")
      | _ -> Alcotest.fail "envelope")

let test_neighborhood_depth_default_and_invalid () =
  with_ready_service
    ~vault_contents:
      [
        ("hub.md", "# Hub\n\n[[spoke]]\n");
        ("spoke.md", "# Spoke\n\nbody\n");
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/neighborhood"
          ~body:{|{"ref":"hub.md"}|} ()
      in
      Alcotest.(check int) "default depth" 200 status;
      (match parse_json_body body with
      | Output.Json.List rows ->
          let has_seed =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "document_path" fields,
                        List.assoc_opt "distance" fields )
                    with
                    | ( Some (Output.Json.String "hub.md"),
                        Some (Output.Json.Int 0) ) ->
                        true
                    | _ -> false)
                | _ -> false)
              rows
          in
          let has_spoke =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "document_path" fields,
                        List.assoc_opt "distance" fields )
                    with
                    | ( Some (Output.Json.String "spoke.md"),
                        Some (Output.Json.Int 1) ) ->
                        true
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool) "seed d0" true has_seed;
          Alcotest.(check bool) "spoke d1" true has_spoke;
          List.iter
            (function
              | Output.Json.Object fields ->
                  let names =
                    List.map fst fields |> List.sort String.compare
                  in
                  Alcotest.(check (list string))
                    "neighborhood fields" [ "distance"; "document_path" ] names
              | _ -> Alcotest.fail "row")
            rows
      | _ -> Alcotest.fail "array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/neighborhood"
          ~body:{|{"ref":"hub.md","depth":0}|} ()
      in
      Alcotest.(check int) "depth 0" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "missing error")
      | _ -> Alcotest.fail "envelope")

let test_hybrid_without_embedding_provider () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nhybrid_no_provider_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/query"
          ~body:{|{"query":"hybrid_no_provider_token"}|} ()
      in
      Alcotest.(check int) "hybrid blocked" 503 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "provider unavailable" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "embedding_provider_unavailable") ->
                    true
                | _ -> false)
          | _ -> Alcotest.fail "missing error")
      | _ -> Alcotest.fail "envelope")

let test_cypher_params_optional_and_bound () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# Alpha\n\ncypher_params_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:
            {|{"query":"MATCH (d:Document) RETURN d.path AS path ORDER BY path"}|}
          ()
      in
      Alcotest.(check int) "no params" 200 status;
      (match parse_json_body body with
      | Output.Json.List rows ->
          Alcotest.(check bool) "has rows" true (rows <> [])
      | _ -> Alcotest.fail "array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:{|{"query":"MATCH (d:Document) RETURN d.path"}|} ()
      in
      Alcotest.(check int) "unaliased expression" 200 status;
      (match parse_json_body body with
      | Output.Json.List [ Output.Json.Object fields ] ->
          Alcotest.(check bool)
            "engine column name" true
            (List.assoc_opt "d.path" fields = Some (Output.Json.String "a.md"))
      | _ -> Alcotest.fail "unaliased row");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:{|{"query":"MATCH (d:Document) RETURN *"}|} ()
      in
      Alcotest.(check int) "return star" 200 status;
      (match parse_json_body body with
      | Output.Json.List [ Output.Json.Object fields ] ->
          Alcotest.(check bool) "star includes d" true (List.mem_assoc "d" fields)
      | _ -> Alcotest.fail "return star row");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:
            {|{"query":"RETURN 'a' AS value UNION RETURN 'b' AS value ORDER BY value"}|}
          ()
      in
      Alcotest.(check int) "union" 200 status;
      (match parse_json_body body with
      | Output.Json.List rows ->
          let values =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "value" fields with
                    | Some (Output.Json.String value) -> Some value
                    | _ -> None)
                | _ -> None)
              rows
            |> List.sort String.compare
          in
          Alcotest.(check (list string)) "UNION values" [ "a"; "b" ] values
      | value ->
          Alcotest.fail ("unexpected UNION rows: " ^ Output.Json.to_string value));
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:{|{"query":"RETURN 1 AS x, 2 AS x"}|} ()
      in
      Alcotest.(check int) "duplicate columns" 400 status;
      (match parse_json_body body with
      | Output.Json.Object [ ("error", Output.Json.Object fields) ] ->
          Alcotest.(check bool)
            "duplicate invalid request" true
            (List.assoc_opt "code" fields
            = Some (Output.Json.String "invalid_request"))
      | _ -> Alcotest.fail "duplicate error envelope");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:{|{"query":"CALL SHOW_TABLES()"}|} ()
      in
      Alcotest.(check int) "invalid no-return query" 400 status;
      (match parse_json_body body with
      | Output.Json.Object [ ("error", Output.Json.Object fields) ] ->
          Alcotest.(check bool)
            "no-return invalid request" true
            (List.assoc_opt "code" fields
            = Some (Output.Json.String "invalid_request"))
      | _ -> Alcotest.fail "no-return error envelope");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:
            {|{"query":"MATCH (d:Document {path: $p}) RETURN d.path AS path","params":{"p":"a.md"}}|}
          ()
      in
      Alcotest.(check int) "with params" 200 status;
      (match parse_json_body body with
      | Output.Json.List [ Output.Json.Object fields ] -> (
          match List.assoc_opt "path" fields with
          | Some (Output.Json.String "a.md") -> ()
          | Some other ->
              Alcotest.fail ("unexpected " ^ Output.Json.to_string other)
          | None -> Alcotest.fail "missing path")
      | Output.Json.List rows ->
          Alcotest.fail
            (Printf.sprintf "expected one row, got %d" (List.length rows))
      | _ -> Alcotest.fail "array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:
            {|{"query":"RETURN $values AS values, $meta AS meta","params":{"values":[1,2],"meta":{"name":"nema"}}}|}
          ()
      in
      if status <> 200 then
        Alcotest.failf "container params: HTTP %d: %s" status body;
      (match parse_json_body body with
      | Output.Json.List [ Output.Json.Object fields ] ->
          Alcotest.(check bool)
            "list preserved" true
            (List.assoc_opt "values" fields
            = Some
                (Output.Json.List
                   [ Output.Json.Int 1; Output.Json.Int 2 ]));
          Alcotest.(check bool)
            "map preserved" true
            (List.assoc_opt "meta" fields
            = Some
                (Output.Json.Object
                   [ ("name", Output.Json.String "nema") ]))
      | _ -> Alcotest.fail "container param row");
      List.iter
        (fun invalid_params ->
          let status, body =
            call_handler service ~method_:"POST" ~path:"/cypher"
              ~body:
                (Printf.sprintf
                   {|{"query":"RETURN 1 AS n","params":%s}|}
                   invalid_params)
              ()
          in
          Alcotest.(check int) "invalid params" 400 status;
          match parse_json_body body with
          | Output.Json.Object fields -> (
              match List.assoc_opt "error" fields with
              | Some (Output.Json.Object error) ->
                  Alcotest.(check bool)
                    "invalid_request" true
                    (List.assoc_opt "code" error
                    = Some (Output.Json.String "invalid_request"))
              | _ -> Alcotest.fail "error envelope")
          | _ -> Alcotest.fail "error object")
        [ "null"; "[]"; {|"not-an-object"|} ])

let test_graph_and_cypher_without_embedding_provider () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  with_ready_service
    ~vault_contents:
      [
        ("hub.md", "# Hub\n\n[[spoke]]\n");
        ("spoke.md", "# Spoke\n\nbody\n");
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/links"
          ~body:{|{"ref":"hub.md"}|} ()
      in
      Alcotest.(check int) "links" 200 status;
      (match parse_json_body body with
      | Output.Json.List rows ->
          Alcotest.(check bool) "has links" true (rows <> [])
      | _ -> Alcotest.fail "links");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:{|{"query":"MATCH (d:Document) RETURN count(d) AS n"}|} ()
      in
      Alcotest.(check int) "cypher" 200 status;
      match parse_json_body body with
      | Output.Json.List _ -> ()
      | _ -> Alcotest.fail "cypher array")

let test_bm25_available_without_embedding_provider () =
  (* Ensure provider key is absent. *)
  Unix.putenv "OPENROUTER_API_KEY" "";
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nbm25_without_provider_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"bm25_without_provider_token","top":5}|} ()
      in
      Alcotest.(check int) "bm25 ok" 200 status;
      (match parse_json_body body with
      | Output.Json.List hits ->
          Alcotest.(check bool) "has hit" true (hits <> [])
      | _ -> Alcotest.fail "search array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/vsearch"
          ~body:{|{"query":"bm25_without_provider_token"}|} ()
      in
      Alcotest.(check int) "vsearch blocked" 503 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "provider unavailable" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "embedding_provider_unavailable") ->
                    true
                | _ -> false)
          | _ -> Alcotest.fail "missing error")
      | _ -> Alcotest.fail "envelope")

let test_graph_backlinks_row_shape_http () =
  with_ready_service
    ~vault_contents:
      [
        ("target.md", "# Target\n\nbody\n");
        ("src.md", "# Src\n\n[[target]]\n");
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/backlinks"
          ~body:{|{"ref":"target.md"}|} ()
      in
      Alcotest.(check int) "backlinks" 200 status;
      match parse_json_body body with
      | Output.Json.List rows ->
          Alcotest.(check bool) "has rows" true (rows <> []);
          List.iter
            (function
              | Output.Json.Object fields ->
                  let names =
                    List.map fst fields |> List.sort String.compare
                  in
                  Alcotest.(check (list string))
                    "backlink fields"
                    [ "kind"; "reference_id"; "source_document_path" ]
                    names
              | _ -> Alcotest.fail "row")
            rows
      | _ -> Alcotest.fail "array")

let test_http_top_must_be_positive () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\ntop_positive_token\n") ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"top_positive_token","top":0}|} ()
      in
      Alcotest.(check int) "top 0" 400 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "invalid_request" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "invalid_request") -> true
                | _ -> false)
          | _ -> Alcotest.fail "missing error")
      | _ -> Alcotest.fail "envelope")

let test_graph_orphans_and_tagged_row_shape () =
  with_ready_service
    ~vault_contents:
      [
        ("hub.md", "---\ntags: [alpha]\n---\n# Hub\n\n[[spoke]]\n");
        ("spoke.md", "# Spoke\n\nbody\n");
        ("island.md", "# Island\n\nalone\n");
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/orphans"
          ~body:"{}" ()
      in
      Alcotest.(check int) "orphans" 200 status;
      (match parse_json_body body with
      | Output.Json.List rows ->
          Alcotest.(check bool) "has orphan" true (rows <> []);
          List.iter
            (function
              | Output.Json.Object fields ->
                  (match List.assoc_opt "document_path" fields with
                  | Some (Output.Json.String _) -> ()
                  | _ -> Alcotest.fail "orphan missing document_path");
                  Alcotest.(check int)
                    "orphan only path" 1 (List.length fields)
              | _ -> Alcotest.fail "orphan row")
            rows
      | _ -> Alcotest.fail "orphans array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/tagged"
          ~body:{|{"tag":"alpha"}|} ()
      in
      Alcotest.(check int) "tagged" 200 status;
      match parse_json_body body with
      | Output.Json.List rows ->
          Alcotest.(check bool) "has tagged" true (rows <> []);
          List.iter
            (function
              | Output.Json.Object fields ->
                  let names =
                    List.map fst fields |> List.sort String.compare
                  in
                  Alcotest.(check (list string))
                    "tagged fields" [ "document_path"; "tag" ] names
              | _ -> Alcotest.fail "tagged row")
            rows
      | _ -> Alcotest.fail "tagged array")

let test_accepted_rebuild_serves_previous_generation () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nrebuild_block_token\n") ]
    (fun service _vault ->
      match Service.accept_rebuild service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          (* Acceptance and candidate planning leave the previous committed
             generation available. Only in-place mutation blocks queries. *)
          let status, _body =
            call_handler service ~method_:"POST" ~path:"/search"
              ~body:{|{"query":"rebuild_block_token"}|} ()
          in
          Alcotest.(check int) "previous generation served" 200 status;
          let status, _body =
            call_handler service ~method_:"GET" ~path:"/health" ()
          in
          Alcotest.(check int) "health available" 200 status;
          let status, body =
            call_handler service ~method_:"GET"
              ~path:("/rebuild/" ^ (Service_state.id job)) ()
          in
          Alcotest.(check int) "rebuild status available" 200 status;
          (match parse_json_body body with
          | Output.Json.Object fields ->
              Alcotest.(check bool)
                "status id" true
                (match List.assoc_opt "id" fields with
                | Some (Output.Json.String id) -> id = (Service_state.id job)
                | _ -> false)
          | _ -> Alcotest.fail "status object");
          (* Finish rebuild so later tests against this fixture are clean. *)
          let rec pump n =
            if n <= 0 then Alcotest.fail "rebuild did not complete"
            else (
              Service.run_maintenance_once service;
              match
                Service.job_status service ~kind:Service_state.Rebuild
                  ~id:(Service_state.id job)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j -> (
                  match Service_state.state j with
                  | Service_state.Completed -> ()
                  | Failed ->
                      Alcotest.fail
                        (match Service_state.error j with
                        | Some err -> err.message
                        | None -> "rebuild failed")
                  | Accepted | Running -> pump (n - 1)))
          in
          pump 40;
          let status, _body =
            call_handler service ~method_:"POST" ~path:"/search"
              ~body:{|{"query":"rebuild_block_token"}|} ()
          in
          Alcotest.(check int) "search after rebuild" 200 status)

let test_path_add_resolves_existing_reference () =
  with_ready_service
    ~vault_contents:[ ("src.md", "# Src\n\n[[missing_target]]\n") ]
    (fun service vault ->
      (* Before target exists, link is unresolved. *)
      (match
         call_handler service ~method_:"POST" ~path:"/graph/links"
           ~body:{|{"ref":"src.md"}|} ()
       with
      | status, body ->
          Alcotest.(check int) "links" 200 status;
          match parse_json_body body with
          | Output.Json.List rows ->
              let resolved =
                List.exists
                  (function
                    | Output.Json.Object fields -> (
                        match List.assoc_opt "resolved" fields with
                        | Some (Output.Json.Bool true) -> true
                        | _ -> false)
                    | _ -> false)
                  rows
              in
              Alcotest.(check bool) "unresolved before" true (not resolved)
          | _ -> Alcotest.fail "links array");
      write_file (Filename.concat vault "missing_target.md")
        "# Missing Target\n\nnow present\n";
      Service.observe_watch_event service
        {
          Watcher.vault_path = Some "missing_target.md";
          kind = Watcher.Created;
        };
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/links"
          ~body:{|{"ref":"src.md"}|} ()
      in
      Alcotest.(check int) "links after" 200 status;
      match parse_json_body body with
      | Output.Json.List rows ->
          let resolved =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "resolved" fields with
                    | Some (Output.Json.Bool true) -> true
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool) "resolved after add" true resolved
      | _ -> Alcotest.fail "links array")

let test_watch_coalesce_waits_quiet_period () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\ncoalesce_original\n") ]
    (fun service vault ->
      write_file (Filename.concat vault "a.md") "# A\n\ncoalesce_updated_token\n";
      Service.observe_watch_event service
        { Watcher.vault_path = Some "a.md"; kind = Watcher.Modified };
      (* Before 500ms quiet period, maintenance must not publish. *)
      Service.run_maintenance_once service;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"a.md"}|} ()
      in
      Alcotest.(check int) "show before quiet" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "body" fields with
          | Some (Output.Json.String body) ->
              let has_updated =
                let needle = "coalesce_updated_token" in
                let n = String.length needle in
                let rec loop i =
                  i + n <= String.length body
                  && (String.sub body i n = needle || loop (i + 1))
                in
                loop 0
              in
              Alcotest.(check bool)
                "not published early" true (not has_updated)
          | _ -> Alcotest.fail "missing body")
      | _ -> Alcotest.fail "note object");
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      Service.run_maintenance_once service;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"a.md"}|} ()
      in
      Alcotest.(check int) "show after quiet" 200 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "body" fields with
          | Some (Output.Json.String body) ->
              let has_updated =
                let needle = "coalesce_updated_token" in
                let n = String.length needle in
                let rec loop i =
                  i + n <= String.length body
                  && (String.sub body i n = needle || loop (i + 1))
                in
                loop 0
              in
              Alcotest.(check bool) "published after quiet" true has_updated
          | _ -> Alcotest.fail "missing body")
      | _ -> Alcotest.fail "note object")

let recording_observer observations : Service.work_observer =
  {
    run =
      (fun ~name ~attrs f ->
        observations := (name, attrs) :: !observations;
        f ());
  }

let counting_observer work : Service.work_observer =
  {
    run =
      (fun ~name:_ ~attrs:_ f ->
        incr work;
        f ());
  }

let test_background_sync_wakes_without_polling () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  let observations = ref [] in
  with_ready_service ~work_observer:(recording_observer observations)
    ~vault_contents:[] (fun service _vault ->
      with_background service (fun mono_clock ->
          let job =
            match Service.accept_sync service with
            | Ok job -> job
            | Error error -> Alcotest.fail error.Error.message
          in
          let completed () =
            match
              Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
            with
            | Ok job -> Service_state.state job = Service_state.Completed
            | Error error -> Alcotest.fail error.Error.message
          in
          Alcotest.(check bool)
            "accepted Sync wakes maintenance" true
            (await_until mono_clock 40 completed);
          Alcotest.(check bool)
            "job span identifies operation" true
            (List.exists
               (fun (name, attrs) ->
                 name = "nema.maintenance.job"
                 && List.assoc_opt "job_id" attrs = Some (Service_state.id job)
                 && List.assoc_opt "kind" attrs = Some "sync")
               !observations)))

let test_background_quiescence_has_no_periodic_work () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  let work = ref 0 in
  with_ready_service ~work_observer:(counting_observer work) ~vault_contents:[]
    (fun service _vault ->
      with_background service (fun mono_clock ->
          Alcotest.(check bool)
            "initial classification completed" true
            (await_until mono_clock 20 (fun () -> !work >= 2));
          let settled = !work in
          Eio.Time.Mono.sleep mono_clock 1.1;
          Alcotest.(check int)
            "no periodic maintenance while quiescent" settled !work))

let test_background_watcher_wakes_without_polling () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  let observations = ref [] in
  with_ready_service ~work_observer:(recording_observer observations)
    ~vault_contents:[ ("before.md", "# Before\n\nbefore_background_watch\n") ]
    (fun service vault ->
      with_background service (fun mono_clock ->
          write_file (Filename.concat vault "after.md")
            "# After\n\nafter_background_watch\n";
          let indexed () =
            match Service.health service with
            | Ok health -> health.Health.current_documents = 2
            | Error message -> Alcotest.fail message
          in
          Alcotest.(check bool)
            "inotify wakes maintenance after debounce" true
            (await_until mono_clock 60 indexed);
          Alcotest.(check bool)
            "inotify span has operational context" true
            (List.exists
               (fun (name, attrs) ->
                 name = "nema.maintenance.inotify"
                 && Option.is_some (List.assoc_opt "pending_paths_before" attrs)
                 && Option.is_some (List.assoc_opt "overflow_before" attrs)
                 && Option.is_some (List.assoc_opt "status" attrs))
               !observations)))

let test_background_exits_on_job_persistence_failure () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  with_ready_service ~vault_contents:[] (fun service _vault ->
      (match Service.accept_sync service with
      | Ok _ -> ()
      | Error error -> Alcotest.fail error.Error.message);
      with_unwritable_state_dir (fun () ->
          Eio_main.run @@ fun env ->
          Eio.Switch.run @@ fun sw ->
          let mono_clock = Eio.Stdenv.mono_clock env in
          let stop, stop_resolver = Eio.Promise.create () in
          let worker =
            Eio.Fiber.fork_promise ~sw (fun () ->
                Service.run_background service ~mono_clock ~stop)
          in
          let outcome =
            Eio.Fiber.first
              (fun () ->
                try
                  Eio.Promise.await_exn worker;
                  `Returned
                with exn -> `Failed exn)
              (fun () ->
                Eio.Time.Mono.sleep mono_clock 0.5;
                `Timed_out)
          in
          if not (Eio.Promise.is_resolved stop) then
            Eio.Promise.resolve stop_resolver ();
          Service.interrupt service;
          match outcome with
          | `Failed _ -> ()
          | `Returned -> Alcotest.fail "background scheduler returned silently"
          | `Timed_out ->
              Alcotest.fail "background scheduler retried a stuck accepted job"))

let set_running_sync_for_background id =
  let now = Time_util.now_unix () in
  let sync =
    pending_job ~kind:Service_state.Sync ~state:Service_state.Running ~id
      ~accepted_at:now
  in
  let persisted = load_test_state () in
  save_test_state (install_test_active persisted Service_state.Sync sync)

let test_background_running_sync_waits_for_watcher_deadline () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  let work = ref 0 in
  with_ready_service ~work_observer:(counting_observer work) ~vault_contents:[]
    (fun service vault ->
      set_running_sync_for_background "background-running-sync-dirty";
      write_file (Filename.concat vault "during.md")
        "# During\n\nbackground_running_sync_dirty\n";
      Service.observe_watch_event service
        { Watcher.vault_path = Some "during.md"; kind = Watcher.Created };
      with_background service (fun mono_clock ->
          Eio.Time.Mono.sleep mono_clock 0.2;
          Alcotest.(check bool)
            "dirty embedding demand does not spin before debounce" true (!work <= 2);
          Alcotest.(check bool)
            "watcher deadline reconciles running Sync" true
            (await_until mono_clock 40 (fun () ->
                 match Service.health service with
                 | Ok health -> health.Health.current_documents = 1
                 | Error message -> Alcotest.fail message))))

let test_background_running_sync_uses_watcher_without_worker_deadline () =
  Unix.putenv "OPENROUTER_API_KEY" "";
  let work = ref 0 in
  with_ready_service ~work_observer:(counting_observer work) ~vault_contents:[]
    (fun service vault ->
      with_background service (fun mono_clock ->
          Alcotest.(check bool)
            "initial embedding demand settles" true
            (await_until mono_clock 20 (fun () -> !work >= 2));
          set_running_sync_for_background "background-running-sync-no-worker";
          write_file (Filename.concat vault "during.md")
            "# During\n\nbackground_running_sync_no_worker\n";
          Service.observe_watch_event service
            { Watcher.vault_path = Some "during.md"; kind = Watcher.Created };
          Alcotest.(check bool)
            "watcher deadline is sufficient for running Sync" true
            (await_until mono_clock 40 (fun () ->
                 match Service.health service with
                 | Ok health -> health.Health.current_documents = 1
                 | Error message -> Alcotest.fail message))))

let test_watch_path_event_incremental_reconcile () =
  with_ready_service
    ~vault_contents:
      [
        ("keep.md", "# Keep\n\nkeep_only_token\n");
        ("touch.md", "# Touch\n\ntouch_original_token\n");
      ]
    (fun service vault ->
      (* Change two files, but only notify the watcher about one path. *)
      write_file (Filename.concat vault "touch.md")
        "# Touch\n\ntouchchangedalpha\n";
      write_file (Filename.concat vault "silent.md")
        "# Silent\n\nsilentonlybeta\n";
      Service.observe_watch_event service
        {
          Watcher.vault_path = Some "touch.md";
          kind = Watcher.Modified;
        };
      (* Coalesce quiet period is 500ms. *)
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      (* Draining real inotify writes can restart the 500ms quiet period. *)
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"touch.md"}|} ()
      in
      Alcotest.(check int) "touch show" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "body" fields with
          | Some (Output.Json.String body) ->
              Alcotest.(check bool)
                "touch body updated" true
                (let needle = "touchchangedalpha" in
                 let n = String.length needle in
                 let rec loop i =
                   i + n <= String.length body
                   && (String.sub body i n = needle || loop (i + 1))
                 in
                 loop 0)
          | _ -> Alcotest.fail "missing body")
      | _ -> Alcotest.fail "note object");
      (* The recursive watcher independently observes and reconciles silent.md. *)
      let status, _body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"silent.md"}|} ()
      in
      Alcotest.(check int)
        "unrelated real event reconciled" 200 status)

let test_watch_populated_directory_move () =
  with_ready_service ~vault_contents:[] (fun service vault ->
      (match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          if not (String.equal (Health.watcher_status_to_string h.Health.watcher_status) "healthy") then
            Alcotest.skip ());
      let outside = temp_dir "nema-watch-move" in
      let incoming = Filename.concat outside "incoming" in
      let nested = Filename.concat incoming "nested" in
      Unix.mkdir incoming 0o755;
      Unix.mkdir nested 0o755;
      write_file (Filename.concat nested "note.md")
        "# Moved note\n\nmoved_directory_token\n";
      let inside = Filename.concat vault "incoming" in
      Unix.rename incoming inside;
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"incoming/nested/note.md"}|} ()
      in
      Alcotest.(check int) "moved-in note indexed" 200 status;
      Unix.rename inside (Filename.concat outside "moved-out");
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"incoming/nested/note.md"}|} ()
      in
      Alcotest.(check int) "moved-out note deleted" 404 status)

let test_watch_runtime_exclusions () =
  with_ready_service
    ~vault_contents:
      [
        ("alias.md", "# Original\n\noriginal_alias_token\n");
        ("ineligible.md", "# Ineligible\n\nineligible_token\n");
        ("parent/child.md", "# Child\n\nchild_token\n");
      ]
    (fun service vault ->
      let outside = Filename.temp_file "nema-runtime-file-link" ".md" in
      write_file outside "# Outside\n\noutside_alias_token\n";
      Unix.unlink (Filename.concat vault "alias.md");
      Unix.symlink outside (Filename.concat vault "alias.md");
      Unix.unlink (Filename.concat vault "ineligible.md");
      Unix.mkdir (Filename.concat vault "ineligible.md") 0o755;
      Unix.unlink (Filename.concat vault "parent/child.md");
      Unix.rmdir (Filename.concat vault "parent");
      write_file (Filename.concat vault "parent") "not a directory\n";
      Unix.mkdir (Filename.concat vault ".obsidian") 0o755;
      write_file (Filename.concat vault ".obsidian/hidden.md")
        "# Hidden\n\nhidden_obsidian_token\n";
      Unix.mkdir (Filename.concat vault "notes") 0o755;
      Unix.mkdir (Filename.concat vault "notes/.obsidian") 0o755;
      write_file (Filename.concat vault "notes/.obsidian/nested.md")
        "# Nested hidden\n\nnested_hidden_obsidian_token\n";
      Service.observe_watch_event service
        { Watcher.vault_path = Some "alias.md"; kind = Watcher.Modified };
      Service.observe_watch_event service
        { Watcher.vault_path = Some "ineligible.md"; kind = Watcher.Modified };
      Service.observe_watch_event service
        {
          Watcher.vault_path = Some "parent/child.md";
          kind = Watcher.Modified;
        };
      Service.observe_watch_event service
        {
          Watcher.vault_path = Some ".obsidian/hidden.md";
          kind = Watcher.Created;
        };
      Service.observe_watch_event service
        {
          Watcher.vault_path = Some "notes/.obsidian/nested.md";
          kind = Watcher.Created;
        };
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      Unix.sleepf 0.6;
      Service.run_maintenance_once service;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"alias.md"}|} ()
      in
      Alcotest.(check int) "file symlink removes document" 404 status;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"ineligible.md"}|} ()
      in
      Alcotest.(check int) "directory replacement removes document" 404 status;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"parent/child.md"}|} ()
      in
      Alcotest.(check int) "non-directory parent removes document" 404 status;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":".obsidian/hidden.md"}|} ()
      in
      Alcotest.(check int) "obsidian file excluded" 404 status;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"notes/.obsidian/nested.md"}|} ()
      in
      Alcotest.(check int) "nested obsidian file excluded" 404 status)

let test_watch_overflow_triggers_rescan () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nunique_overflow_token\n") ]
    (fun service vault ->
      write_file (Filename.concat vault "b.md")
        "# B\n\nunique_overflow_token two\n";
      Service.observe_watch_event service
        { Watcher.vault_path = None; kind = Watcher.Overflow };
      (match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check string)
            "degraded after overflow" "degraded" (Health.watcher_status_to_string h.Health.watcher_status));
      Service.run_maintenance_once service;
      (match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check string)
            "healthy after rescan" "healthy" (Health.watcher_status_to_string h.Health.watcher_status));
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"unique_overflow_token","top":10}|} ()
      in
      Alcotest.(check int) "search" 200 status;
      match parse_json_body body with
      | Output.Json.List hits ->
          let paths =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              hits
            |> List.sort_uniq String.compare
          in
          Alcotest.(check bool) "saw a" true (List.mem "a.md" paths);
          Alcotest.(check bool) "saw b" true (List.mem "b.md" paths)
      | _ -> Alcotest.fail "search array")

let test_watch_overflow_retries_after_vault_returns () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\noverflow_retry_a\n") ]
    (fun service vault ->
      let unavailable = vault ^ "-unavailable" in
      Unix.rename vault unavailable;
      Service.observe_watch_event service
        { Watcher.vault_path = None; kind = Watcher.Overflow };
      Service.run_maintenance_once service;
      (match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check string)
            "recovery remains degraded" "degraded" (Health.watcher_status_to_string h.Health.watcher_status));
      Unix.rename unavailable vault;
      write_file (Filename.concat vault "b.md") "# B\n\noverflow_retry_b\n";
      Unix.sleepf 1.1;
      Service.run_maintenance_once service;
      let status, _ =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"b.md"}|} ()
      in
      Alcotest.(check int) "retry reconciles returned vault" 200 status)

let test_backlinks_include_section_and_block_targets () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\n## Sec\n\nParagraph ^bid\n";
      upsert "from_sec.md" "# FromSec\n\n[[target#Sec]]\n";
      upsert "from_block.md" "# FromBlock\n\n[[target#^bid]]\n";
      upsert "from_doc.md" "# FromDoc\n\n[[target]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      (match graph_backlinks conn ~document_path:"target.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let sources =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "source_document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              rows
            |> List.sort_uniq String.compare
          in
          Alcotest.(check (list string))
            "all three backlinks"
            [ "from_block.md"; "from_doc.md"; "from_sec.md" ]
            sources);
      match graph_neighborhood conn ~document_path:"target.md" ~depth:1 with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let paths =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              rows
          in
          Alcotest.(check bool) "seed" true (List.mem "target.md" paths);
          Alcotest.(check bool) "sec" true (List.mem "from_sec.md" paths);
          Alcotest.(check bool) "block" true (List.mem "from_block.md" paths);
          Alcotest.(check bool) "doc" true (List.mem "from_doc.md" paths))

let test_reference_filter_section_and_block_targets () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\n## Section One\n\nParagraph ^bid\n";
      upsert "src.md"
        "# Src\n\nunique_frag_ref_token [[target#Section One]] and [[target#^bid]]\n";
      upsert "other.md" "# Other\n\nunique_frag_ref_token alone\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "reference",
                      Output.Json.Object
                        [
                          ("direction", Output.Json.String "outgoing");
                          ("document_path", Output.Json.String "target.md");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_frag_ref_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only src" "src.md" h.Search.document_path)
            hits)

let test_self_link_still_orphan_and_filterable () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "solo.md" "# Solo\n\n[[solo]] unique_self_ref_token\n";
      upsert "hub.md" "# Hub\n\n[[spoke]]\n";
      upsert "spoke.md" "# Spoke\n\nbody\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      (match graph_links conn ~document_path:"hub.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          Alcotest.(check bool) "hub has outgoing link" true (rows <> []));
      (match graph_orphans conn with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let paths =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              rows
          in
          Alcotest.(check bool) "solo is orphan" true (List.mem "solo.md" paths);
          Alcotest.(check bool)
            "hub not orphan" true (not (List.mem "hub.md" paths));
          Alcotest.(check bool)
            "spoke not orphan" true (not (List.mem "spoke.md" paths)));
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "reference",
                      Output.Json.Object
                        [
                          ("direction", Output.Json.String "outgoing");
                          ("document_path", Output.Json.String "solo.md");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_self_ref_token"
          ~top:5 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "self-ref eligible" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "solo" "solo.md" h.Search.document_path)
            hits)

let test_kind_frontmatter_is_ordinary_property () =
  with_db (fun conn embedding ->
      let source =
        "---\nkind: project\ntype: epic\n---\n# Kinded\n\nunique_kind_token\n"
      in
      match
        Project.of_source ~path:"kinded.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let q =
            Db.Query.raw
              ~cypher:
                "MATCH (d:Document {path: 'kinded.md'})-[:HasProperty]->(p:Property)\n\
                 WHERE p.path IN ['/kind','/type']\n\
                 RETURN p.path AS path, p.value_type AS vt, p.value AS value\n\
                 ORDER BY path"
              ~decode:
                Db.Decode.(
                  tuple3 (string "path") (string "vt") (string "value"))
              ()
          in
          match Db.Connection.query conn q with
          | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
          | Ok rows ->
              Alcotest.(check int) "two props" 2 (List.length rows);
              List.iter
                (fun (path, vt, value) ->
                  Alcotest.(check string) "string type" "string" vt;
                  Alcotest.(check bool)
                    "ordinary value" true
                    (String.length value > 0 && path <> ""))
                rows;
              (* No schema table/column named kind. *)
              let filter =
                match
                  Filter.parse
                    (Some
                       (Output.Json.Object
                          [
                            ( "property",
                              Output.Json.Object
                                [
                                  ( "origin",
                                    Output.Json.String "frontmatter" );
                                  ("path", Output.Json.String "/kind");
                                  ("op", Output.Json.String "eq");
                                  ("value_type", Output.Json.String "string");
                                  ("value", Output.Json.String "project");
                                ] );
                          ]))
                with
                | Ok f -> f
                | Error e -> Alcotest.fail e
              in
              match
                search conn ~mode:Search.Bm25 ~query:"unique_kind_token"
                  ~top:5 ~filter ~query_vec:None ~embedding_ready:false
                  ~embedding_compatible:true ~provider_available:false ~covered:0
                  ~total:1 ~worker_state:"idle" ~next_batch_at:None
              with
              | Error e -> Alcotest.fail (Search.show_error e)
              | Ok hits ->
                  Alcotest.(check bool) "kind filter hits" true (hits <> [])))

let test_tagged_relationship_origin () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "fm.md" "---\ntags: [alpha]\n---\n# FM\n\nbody\n";
      upsert "inline.md" "# Inline\n\n#beta\n";
      let q =
        Db.Query.raw
          ~cypher:
            "MATCH (d:Document)-[r:Tagged]->(t:Tag) RETURN d.path AS path, r.origin AS origin, t.key AS tag ORDER BY path"
          ~decode:
            Db.Decode.(tuple3 (string "path") (string "origin") (string "tag"))
          ()
      in
      match Db.Connection.query conn q with
      | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
      | Ok rows ->
          let fm =
            List.find_opt (fun (path, _, _) -> path = "fm.md") rows
          in
          let inline =
            List.find_opt (fun (path, _, _) -> path = "inline.md") rows
          in
          (match fm with
          | Some (_, origin, tag) ->
              Alcotest.(check string) "fm origin" "frontmatter" origin;
              Alcotest.(check string) "fm tag" "alpha" tag
          | None -> Alcotest.fail "missing fm tagged");
          match inline with
          | Some (_, origin, tag) ->
              Alcotest.(check string) "inline origin" "inline" origin;
              Alcotest.(check string) "inline tag" "beta" tag
          | None -> Alcotest.fail "missing inline tagged")

let test_rebuild_job_summary_fields () =
  with_ready_service
    ~vault_contents:
      [ ("a.md", "# A\n\nunique_rebuild_summary\n"); ("b.md", "# B\n\ny\n") ]
    (fun service _vault ->
      match Service.accept_rebuild service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok job ->
          let rec pump n =
            if n <= 0 then Alcotest.fail "rebuild did not complete"
            else (
              Service.run_maintenance_once service;
              match
                Service.job_status service ~kind:Service_state.Rebuild
                  ~id:(Service_state.id job)
              with
              | Error e -> Alcotest.fail e.Error.message
              | Ok j -> (
                  match Service_state.state j with
                  | Service_state.Completed -> j
                  | Failed ->
                      Alcotest.fail
                        (match Service_state.error j with
                        | Some err -> err.message
                        | None -> "rebuild failed")
                  | Accepted | Running -> pump (n - 1)))
          in
          let finished = pump 40 in
          (match Service_state.summary finished with
          | Some
              (Service_state.Rebuild_summary
                 {
                   documents_indexed;
                   documents_failed;
                   sections_indexed;
                   search_chunks_indexed;
                   _;
                 }) ->
              Alcotest.(check int) "indexed docs" 2 documents_indexed;
              Alcotest.(check int) "failed" 0 documents_failed;
              Alcotest.(check bool) "sections" true (sections_indexed >= 2);
              Alcotest.(check bool) "chunks" true (search_chunks_indexed >= 2)
          | Some _ -> Alcotest.fail "expected rebuild summary"
          | None -> Alcotest.fail "missing summary");
          let status, body =
            call_handler service ~method_:"GET"
              ~path:("/rebuild/" ^ (Service_state.id job)) ()
          in
          Alcotest.(check int) "status http" 200 status;
          match parse_json_body body with
          | Output.Json.Object fields -> (
              match List.assoc_opt "summary" fields with
              | Some (Output.Json.Object s) ->
                  Alcotest.(check bool)
                    "http documents_indexed" true
                    (match List.assoc_opt "documents_indexed" s with
                    | Some (Output.Json.Int 2) -> true
                    | _ -> false)
              | _ -> Alcotest.fail "http summary")
          | _ -> Alcotest.fail "status object")

let test_vector_search_exposes_distance () =
  with_db (fun conn embedding ->
      let source = "# Vec\n\nunique_vector_distance_token\n" in
      match
        Project.of_source ~path:"v.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match doc.search_chunks with
          | [] -> Alcotest.fail "chunk"
          | chunk :: _ ->
              let vector = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items:[ (chunk.id, chunk.embedding_key, vector) ]
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              let generation =
                match Nema__Corpus_store.read_generation conn with
                | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
                | Ok g -> g
              in
              (match
                 test_publish_embedding_state conn (Nema__Corpus_store.Ready generation)
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              let query_vec = [| 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. |] in
              match
                search conn ~mode:Search.Vector
                  ~query:"unique_vector_distance_token" ~top:5 ~filter:None
                  ~query_vec:(Some query_vec) ~embedding_ready:true
                  ~embedding_compatible:true ~provider_available:true ~covered:1
                  ~total:1 ~worker_state:"idle" ~next_batch_at:None
              with
              | Error e -> Alcotest.fail (Search.show_error e)
              | Ok [] -> Alcotest.fail "expected vector hit"
              | Ok (hit :: _) ->
                  Alcotest.(check bool)
                    "has distance" true (Option.is_some hit.distance);
                  Alcotest.(check bool)
                    "no score on pure vector" true (Option.is_none hit.score);
                  Alcotest.(check string) "path" "v.md" hit.document_path))

let test_property_origin_any_filter () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "fm.md"
        "---\nstatus: open\n---\n# FM\n\nunique_origin_any_token\n";
      upsert "inline.md"
        "# Inline\n\nstatus:: open\n\nunique_origin_any_token\n";
      upsert "other.md" "# Other\n\nunique_origin_any_token\n";
      (match
         Db.Connection.exec conn
           ~params:
             [
               Db.Param.string "document_path" "inline.md";
               Db.Param.string "id" "synthetic-inline-property";
               Db.Param.string "value" "\"open\"";
             ]
           "MATCH (d:Document {path: $document_path}) CREATE (p:Property {id: $id, document_path: $document_path, origin: 'inline', path: '/status', ordinal: 0, value_type: 'string', value: $value}) CREATE (d)-[:HasProperty]->(p)"
       with
      | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
      | Ok () -> ());
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "property",
                      Output.Json.Object
                        [
                          ("origin", Output.Json.String "any");
                          ("path", Output.Json.String "/status");
                          ("op", Output.Json.String "exists");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_origin_any_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:3 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          let paths =
            List.map (fun h -> h.Search.document_path) hits
            |> List.sort_uniq String.compare
          in
          Alcotest.(check bool) "fm" true (List.mem "fm.md" paths);
          Alcotest.(check bool) "inline" true (List.mem "inline.md" paths);
          Alcotest.(check bool) "not other" true (not (List.mem "other.md" paths)))

let test_hybrid_search_with_vectors () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> doc)
      in
      let doc_a =
        upsert "a.md" "# Alpha\n\nunique_hybrid_token alpha content\n"
      in
      let doc_b =
        upsert "b.md" "# Beta\n\nunique_hybrid_token beta content\n"
      in
      let publish doc vector =
        match doc.Project.search_chunks with
        | [] -> Alcotest.fail "chunk"
        | chunk :: _ -> (
            match
              publish_embeddings conn ~embedding_config:embedding
                ~items:[ (chunk.id, chunk.embedding_key, vector) ]
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      publish doc_a [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ];
      publish doc_b [ 0.; 1.; 0.; 0.; 0.; 0.; 0.; 0. ];
      let generation =
        match Nema__Corpus_store.read_generation conn with
        | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
        | Ok g -> g
      in
      (match
         test_publish_embedding_state conn (Nema__Corpus_store.Ready generation)
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let query_vec = [| 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. |] in
      match
        search conn ~mode:Search.Hybrid ~query:"unique_hybrid_token"
          ~top:5 ~filter:None ~query_vec:(Some query_vec) ~embedding_ready:true
          ~embedding_compatible:true ~provider_available:true ~covered:2
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [] -> Alcotest.fail "expected hybrid hits"
      | Ok (hit :: _) ->
          Alcotest.(check bool) "has score" true (Option.is_some hit.score);
          Alcotest.(check string) "top path" "a.md" hit.document_path)

let test_freshness_stale_only () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "live.md" "# Live\n\nunique_stale_only_token\n";
      upsert "old.md" "# Old\n\nunique_stale_only_token\n";
      (match test_mark_stale conn ~path:"old.md" with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [ ("freshness", Output.Json.String "stale") ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_stale_only_token"
          ~top:10 ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has stale hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only old" "old.md" h.Search.document_path;
              Alcotest.(check bool) "stale flag" true h.stale)
            hits)

let test_graph_neighborhood_http () =
  with_ready_service
    ~vault_contents:
      [
        ("hub.md", "# Hub\n\n[[spoke]]\n");
        ("spoke.md", "# Spoke\n\nbody\n");
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/neighborhood"
          ~body:{|{"ref":"hub.md","depth":1}|} ()
      in
      Alcotest.(check int) "neighborhood" 200 status;
      let nodes = parse_json_body body in
      let too_deep, _ =
        call_handler service ~method_:"POST" ~path:"/graph/neighborhood"
          ~body:{|{"ref":"hub.md","depth":11}|} ()
      in
      Alcotest.(check int) "bounded depth" 400 too_deep;
      match nodes with
      | Output.Json.List nodes ->
          let paths =
            List.filter_map
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "document_path" fields with
                    | Some (Output.Json.String p) -> Some p
                    | _ -> None)
                | _ -> None)
              nodes
          in
          Alcotest.(check bool) "hub" true (List.mem "hub.md" paths);
          Alcotest.(check bool) "spoke" true (List.mem "spoke.md" paths)
      | _ -> Alcotest.fail "neighborhood list")

let test_document_rename_via_sync () =
  with_ready_service
    ~vault_contents:
      [ ("old.md", "# Old\n\nunique_rename_token lives here\n") ]
    (fun service vault ->
      let old_path = Filename.concat vault "old.md" in
      let new_path = Filename.concat vault "new.md" in
      Unix.rename old_path new_path;
      (match Service.accept_sync service with
      | Error e -> Alcotest.fail e.Error.message
      | Ok _ ->
          Service.run_maintenance_once service;
          Service.run_maintenance_once service);
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:
            {|{"query":"unique_rename_token","top":5}|}
          ()
      in
      Alcotest.(check int) "search" 200 status;
      (match parse_json_body body with
      | Output.Json.List hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (function
              | Output.Json.Object fields -> (
                  match List.assoc_opt "document_path" fields with
                  | Some (Output.Json.String "new.md") -> ()
                  | Some (Output.Json.String other) ->
                      Alcotest.fail ("unexpected path " ^ other)
                  | _ -> Alcotest.fail "missing path")
              | _ -> Alcotest.fail "hit shape")
            hits
      | _ -> Alcotest.fail "search array");
      let status, _body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:{|{"ref":"old.md"}|} ()
      in
      Alcotest.(check int) "old gone" 404 status)

let test_property_null_eq_filter () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "nil.md"
        "---\nempty: null\n---\n# Nil\n\nunique_null_token\n";
      upsert "str.md"
        "---\nempty: x\n---\n# Str\n\nunique_null_token\n";
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "property",
                      Output.Json.Object
                        [
                          ("origin", Output.Json.String "frontmatter");
                          ("path", Output.Json.String "/empty");
                          ("op", Output.Json.String "eq");
                          ("value_type", Output.Json.String "null");
                          ("value", Output.Json.Null);
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_null_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only nil" "nil.md" h.Search.document_path)
            hits)

let test_path_eq_filter_search () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "notes/a.md" "# A\n\nunique_patheq_token\n";
      upsert "notes/b.md" "# B\n\nunique_patheq_token\n";
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "path",
                      Output.Json.Object
                        [
                          ("op", Output.Json.String "eq");
                          ("value", Output.Json.String "notes/a.md");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_patheq_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string)
                "only a" "notes/a.md" h.Search.document_path)
            hits)

let test_embedding_worker_unavailable_without_key () =
  (* Ensure no provider key is visible to the Service. *)
  Unix.putenv "OPENROUTER_API_KEY" "";
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nx\n") ]
    (fun service _vault ->
      match Service.health service with
      | Error message -> Alcotest.fail message
      | Ok h ->
          Alcotest.(check bool) "structurally ready" true h.Health.ready;
          Alcotest.(check string)
            "worker unavailable" "unavailable"
            (Health.worker_state_to_string h.Health.worker_state);
          Alcotest.(check bool) "has queued demand" true (h.total_chunks > 0);
          Alcotest.(check int)
            "all uncovered chunks queued" h.total_chunks h.queue_size;
          Alcotest.(check int) "none covered" 0 h.covered_chunks)

let test_db_lock_single_owner () =
  let state = temp_dir "nema-lock-state" in
  Unix.putenv "XDG_STATE_HOME" state;
  match Paths.try_acquire_db_lock () with
  | Error message -> Alcotest.fail message
  | Ok fd ->
      Fun.protect
        ~finally:(fun () -> release_db_lock fd)
        (fun () ->
          (* lockf is process-owned: a second open in this process still
             succeeds, so probe exclusivity from a child. *)
          match Unix.fork () with
          | 0 -> (
              match Paths.try_acquire_db_lock () with
              | Ok fd2 ->
                  release_db_lock fd2;
                  exit 2
              | Error message ->
                  if
                    message
                    = "another Nema service already owns this database"
                  then exit 0
                  else exit 3)
          | child -> (
              let _, status = Unix.waitpid [] child in
              match status with
              | Unix.WEXITED 0 -> ()
              | Unix.WEXITED 2 -> Alcotest.fail "child acquired lock"
              | Unix.WEXITED code ->
                  Alcotest.fail
                    (Printf.sprintf "child exited %d" code)
              | _ -> Alcotest.fail "child did not exit cleanly"));
      match Paths.try_acquire_db_lock () with
      | Error message -> Alcotest.fail message
      | Ok fd -> release_db_lock fd;
      let closed_path = Filename.concat state "closed-lock" in
      let closed_fd = Unix.openfile closed_path [ Unix.O_CREAT; Unix.O_RDWR ] 0o600 in
      Unix.close closed_fd;
      (match Paths.release_db_lock closed_fd with
      | Error _ -> ()
      | Ok () -> Alcotest.fail "releasing a closed lock descriptor succeeded")

let test_vault_disjoint_symlink_indexed () =
  let vault = temp_dir "nema-vault-symlink" in
  let external_dir = temp_dir "nema-external-md" in
  write_file (Filename.concat vault "root.md") "# Root\n\nroot token\n";
  write_file (Filename.concat external_dir "linked.md") "# Linked\n\nlinked token\n";
  Unix.symlink external_dir (Filename.concat vault "ext");
  let v = Vault.make vault in
  match vault_walk v with
  | Error e -> Alcotest.fail (Vault.show_error e)
  | Ok (files, diagnostics) ->
      Alcotest.(check int) "no diagnostics" 0 (List.length diagnostics);
      let paths = List.map (fun f -> f.Vault.vault_path) files |> List.sort String.compare in
      Alcotest.(check (list string))
        "paths" [ "ext/linked.md"; "root.md" ] paths

let test_vault_file_symlink_excluded () =
  let vault = temp_dir "nema-vault-file-symlink" in
  let outside = Filename.temp_file "nema-ext-md" ".md" in
  write_file outside "# External\n\nx\n";
  write_file (Filename.concat vault "ok.md") "# Ok\n\nok\n";
  Unix.symlink outside (Filename.concat vault "alias.md");
  let v = Vault.make vault in
  (match vault_walk v with
  | Error e -> Alcotest.fail (Vault.show_error e)
  | Ok (files, diagnostics) ->
      let paths = List.map (fun f -> f.Vault.vault_path) files in
      Alcotest.(check (list string)) "only real file" [ "ok.md" ] paths;
      (match diagnostics with
      | [ Vault.Symlink_excluded { path = "alias.md"; reason } ] ->
          Alcotest.(check bool)
            "file symlink reason" true
            (String.length reason > 0)
      | _ -> Alcotest.fail "expected one file-symlink diagnostic"));
  match vault_read_file v ~vault_path:"alias.md" with
  | Error (Vault.Symlink_excluded { path = "alias.md"; _ }) -> ()
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok _ -> Alcotest.fail "direct vault read followed a file symlink"

let test_vault_internal_symlink_excluded () =
  let vault = temp_dir "nema-vault-internal-symlink" in
  Unix.mkdir (Filename.concat vault "notes") 0o755;
  write_file (Filename.concat vault "notes/a.md") "# A\n\na\n";
  Unix.symlink (Filename.concat vault "notes") (Filename.concat vault "dup");
  let v = Vault.make vault in
  match vault_walk v with
  | Error e -> Alcotest.fail (Vault.show_error e)
  | Ok (files, diagnostics) ->
      let paths = List.map (fun f -> f.Vault.vault_path) files in
      Alcotest.(check (list string)) "only original" [ "notes/a.md" ] paths;
      (match diagnostics with
      | [ Vault.Symlink_excluded { path = "dup"; _ } ] -> ()
      | _ -> Alcotest.fail "expected internal symlink excluded")

let test_vault_directory_callback_uses_index_topology () =
  let vault = temp_dir "nema-vault-directory-callback" in
  let external_dir = temp_dir "nema-vault-directory-external" in
  Unix.mkdir (Filename.concat vault "notes") 0o755;
  Unix.symlink (Filename.concat vault "notes") (Filename.concat vault "dup");
  Unix.symlink external_dir (Filename.concat vault "ext");
  let directories = ref [] in
  match
    Vault.walk_with_directories (Vault.make vault)
      ~on_directory:(fun ~vault_path ~absolute_path:_ ~real_path:_ ->
        directories := vault_path :: !directories;
        true)
  with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok (_, _) ->
      Alcotest.(check (list string))
        "callback sees exactly indexed directory topology"
        [ ""; "ext"; "notes" ]
        (List.sort String.compare !directories)

let test_property_exists_filter () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "has.md" "---\npriority: 1\n---\n# Has\n\nunique_exists_token\n";
      upsert "no.md" "# No\n\nunique_exists_token\n";
      let filter =
        match
          Filter.parse
            (Some
               (Output.Json.Object
                  [
                    ( "property",
                      Output.Json.Object
                        [
                          ("origin", Output.Json.String "frontmatter");
                          ("path", Output.Json.String "/priority");
                          ("op", Output.Json.String "exists");
                        ] );
                  ]))
        with
        | Ok f -> f
        | Error e -> Alcotest.fail e
      in
      match
        search conn ~mode:Search.Bm25 ~query:"unique_exists_token" ~top:10
          ~filter ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:2 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "only has.md" "has.md" h.Search.document_path)
            hits)

let test_empty_bm25_query () =
  with_db (fun conn _embedding ->
      match
        search conn ~mode:Search.Bm25 ~query:"" ~top:5 ~filter:None
          ~query_vec:None ~embedding_ready:false ~embedding_compatible:true
          ~provider_available:false ~covered:0 ~total:0 ~worker_state:"idle"
          ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [] -> ()
      | Ok _ -> Alcotest.fail "expected empty results for empty query")

let test_vault_unavailable_health () =
  let vault = temp_dir "nema-vault-unavail" in
  let state = temp_dir "nema-state-unavail" in
  let config_home = temp_dir "nema-config-unavail" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  write_file (Filename.concat vault "a.md") "# A\n\nx\n";
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      match
        Db.open_fresh ~path:(Paths.database_path ()) ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn ->
          Fun.protect
            ~finally:(fun () -> Db.close_connection conn)
            (fun () ->
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible:true
                  ~instance_id:"unavail" ~base_url:"http://127.0.0.1:0" ()
              in
              (* Remove vault directory so enumeration fails. *)
              let rec rm p =
                match Unix.lstat p with
                | exception _ -> ()
                | { st_kind = S_DIR; _ } ->
                    Sys.readdir p
                    |> Array.iter (fun n -> rm (Filename.concat p n));
                    (try Unix.rmdir p with _ -> ())
                | _ -> (try Unix.unlink p with _ -> ())
              in
              rm vault;
              (match Service.startup_reconcile service with
              | Ok () -> ()
              | Error _ -> ());
              match Service.health service with
              | Error message -> Alcotest.fail message
              | Ok h ->
                  Alcotest.(check bool)
                    "not ready" false h.Health.ready;
                  Alcotest.(check string)
                    "corpus unavailable" "unavailable" (Health.corpus_status_to_string h.Health.corpus_status)))

let test_vault_unavailable_blocks_queries () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nvault_unavailable_gate\n") ]
    (fun service vault ->
      Unix.unlink (Filename.concat vault "a.md");
      Unix.rmdir vault;
      let job =
        match Service.accept_sync service with
        | Ok job -> job
        | Error error -> Alcotest.fail error.Error.message
      in
      Service.run_maintenance_once service;
      (match Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job) with
      | Ok _ -> ()
      | Error error -> Alcotest.fail error.Error.message);
      let health =
        match Service.health service with
        | Ok health -> health
        | Error message -> Alcotest.fail message
      in
      Alcotest.(check bool) "health not ready" false health.Health.ready;
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:{|{"query":"vault_unavailable_gate"}|} ()
      in
      Alcotest.(check int) "query unavailable" 503 status;
      match parse_json_body body with
      | Output.Json.Object [ ("error", Output.Json.Object fields) ] ->
          Alcotest.(check bool)
            "service_unavailable" true
            (List.assoc_opt "code" fields
            = Some (Output.Json.String "service_unavailable"))
      | _ -> Alcotest.fail "expected common error envelope")

let test_dataview_field_remains_uninterpreted_text () =
  with_db (fun conn embedding ->
      let source =
        "# Inline\n\nstatus:: open\n\nunique_inline_prop_token body.\n"
      in
      let doc =
        match
          Project.of_source ~path:"in.md" ~source ~embedding_config:embedding
        with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> doc
      in
      Alcotest.(check bool)
        "no plugin property" false
        (List.exists (fun (p : Property.t) -> p.origin = "inline") doc.properties);
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match
        search conn ~mode:Search.Bm25 ~query:"unique_inline_prop_token"
          ~top:10 ~filter:None ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok hits ->
          Alcotest.(check bool) "has hit" true (hits <> []);
          List.iter
            (fun h ->
              Alcotest.(check string) "source text indexed" "in.md"
                h.Search.document_path)
            hits)

let test_search_hit_backlinks_and_fields () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target Title\n\nunique_hit_token content.\n";
      upsert "a.md" "# A\n\n[[target]]\n";
      upsert "b.md" "# B\n\n[[target]] and again [[target]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match
        search conn ~mode:Search.Bm25 ~query:"unique_hit_token" ~top:5
          ~filter:None ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0
          ~total:1 ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [] -> Alcotest.fail "expected hit"
      | Ok (hit :: _) ->
          Alcotest.(check string) "path" "target.md" hit.document_path;
          Alcotest.(check string) "title" "Target Title" hit.document_title;
          Alcotest.(check bool) "not stale" false hit.stale;
          Alcotest.(check bool)
            "has search_chunk_id" true (hit.search_chunk_id <> "");
          Alcotest.(check bool) "has section_id" true (hit.section_id <> "");
          Alcotest.(check bool) "has score" true (Option.is_some hit.score);
          Alcotest.(check bool)
            "has backlinks" true (List.length hit.backlinks >= 2);
          (* b has more refs than a, so b should sort first by ref count. *)
          (match hit.backlinks with
          | (path0, _) :: _ ->
              Alcotest.(check string) "backlink order" "b.md" path0
          | [] -> Alcotest.fail "no backlinks");
          let json = Search.hit_to_json hit in
          match json with
          | Output.Json.Object fields ->
              List.iter
                (fun key ->
                  Alcotest.(check bool)
                    ("field " ^ key) true
                    (List.mem_assoc key fields))
                [
                  "search_chunk_id";
                  "section_id";
                  "document_path";
                  "document_title";
                  "stale";
                  "heading";
                  "heading_breadcrumb";
                  "byte_start";
                  "byte_end";
                  "text";
                  "backlinks";
                  "score";
                ]
          | _ -> Alcotest.fail "hit json")

let test_vault_skips_obsidian_dir () =
  with_ready_service
    ~vault_contents:
      [
        ("visible.md", "# Visible\n\nunique_visible_token\n");
        ( ".obsidian/app.md",
          "# Hidden\n\nunique_hidden_obsidian_token\n" );
      ]
    (fun service _vault ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:"{\"query\":\"unique_visible_token\"}" ()
      in
      Alcotest.(check int) "visible searchable" 200 status;
      (match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | _ -> Alcotest.fail "expected visible hit");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:"{\"query\":\"unique_hidden_obsidian_token\"}" ()
      in
      Alcotest.(check int) "hidden search ok" 200 status;
      match parse_json_body body with
      | Output.Json.List [] -> ()
      | Output.Json.List _ -> Alcotest.fail ".obsidian content was indexed"
      | _ -> Alcotest.fail "search shape")

let test_parent_section_hierarchy () =
  with_db (fun conn embedding ->
      let source = "# Root\n\n## Child\n\nbody\n" in
      match
        Project.of_source ~path:"sec.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc ->
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let q =
            Db.Query.raw
              ~cypher:
                "MATCH (c:Section {heading: 'Child'})-[:ParentSection]->(p:Section)\n\
                 RETURN p.heading AS parent"
              ~decode:Db.Decode.(string "parent")
              ()
          in
          match Db.Connection.query conn q with
          | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
          | Ok [ parent ] -> Alcotest.(check string) "parent heading" "Root" parent
          | Ok [] -> Alcotest.fail "expected ParentSection edge"
          | Ok _ -> Alcotest.fail "unexpected rows")

let test_cypher_returns_document_node () =
  with_db (fun conn embedding ->
      let source = "---\ntitle: DocNode\n---\n# H\n\nbody\n" in
      match
        Project.of_source ~path:"dn.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match
            run_cypher
              (Cypher.query conn
                 ~cypher:
                   "MATCH (d:Document {path: 'dn.md'}) RETURN d AS doc LIMIT 1"
                 ~params:[])
          with
          | Error message -> Alcotest.fail message
          | Ok [] -> Alcotest.fail "expected document row"
          | Ok (row :: _) -> (
              match json_field "doc" row with
              | Some (Output.Json.Object fields) ->
                  Alcotest.(check bool)
                    "tagged node" true
                    (match List.assoc_opt "$type" fields with
                    | Some (Output.Json.String "node") -> true
                    | _ -> false);
                  Alcotest.(check bool)
                    "document table" true
                    (match List.assoc_opt "table" fields with
                    | Some (Output.Json.String "Document") -> true
                    | _ -> false);
                  (match List.assoc_opt "properties" fields with
                  | Some (Output.Json.Object props) ->
                      Alcotest.(check bool)
                        "path prop" true
                        (match List.assoc_opt "path" props with
                        | Some (Output.Json.String "dn.md") -> true
                        | _ -> false)
                  | _ -> Alcotest.fail "missing properties")
              | Some other ->
                  Alcotest.fail
                    ("expected node object, got " ^ Output.Json.to_string other)
              | None -> Alcotest.fail "missing doc")))

let test_note_show_null_frontmatter () =
  with_db (fun conn embedding ->
      let source = "# No FM\n\nplain body\n" in
      match
        Project.of_source ~path:"nofm.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match show_note conn ~ref:"nofm.md" with
          | Error e -> Alcotest.fail (Note.show_error e)
          | Ok record ->
              Alcotest.(check string) "path" "nofm.md" record.path;
              Alcotest.(check bool)
                "null frontmatter" true
                (record.frontmatter = Output.Json.Null);
              Alcotest.(check bool)
                "body has heading" true
                (let n = String.length "No FM" in
                 let rec loop i =
                   i + n <= String.length record.body
                   && (String.sub record.body i n = "No FM" || loop (i + 1))
                 in
                 loop 0)))

let test_note_show_rejects_corrupt_derived_rows () =
  with_db (fun conn embedding ->
      let source =
        "---\ntitle: Hello\ncount: 2\naliases: [Nick]\n---\nBody exactly.\n"
      in
      let doc =
        match
          Project.of_source ~path:"strict.md" ~source
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> doc
      in
      (match
         test_upsert_document conn ~embedding_config:embedding
           ~now:(Time_util.now_unix ()) doc
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      (match show_note conn ~ref:"strict.md" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record ->
          Alcotest.(check string) "exact body" "Body exactly.\n" record.body;
          Alcotest.(check bool)
            "parsed frontmatter" true
            (record.frontmatter
            = Output.Json.Object
                [
                  ("title", Output.Json.String "Hello");
                  ("count", Output.Json.Number "2");
                  ( "aliases",
                    Output.Json.List [ Output.Json.String "Nick" ] );
                ]));
      (match test_mark_stale conn ~path:"strict.md" with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      (match show_note conn ~ref:"strict.md" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record ->
          Alcotest.(check string)
            "stale retained body" "Body exactly.\n" record.body);
      (match
         Db.Connection.exec conn
           ~params:[ Db.Param.string "value" {|["Ghost"]|} ]
           "MATCH (:Document {path: 'strict.md'})-[:HasProperty]->(p:Property) WHERE p.path = '/aliases' SET p.value = $value"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      (match show_note conn ~ref:"Ghost" with
      | Error (Note.Api error) ->
          Alcotest.(check string)
            "derived alias ignored" "not_found"
            (Error.code_to_string error.code)
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok _ -> Alcotest.fail "derived alias overrode Markdown source");
      (match show_note conn ~ref:"Nick" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record ->
          Alcotest.(check string) "source alias retained" "strict.md" record.path);
      (match
         Db.Connection.exec conn
           ~params:
             [
               Db.Param.string "frontmatter"
                 {|{"title":"Different","count":2,"aliases":["Nick"]}|};
             ]
           "MATCH (d:Document {path: 'strict.md'}) SET d.frontmatter = $frontmatter"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      (match show_note conn ~ref:"strict.md" with
      | Error (Note.Invalid_data _) -> ()
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok _ -> Alcotest.fail "mismatched frontmatter was accepted");
      (match
         Db.Connection.exec conn
           ~params:[ Db.Param.string "frontmatter" "not-json" ]
           "MATCH (d:Document {path: 'strict.md'}) SET d.frontmatter = $frontmatter"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      (match show_note conn ~ref:"strict.md" with
      | Error (Note.Invalid_data _) -> ()
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok _ -> Alcotest.fail "invalid frontmatter JSON was accepted");
      (match
         Db.Connection.exec conn
           ~params:
             [
               Db.Param.string "frontmatter"
                 {|{"title":"Hello","count":2,"aliases":["Nick"]}|};
               Db.Param.string "source"
                 "---\ntitle: |\n  unsupported\n---\nbody\n";
             ]
           "MATCH (d:Document {path: 'strict.md'}) SET d.frontmatter = $frontmatter, d.source = $source"
       with
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
      | Ok () -> ());
      (match show_note conn ~ref:"strict.md" with
      | Error (Note.Invalid_data _) -> ()
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok _ -> Alcotest.fail "invalid persisted Markdown source was accepted");
      let vault = temp_dir "nema-note-vault" in
      let state = temp_dir "nema-note-state" in
      Unix.putenv "XDG_STATE_HOME" state;
      let config =
        make_config vault
      in
      let service =
        create_service ~config ~conn ~embedding_compatible:true
          ~instance_id:"note-corruption" ~base_url:"http://127.0.0.1:0" ()
      in
      Fun.protect
        ~finally:(fun () -> Service.close service)
        (fun () ->
          Service.resume_pending_rebuild service;
          let status, body =
            call_handler service ~method_:"POST" ~path:"/note/show"
              ~body:{|{"ref":"strict.md"}|} ()
          in
          Alcotest.(check int) "corrupt note HTTP status" 500 status;
          (match parse_json_body body with
          | Output.Json.Object [ ("error", Output.Json.Object error) ] ->
              Alcotest.(check bool)
                "internal error code" true
                (List.assoc_opt "code" error
                = Some (Output.Json.String "internal_error"))
          | _ -> Alcotest.fail "invalid corruption error envelope");
          let health_status, health_body =
            call_handler service ~method_:"GET" ~path:"/health" ()
          in
          Alcotest.(check int) "health status" 200 health_status;
          match parse_json_body health_body with
          | Output.Json.Object fields -> (
              match List.assoc_opt "corpus" fields with
              | Some (Output.Json.Object corpus) ->
                  Alcotest.(check bool)
                    "corpus degraded after corruption" true
                    (List.assoc_opt "status" corpus
                    = Some (Output.Json.String "degraded"))
              | _ -> Alcotest.fail "missing health corpus")
          | _ -> Alcotest.fail "invalid health response"))

let test_note_ref_does_not_guess_invalid_path_basename () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\nbody\n";
      (match show_note conn ~ref:"../target.md" with
      | Error (Note.Api error) ->
          Alcotest.(check string)
            "not found" "not_found" (Error.code_to_string error.code)
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok _ -> Alcotest.fail "invalid path resolved through basename fallback");
      upsert "nested.md"
        "---\naliases:\n  nested: Ghost\n---\n# Nested\n";
      (match show_note conn ~ref:"Ghost" with
      | Error (Note.Api error) ->
          Alcotest.(check string)
            "nested alias ignored" "not_found"
            (Error.code_to_string error.code)
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok _ -> Alcotest.fail "nested alias object was interpreted as an alias");
      upsert "alias.md"
        "---\naliases: [\"../Special\"]\n---\n# Alias\n";
      match show_note conn ~ref:"../Special" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record ->
          Alcotest.(check string) "exact arbitrary alias" "alias.md" record.path;
          (match
             Db.Connection.exec conn
               "CREATE (:Document {path: '/tmp/leak.md', title: 'Leak', source: '# Leak', frontmatter: 'null', content_hash: 'bad', state: 'current'})"
           with
          | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
          | Ok () -> ());
          (match show_note conn ~ref:"target.md" with
          | Error (Note.Invalid_data _) -> ()
          | Error error -> Alcotest.fail (Note.show_error error)
          | Ok _ -> Alcotest.fail "invalid persisted Document path was exposed"))

let test_corrupt_alias_json_rejected () =
  with_db (fun conn embedding ->
      let project path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Ok document -> document
        | Error error -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
      in
      let upsert document =
        test_upsert_document conn ~embedding_config:embedding
          ~now:(Time_util.now_unix ()) document
      in
      (match upsert (project "aliased.md" "---\naliases: [valid]\n---\n# A\n") with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error));
      (match
         Db.Connection.exec conn
           "MATCH (p:Property {document_path: 'aliased.md'}) WHERE p.path STARTS WITH '/aliases' SET p.value = 'not-json'"
       with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Eta_ladybug.show_error error));
      match test_resolve_all_references conn with
      | Error (Nema__Corpus_store.Corrupt_state message) ->
          Alcotest.(check bool)
            "identifies malformed aliases" true
            (String.starts_with ~prefix:"Document aliased.md" message)
      | Error
          (Nema__Corpus_store.Db_error
            { cause = Eta_ladybug.Invalid_value message; _ }) ->
          Alcotest.(check bool)
            "identifies malformed aliases" true
            (String.starts_with ~prefix:"Document aliased.md" message)
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> Alcotest.fail "malformed derived aliases were silently ignored")

let test_embedding_cache_reuse_on_reindex () =
  with_db (fun conn embedding ->
      let source = "# CacheReuse\n\nstable embedding text.\n" in
      match
        Project.of_source ~path:"cr.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match doc.search_chunks with
          | [] -> Alcotest.fail "expected chunk"
          | chunk :: _ -> (
              let vector = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items:[ (chunk.id, chunk.embedding_key, vector) ]
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              (* Re-upsert identical content: create_search_chunk should attach
                 cached vector without a provider call. *)
              (match
                 test_upsert_document conn ~embedding_config:embedding
                   ~now:(Time_util.now_unix () +. 1.) doc
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              let q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (c:SearchChunk {id: $id}) RETURN c.embedding IS NOT NULL AS has_vec"
                  ~params:[ Db.Param.string "id" chunk.id ]
                  ~decode:Db.Decode.(bool "has_vec")
                  ()
              in
              match Db.Connection.query conn q with
              | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
              | Ok [ true ] -> ()
              | Ok [ false ] -> Alcotest.fail "expected cached embedding restored"
              | Ok _ -> Alcotest.fail "unexpected has_vec rows")))

let test_embed_kind_resolution () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\nembedded body\n";
      upsert "source.md" "# Source\n\n![[target]]\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_links conn ~document_path:"source.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let has_embed =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match
                      ( List.assoc_opt "kind" fields,
                        List.assoc_opt "resolved" fields,
                        List.assoc_opt "target" fields )
                    with
                    | ( Some (Output.Json.String "embed"),
                        Some (Output.Json.Bool true),
                        Some (Output.Json.Object target) ) -> (
                        match List.assoc_opt "document_path" target with
                        | Some (Output.Json.String "target.md") -> true
                        | _ -> false)
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool) "embed resolved" true has_embed)

let test_embedding_cache_and_superseded_skip () =
  with_db (fun conn embedding ->
      let source = "# Cache\n\nembed me please.\n" in
      match
        Project.of_source ~path:"c.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match doc.search_chunks with
          | [] -> Alcotest.fail "expected chunk"
          | chunk :: _ -> (
              let vector = [ 0.1; 0.2; 0.3; 0.4; 0.5; 0.6; 0.7; 0.8 ] in
              (match
                 publish_embeddings conn ~embedding_config:embedding
                   ~items:[ (chunk.id, chunk.embedding_key, vector) ]
               with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              (* Cache row exists. *)
              let q =
                Db.Query.raw
                  ~cypher:
                    "MATCH (e:EmbeddingCache {key: $key}) RETURN count(e) AS n"
                  ~params:[ Db.Param.string "key" chunk.embedding_key ]
                  ~decode:Db.Decode.(int "n")
                  ()
              in
              (match Db.Connection.query conn q with
              | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
              | Ok [ n ] ->
                  Alcotest.(check bool) "cache row" true (n > 0L)
              | Ok _ -> Alcotest.fail "cache count");
              (* Superseded key is skipped without error. *)
              match
                publish_embeddings conn ~embedding_config:embedding
                  ~items:[ (chunk.id, "stale-key", vector) ]
              with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ())))

let test_set_oriented_embedding_batch_preserves_search_indexes () =
  with_db (fun conn embedding ->
      let project path title =
        match
          Project.of_source ~path
            ~source:("# " ^ title ^ "\n\nset_oriented_batch_token\n")
            ~embedding_config:embedding
        with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document -> document
      in
      let first = project "batch-a.md" "Batch A" in
      let second = project "batch-b.md" "Batch B" in
      List.iter
        (fun document ->
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) document
          with
          | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
          | Ok () -> ())
        [ first; second ];
      let vector = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
      let items =
        List.concat_map
          (fun document ->
            List.map
              (fun chunk -> (chunk.Project.id, chunk.embedding_key, vector))
              document.Project.search_chunks)
          [ first; second ]
      in
      (match publish_embeddings conn ~embedding_config:embedding ~items with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      (match Nema__Corpus_store.embedding_coverage conn with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok (covered, total) ->
          Alcotest.(check int) "all batch vectors attached" total covered;
          Alcotest.(check int) "expected batch chunks" (List.length items) total);
      match
        search conn ~mode:Search.Bm25 ~query:"set_oriented_batch_token" ~top:10
          ~filter:None ~query_vec:None ~embedding_ready:true
          ~embedding_compatible:true ~provider_available:true
          ~covered:(List.length items) ~total:(List.length items)
          ~worker_state:"idle" ~next_batch_at:None
      with
      | Error error -> Alcotest.fail (Search.show_error error)
      | Ok hits ->
          let paths =
            hits
            |> List.map (fun hit -> hit.Search.document_path)
            |> List.sort_uniq String.compare
          in
          Alcotest.(check (list string))
            "FTS survives set-oriented vector attachment"
            [ "batch-a.md"; "batch-b.md" ] paths)

let test_nested_tag_hierarchy () =
  with_db (fun conn embedding ->
      let source = "# Tags\n\n#parent/child and more.\n" in
      match
        Project.of_source ~path:"tags.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc ->
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let q =
            Db.Query.raw
              ~cypher:
                "MATCH (c:Tag {key: 'parent/child'})-[:ParentTag]->(p:Tag)\n\
                 RETURN p.key AS parent"
              ~decode:Db.Decode.(string "parent")
              ()
          in
          match Db.Connection.query conn q with
          | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
          | Ok [ parent ] ->
              Alcotest.(check string) "parent key" "parent" parent
          | Ok [] -> Alcotest.fail "expected ParentTag edge"
          | Ok _ -> Alcotest.fail "unexpected parent rows")

let test_tag_casefold_and_tagged_query () =
  with_db (fun conn embedding ->
      let source = "# Case\n\n#ProjectAlpha and #Straße body.\n" in
      match
        Project.of_source ~path:"case.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc ->
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          (* Case-insensitive tag lookup via Graph_query.tagged. *)
          match graph_tagged conn ~tag:"projectalpha" with
          | Error e -> Alcotest.fail (Graph_query.show_error e)
          | Ok rows ->
              let has =
                List.exists
                  (function
                    | Output.Json.Object fields -> (
                        match List.assoc_opt "document_path" fields with
                        | Some (Output.Json.String "case.md") -> true
                        | _ -> false)
                    | _ -> false)
                  rows
              in
              Alcotest.(check bool) "tagged casefold" true has;
              (match graph_tagged conn ~tag:"STRASSE" with
              | Error e -> Alcotest.fail (Graph_query.show_error e)
              | Ok rows ->
                  Alcotest.(check bool)
                    "full unicode casefold" true
                    (List.exists
                       (function
                         | Output.Json.Object fields -> (
                             match List.assoc_opt "document_path" fields with
                             | Some (Output.Json.String "case.md") -> true
                             | _ -> false)
                         | _ -> false)
                       rows)))

let test_tag_display_recomputed_deterministically () =
  with_db (fun conn embedding ->
      let catalog = Nema__Tag_catalog.empty () in
      let reconcile affected =
        match
          test_reconcile_tag_displays conn
            (Nema__Tag_catalog.displays catalog affected)
        with
        | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
        | Ok () -> ()
      in
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
            | Ok () ->
                Nema__Tag_catalog.replace catalog ~path doc.tags |> reconcile)
      in
      let display key =
        let q =
          Db.Query.raw
            ~cypher:
              "MATCH (t:Tag {key: $key}) RETURN t.display AS display"
            ~params:[ Db.Param.string "key" key ]
            ~decode:Db.Decode.(string "display") ()
        in
        match Db.Connection.query conn q with
        | Error error -> Alcotest.fail (Eta_ladybug.show_error error)
        | Ok [ value ] -> value
        | Ok _ -> Alcotest.fail ("missing unique tag " ^ key)
      in
      upsert "b.md" "# B\n\n#MiXeD\n";
      upsert "a.md" "# A\n\n#mixed/more\n";
      Alcotest.(check string)
        "earliest path wins" "mixed" (display "mixed");
      upsert "a.md" "# A\n\nno tag\n";
      Alcotest.(check string)
        "removed supplier recomputed" "MiXeD" (display "mixed");
      upsert "a.md" "# A\n\n#MIXED/MORE\n";
      Alcotest.(check string)
        "earlier supplier restored" "MIXED" (display "mixed");
      let affected = Nema__Tag_catalog.remove catalog ~path:"a.md" in
      (match test_delete_document conn ~path:"a.md" with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      reconcile affected;
      Alcotest.(check string)
        "deleted supplier recomputed" "MiXeD" (display "mixed");
      upsert "c.md" "# C\n\n#FirstCase then #firstcase\n";
      Alcotest.(check string)
        "first source occurrence wins" "FirstCase" (display "firstcase");
      upsert "d.md"
        "---\ntags: [FrontCase]\n---\n# D\n\n#frontcase\n";
      Alcotest.(check string)
        "frontmatter precedes body" "FrontCase" (display "frontcase"))

let test_watch_delete_recomputes_tag_display () =
  with_ready_service
    ~vault_contents:
      [
        ("a.md", "# A\n\n#mixed/more\n");
        ("b.md", "# B\n\n#MiXeD\n");
      ]
    (fun service vault ->
      let display () =
        let body =
          {|{"query":"MATCH (t:Tag {key: $key}) RETURN t.display AS display","params":{"key":"mixed"}}|}
        in
        let status, response =
          call_handler service ~method_:"POST" ~path:"/cypher" ~body ()
        in
        Alcotest.(check int) "cypher status" 200 status;
        match parse_json_body response with
        | Output.Json.List
            [ Output.Json.Object [ ("display", Output.Json.String value) ] ] ->
            value
        | json ->
            Alcotest.fail
              ("unexpected tag display response: " ^ Output.Json.to_string json)
      in
      Alcotest.(check string) "startup winner" "mixed" (display ());
      Unix.unlink (Filename.concat vault "a.md");
      Service.observe_watch_event service
        { Watcher.vault_path = Some "a.md"; kind = Watcher.Deleted };
      Unix.sleepf 0.55;
      Service.run_maintenance_once service;
      (* The armed watcher may deliver the same delete on the first tick and
         restart the coalescing quiet period. *)
      Unix.sleepf 0.55;
      Service.run_maintenance_once service;
      Alcotest.(check string) "watch delete winner" "MiXeD" (display ()))

let test_opaque_mermaid_indexed () =
  with_db (fun conn embedding ->
      let source =
        "# Diagram\n\n```mermaid\nflowchart LR\n  A-->B\n```\n"
      in
      match
        Project.of_source ~path:"dia.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc ->
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let q =
            Db.Query.raw
              ~cypher:"MATCH (d:Document {path: 'dia.md'}) RETURN d.source AS s"
              ~decode:Db.Decode.(string "s")
              ()
          in
          match Db.Connection.query conn q with
          | Error e -> Alcotest.fail (Eta_ladybug.show_error e)
          | Ok [] -> Alcotest.fail "missing document"
          | Ok (source :: _) ->
              Alcotest.(check bool)
                "mermaid source retained" true
                (let n = String.length "flowchart" in
                 let rec loop i =
                   i + n <= String.length source
                   && (String.sub source i n = "flowchart" || loop (i + 1))
                 in
                 loop 0);
              ignore doc.Project.opaque)

let test_heading_fragment_resolution () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "target.md" "# Target\n\n## Section One\n\nbody\n";
      upsert "A#B.md" "# Hash target\n";
      upsert "source.md"
        "# Source\n\n## Local\n\nSee [[target#Section One]], [[#Local]], and [[A\\#B.md]].\n";
      (match test_resolve_all_references conn with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      match graph_links conn ~document_path:"source.md" with
      | Error e -> Alcotest.fail (Graph_query.show_error e)
      | Ok rows ->
          let resolved_section =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "target" fields with
                    | Some (Output.Json.Object target) -> (
                        match
                          ( List.assoc_opt "document_path" target,
                            List.assoc_opt "section_id" target )
                        with
                        | ( Some (Output.Json.String "target.md"),
                            Some (Output.Json.String sid) ) ->
                            sid <> ""
                        | _ -> false)
                    | _ -> false)
                | _ -> false)
              rows
          in
          let resolved_local_section =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "target" fields with
                    | Some (Output.Json.Object target) ->
                        List.assoc_opt "document_path" target
                        = Some (Output.Json.String "source.md")
                        && List.mem_assoc "section_id" target
                    | _ -> false)
                | _ -> false)
              rows
          in
          let resolved_hash_filename =
            List.exists
              (function
                | Output.Json.Object fields -> (
                    match List.assoc_opt "target" fields with
                    | Some (Output.Json.Object target) ->
                        List.assoc_opt "document_path" target
                        = Some (Output.Json.String "A#B.md")
                    | _ -> false)
                | _ -> false)
              rows
          in
          Alcotest.(check bool)
            "heading resolves to section" true resolved_section;
          Alcotest.(check bool)
            "same-note heading resolves" true resolved_local_section;
          Alcotest.(check bool)
            "escaped hash filename resolves" true resolved_hash_filename)

let test_freshness_current_excludes_stale () =
  with_db (fun conn embedding ->
      let source = "# Fresh\n\nunique_fresh_token body.\n" in
      match
        Project.of_source ~path:"fresh.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          (match test_mark_stale conn ~path:"fresh.md" with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let filter =
            match
              Filter.parse
                (Some
                   (Output.Json.Object
                      [ ("freshness", Output.Json.String "current") ]))
            with
            | Ok f -> f
            | Error e -> Alcotest.fail e
          in
          match
            search conn ~mode:Search.Bm25 ~query:"unique_fresh_token"
              ~top:5 ~filter ~query_vec:None ~embedding_ready:false
              ~embedding_compatible:true ~provider_available:false ~covered:0
              ~total:1 ~worker_state:"idle" ~next_batch_at:None
          with
          | Error e -> Alcotest.fail (Search.show_error e)
          | Ok [] -> ()
          | Ok _ -> Alcotest.fail "expected no current hits for stale doc"))

let test_note_ambiguous_reference () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
        | Ok doc -> (
            match
              test_upsert_document conn ~embedding_config:embedding
                ~now:(Time_util.now_unix ()) doc
            with
            | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
            | Ok () -> ())
      in
      upsert "a/note.md" "# Note\n\none\n";
      upsert "b/note.md" "# Note\n\ntwo\n";
      match show_note conn ~ref:"note" with
      | Error (Note.Api err) ->
          Alcotest.(check string)
            "ambiguous" "ambiguous_reference"
            (Error.code_to_string err.code)
      | Error e -> Alcotest.fail (Note.show_error e)
      | Ok record ->
          Alcotest.fail ("expected ambiguous, got " ^ record.path))

let test_property_filter_search () =
  with_db (fun conn embedding ->
      let source =
        "---\nstatus: open\n---\n# Prop Note\n\nunique_prop_token body.\n"
      in
      match
        Project.of_source ~path:"prop.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          let other =
            "---\nstatus: closed\n---\n# Other\n\nunique_prop_token other.\n"
          in
          (match
             Project.of_source ~path:"other.md" ~source:other
               ~embedding_config:embedding
           with
          | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
          | Ok doc -> (
              match
                test_upsert_document conn ~embedding_config:embedding
                  ~now:(Time_util.now_unix ()) doc
              with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ()));
          let filter =
            match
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
            with
            | Ok f -> f
            | Error e -> Alcotest.fail e
          in
          match
            search conn ~mode:Search.Bm25 ~query:"unique_prop_token"
              ~top:10 ~filter ~query_vec:None ~embedding_ready:false
              ~embedding_compatible:true ~provider_available:false ~covered:0
              ~total:2 ~worker_state:"idle" ~next_batch_at:None
          with
          | Error e -> Alcotest.fail (Search.show_error e)
          | Ok hits ->
              Alcotest.(check bool) "has hit" true (hits <> []);
              List.iter
                (fun h ->
                  Alcotest.(check string)
                    "only open status" "prop.md" h.Search.document_path)
                hits))

let test_unknown_job_status_404 () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\njob404\n") ]
    (fun service _vault_path ->
      let status, body =
        call_handler service ~method_:"GET" ~path:"/sync/does-not-exist" ()
      in
      Alcotest.(check int) "sync unknown" 404 status;
      (match parse_json_body body with
      | Output.Json.Object fields ->
          let code =
            match List.assoc_opt "error" fields with
            | Some (Output.Json.Object err) -> List.assoc_opt "code" err
            | _ -> List.assoc_opt "code" fields
          in
          Alcotest.(check bool)
            "not_found" true
            (match code with
            | Some (Output.Json.String "not_found") -> true
            | _ -> false)
      | _ -> Alcotest.fail "error envelope");
      let status, _ =
        call_handler service ~method_:"GET" ~path:"/rebuild/missing-id" ()
      in
      Alcotest.(check int) "rebuild unknown" 404 status)

let test_http_vsearch_incomplete_details () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nvsearch_incomplete_token\n") ]
    (fun service _vault_path ->
      (* Without OPENROUTER_API_KEY, provider_unavailable precedes incomplete
         (srch-bxaz) but must still carry coverage counts (srch-jndl). *)
      let status, body =
        call_handler service ~method_:"POST" ~path:"/vsearch"
          ~body:"{\"query\":\"vsearch_incomplete_token\"}" ()
      in
      Alcotest.(check int) "vsearch provider http" 503 status;
      match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "error" fields with
          | Some (Output.Json.Object err) ->
              Alcotest.(check bool)
                "embedding_provider_unavailable" true
                (match List.assoc_opt "code" err with
                | Some (Output.Json.String "embedding_provider_unavailable") ->
                    true
                | _ -> false);
              (match List.assoc_opt "details" err with
              | Some (Output.Json.Object details) ->
                  Alcotest.(check bool)
                    "has covered_chunks" true
                    (match List.assoc_opt "covered_chunks" details with
                    | Some (Output.Json.Int _) -> true
                    | _ -> false);
                  Alcotest.(check bool)
                    "has total_chunks" true
                    (match List.assoc_opt "total_chunks" details with
                    | Some (Output.Json.Int n) -> n > 0
                    | _ -> false)
              | _ -> Alcotest.fail "missing details")
          | _ -> Alcotest.fail "missing error object")
      | _ -> Alcotest.fail "envelope")

let test_service_unavailable_when_not_ready () =
  with_ready_service ~startup:false
    ~vault_contents:[ ("a.md", "# A\n\nready_gate\n") ]
    (fun service _vault_path ->
      let status, body =
        call_handler service ~method_:"GET" ~path:"/health" ()
      in
      Alcotest.(check int) "health while not ready" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields ->
          Alcotest.(check bool)
            "ready false" true
            (match List.assoc_opt "ready" fields with
            | Some (Output.Json.Bool false) -> true
            | _ -> false)
      | _ -> Alcotest.fail "health object");
      List.iter
        (fun invalid_body ->
          let status, body =
            call_handler service ~method_:"POST" ~path:"/search"
              ~body:invalid_body ()
          in
          Alcotest.(check int)
            "invalid request precedes state" 400 status;
          match parse_json_body body with
          | Output.Json.Object fields -> (
              match List.assoc_opt "error" fields with
              | Some (Output.Json.Object error) ->
                  Alcotest.(check bool)
                    "invalid_request" true
                    (List.assoc_opt "code" error
                    = Some (Output.Json.String "invalid_request"))
              | _ -> Alcotest.fail "missing error")
          | _ -> Alcotest.fail "expected error object")
        [
          "{";
          "{}";
          {|{"query":"ready_gate","top":0}|};
          Printf.sprintf {|{"query":"ready_gate","top":%d}|}
            ((max_int / 5) + 1);
        ];
      List.iter
        (fun (path, invalid_body) ->
          let status, body =
            call_handler service ~method_:"POST" ~path ~body:invalid_body ()
          in
          Alcotest.(check int)
            (path ^ " validates before state") 400 status;
          match parse_json_body body with
          | Output.Json.Object fields -> (
              match List.assoc_opt "error" fields with
              | Some (Output.Json.Object error) ->
                  Alcotest.(check bool)
                    (path ^ " invalid_request") true
                    (List.assoc_opt "code" error
                    = Some (Output.Json.String "invalid_request"))
              | _ -> Alcotest.fail "missing error")
          | _ -> Alcotest.fail "expected error object")
        [
          ("/note/show", "{}");
          ("/note/show", {|{"ref":"/tmp/a.md"}|});
          ("/cypher", {|{"query":"RETURN 1 AS n","params":[]}|});
          ("/graph/links", "{}");
          ("/graph/links", {|{"ref":"/tmp/a.md"}|});
          ("/graph/neighborhood", {|{"ref":"a.md","depth":0}|});
          ("/graph/tagged", "{}");
          ("/graph/tagged", {|{"tag":"#invalid"}|});
          ("/graph/tagged", {|{"tag":""}|});
          ("/graph/orphans", {|{"unexpected":true}|});
        ];
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:"{\"query\":\"ready_gate\"}" ()
      in
      Alcotest.(check int) "search unavailable" 503 status;
      match parse_json_body body with
      | Output.Json.Object fields ->
          let code =
            match List.assoc_opt "error" fields with
            | Some (Output.Json.Object err) -> List.assoc_opt "code" err
            | _ -> None
          in
          Alcotest.(check bool)
            "service_unavailable" true
            (match code with
            | Some (Output.Json.String "service_unavailable") -> true
            | _ -> false)
      | _ -> Alcotest.fail "error object")

let test_malformed_file_marks_stale_not_delete () =
  with_db (fun conn embedding ->
      let path = "broken.md" in
      let good = "# Good\n\nunique_malformed_token\n" in
      (match Project.of_source ~path ~source:good ~embedding_config:embedding with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ()));
      (match test_mark_stale conn ~path with
      | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
      | Ok () -> ());
      (* Prior content must remain searchable as stale evidence. *)
      match
        search conn ~mode:Search.Bm25 ~query:"unique_malformed_token"
          ~top:5 ~filter:None ~query_vec:None ~embedding_ready:false
          ~embedding_compatible:true ~provider_available:false ~covered:0 ~total:1
          ~worker_state:"idle" ~next_batch_at:None
      with
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok [] -> Alcotest.fail "expected retained stale content"
      | Ok (hit :: _) ->
          Alcotest.(check string) "path" path hit.document_path;
          Alcotest.(check bool) "stale" true hit.stale)

let test_stale_document_recovers_with_same_valid_hash () =
  let valid = "# Recovery\n\nsame_hash_recovery_token\n" in
  let malformed = "---\nvalue: &anchor 1\n---\n# Recovery\n" in
  with_ready_service ~vault_contents:[ ("recovery.md", valid) ]
    (fun service vault ->
      let path = Filename.concat vault "recovery.md" in
      let check_counts label ~current ~stale =
        match Service.health service with
        | Error message -> Alcotest.fail message
        | Ok health ->
            Alcotest.(check int)
              (label ^ " current") current health.current_documents;
            Alcotest.(check int)
              (label ^ " stale") stale health.stale_documents
      in
      let sync () =
        match Service.accept_sync service with
        | Error error -> Alcotest.fail error.Error.message
        | Ok job ->
            let rec await_terminal attempts =
              if attempts <= 0 then Alcotest.fail "Sync did not finish"
              else (
                Service.run_maintenance_once service;
                match
                  Service.job_status service ~kind:Service_state.Sync ~id:(Service_state.id job)
                with
                | Error error -> Alcotest.fail error.Error.message
                | Ok terminal
                  when Service_state.state terminal = Service_state.Completed
                       || Service_state.state terminal = Service_state.Failed ->
                    terminal
                | Ok _ ->
                    Unix.sleepf 0.55;
                    await_terminal (attempts - 1))
            in
            await_terminal 6
      in
      let watch_modified () =
        Service.observe_watch_event service
          { Watcher.vault_path = Some "recovery.md"; kind = Watcher.Modified };
        Unix.sleepf 0.55;
        Service.run_maintenance_once service;
        Unix.sleepf 0.55;
        Service.run_maintenance_once service
      in
      write_file path malformed;
      ignore (sync ());
      check_counts "full stale" ~current:0 ~stale:1;
      write_file path valid;
      let recovered = sync () in
      check_counts "full recovered" ~current:1 ~stale:0;
      (match Service_state.summary recovered with
      | Some (Service_state.Sync_summary summary) ->
          Alcotest.(check int)
            "recovery counted as update" 1 summary.documents_updated
      | _ -> Alcotest.fail "missing recovery Sync summary");
      write_file path malformed;
      watch_modified ();
      check_counts "watch stale" ~current:0 ~stale:1;
      write_file path valid;
      watch_modified ();
      check_counts "watch recovered" ~current:1 ~stale:0)

let test_two_chunks_per_document_cap () =
  with_db (fun conn embedding ->
      (* More than two sections in one document all match the same token. *)
      let source =
        "# Cap Doc\n\nunique_cap_token intro.\n\n## One\n\nunique_cap_token one.\n\n## Two\n\nunique_cap_token two.\n\n## Three\n\nunique_cap_token three.\n"
      in
      match
        Project.of_source ~path:"cap.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc ->
          Alcotest.(check bool)
            "at least three chunks" true
            (List.length doc.Project.search_chunks >= 3);
          (match
             test_upsert_document conn ~embedding_config:embedding
               ~now:(Time_util.now_unix ()) doc
           with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> ());
          match
            search conn ~mode:Search.Bm25 ~query:"unique_cap_token" ~top:20
              ~filter:None ~query_vec:None ~embedding_ready:false
              ~embedding_compatible:true ~provider_available:false ~covered:0
              ~total:(List.length doc.search_chunks) ~worker_state:"idle"
              ~next_batch_at:None
          with
          | Error e -> Alcotest.fail (Search.show_error e)
          | Ok hits ->
              let from_cap =
                List.filter (fun h -> h.Search.document_path = "cap.md") hits
              in
              Alcotest.(check bool) "has hits" true (from_cap <> []);
              Alcotest.(check int)
                "exactly two chunks per document" 2 (List.length from_cap))

let test_hybrid_fuses_before_cap_and_top () =
  with_db (fun conn embedding ->
      let upsert path source =
        match Project.of_source ~path ~source ~embedding_config:embedding with
        | Error error ->
            Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
        | Ok document ->
            (match
               test_upsert_document conn ~embedding_config:embedding
                 ~now:(Time_util.now_unix ()) document
             with
            | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
            | Ok () -> ());
            document
      in
      let dominant =
        upsert "dominant.md"
          "# Dominant\n\nunique_hybrid_cap_token intro.\n\n## One\n\nunique_hybrid_cap_token one.\n\n## Two\n\nunique_hybrid_cap_token two.\n"
      in
      let lexical =
        upsert "lexical.md"
          "# Lexical\n\nunique_hybrid_cap_token lexical remainder.\n"
      in
      let vector_only =
        upsert "vector.md"
          "# Vector\n\nvector-only remainder without the lexical query term.\n"
      in
      Alcotest.(check bool)
        "dominant has three chunks" true
        (List.length dominant.search_chunks >= 3);
      let exact = [ 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. ] in
      let close = [ 0.99; 0.1; 0.; 0.; 0.; 0.; 0.; 0. ] in
      let distant = [ 0.; 1.; 0.; 0.; 0.; 0.; 0.; 0. ] in
      let items_for document vector =
        List.map
          (fun chunk -> (chunk.Project.id, chunk.embedding_key, vector))
          document.Project.search_chunks
      in
      let items =
        items_for dominant exact @ items_for vector_only close
        @ items_for lexical distant
      in
      (match
         publish_embeddings conn ~embedding_config:embedding ~items
       with
      | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
      | Ok () -> ());
      let total = List.length items in
      match
        search conn ~mode:Search.Hybrid
          ~query:"unique_hybrid_cap_token" ~top:3 ~filter:None
          ~query_vec:(Some [| 1.; 0.; 0.; 0.; 0.; 0.; 0.; 0. |])
          ~embedding_ready:true ~embedding_compatible:true
          ~provider_available:true ~covered:total ~total ~worker_state:"idle"
          ~next_batch_at:None
      with
      | Error error -> Alcotest.fail (Search.show_error error)
      | Ok hits ->
          Alcotest.(check int) "top filled after cap" 3 (List.length hits);
          let dominant_count =
            List.fold_left
              (fun count hit ->
                if hit.Search.document_path = "dominant.md" then count + 1
                else count)
              0 hits
          in
          Alcotest.(check int) "dominant capped" 2 dominant_count;
          let third = List.nth hits 2 in
          Alcotest.(check string)
            "RRF lexical evidence beats vector-only evidence" "lexical.md"
            third.Search.document_path;
          (match third.score with
          | None -> Alcotest.fail "hybrid hit must have an RRF score"
          | Some score ->
              (* The lexical hit is rank 4 in raw BM25 and rank 8 in raw
                 vector order. These uncapped ranks prove fusion happened
                 before the per-Document cap. *)
              Alcotest.(check (float 1e-12))
                "RRF uses uncapped branch ranks"
                ((1. /. 64.) +. (1. /. 68.))
                score);
          Alcotest.(check bool)
            "vector-only evidence falls below top" false
            (List.exists
               (fun hit -> hit.Search.document_path = "vector.md")
               hits))

let test_sync_coalesce () =
  with_ready_service
    ~vault_contents:[ ("a.md", "# A\n\nsync_coalesce_token\n") ]
    (fun service _vault_path ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/sync" ~body:"{}" ()
      in
      Alcotest.(check int) "sync accepted" 202 status;
      let first_id =
        match parse_json_body body with
        | Output.Json.Object fields -> (
            match
              ( List.assoc_opt "kind" fields,
                List.assoc_opt "id" fields,
                List.assoc_opt "state" fields )
            with
            | ( Some (Output.Json.String "sync"),
                Some (Output.Json.String id),
                Some (Output.Json.String state) ) ->
                Alcotest.(check bool)
                  "accepted or running" true
                  (state = "accepted" || state = "running");
                id
            | _ -> Alcotest.fail "sync accept shape")
        | _ -> Alcotest.fail "sync accept not object"
      in
      let status, body =
        call_handler service ~method_:"POST" ~path:"/sync" ~body:"{}" ()
      in
      Alcotest.(check int) "sync coalesce status" 202 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "id" fields with
          | Some (Output.Json.String id) ->
              Alcotest.(check string) "coalesced sync id" first_id id
          | _ -> Alcotest.fail "missing coalesce id")
      | _ -> Alcotest.fail "coalesce body");
      let status, body =
        call_handler service ~method_:"GET" ~path:("/sync/" ^ first_id) ()
      in
      Alcotest.(check int) "sync status" 200 status;
      match parse_json_body body with
      | Output.Json.Object fields ->
          Alcotest.(check bool)
            "status id" true
            (match List.assoc_opt "id" fields with
            | Some (Output.Json.String id) -> id = first_id
            | _ -> false)
      | _ -> Alcotest.fail "status not object")

let test_stale_included_in_default_search () =
  with_db (fun conn embedding ->
      let source = "# Stale Note\n\nunique_stale_token lives here.\n" in
      match
        Project.of_source ~path:"stale.md" ~source ~embedding_config:embedding
      with
      | Error e -> Alcotest.fail (Format.asprintf "%a" Parse_error.pp e)
      | Ok doc -> (
          match
            test_upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
          | Ok () -> (
              (match test_mark_stale conn ~path:"stale.md" with
              | Error e -> Alcotest.fail (Nema__Corpus_store.show_error e)
              | Ok () -> ());
              match
                search conn ~mode:Search.Bm25 ~query:"unique_stale_token"
                  ~top:5 ~filter:None ~query_vec:None ~embedding_ready:false
                  ~embedding_compatible:true ~provider_available:false ~covered:0
                  ~total:1 ~worker_state:"idle" ~next_batch_at:None
              with
              | Error e -> Alcotest.fail (Search.show_error e)
              | Ok [] -> Alcotest.fail "expected stale document in default search"
              | Ok (hit :: _) ->
                  Alcotest.(check string) "path" "stale.md" hit.document_path;
                  Alcotest.(check bool) "stale flag" true hit.stale)))

let test_rebuild_required_health_check () =
  let vault = temp_dir "nema-vault-hc" in
  let state = temp_dir "nema-state-hc" in
  let config_home = temp_dir "nema-config-hc" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  write_file (Filename.concat vault "a.md") "# A\n\nhealth_schema\n";
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      let db_path = Paths.database_path () in
      (match Db.open_fresh ~path:db_path ~embedding_config:embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn -> Db.close_connection conn);
      match Db.open_existing ~path:db_path ~embedding_config:embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok { conn; embedding_compatible; rebuild_required = _ } ->
          Fun.protect
            ~finally:(fun () -> Db.close_connection conn)
            (fun () ->
              let rebuild_required =
                Some "database does not satisfy the fixed physical schema"
              in
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible
                  ?rebuild_required ~instance_id:"hc-instance"
                  ~base_url:"http://127.0.0.1:0" ()
              in
                      match Service.health service with
              | Error message -> Alcotest.fail message
              | Ok h ->
                  Alcotest.(check bool) "not ready" false h.Health.ready;
                  let has_schema =
                    List.exists
                      (function
                        | Output.Json.Object fields -> (
                            match List.assoc_opt "id" fields with
                            | Some (Output.Json.String "schema") -> true
                            | _ -> false)
                        | _ -> false)
                      h.checks
                  in
                  Alcotest.(check bool) "schema check present" true has_schema))

let test_partial_schema_health_is_always_available () =
  let cases =
    [
      ("Meta", [ "DROP TABLE Meta" ]);
      ( "Document",
        [
          "DROP TABLE HasSection";
          "DROP TABLE HasBlock";
          "DROP TABLE HasProperty";
          "DROP TABLE HasReference";
          "DROP TABLE HasOpaqueContent";
          "DROP TABLE Tagged";
          "DROP TABLE ResolvesToDocument";
          "DROP TABLE Document";
        ] );
      ( "SearchChunk",
        [
          "CALL DROP_FTS_INDEX('SearchChunk', 'fts_search_chunk_text')";
          "CALL DROP_VECTOR_INDEX('SearchChunk', 'hnsw_search_chunk_embedding')";
          "DROP TABLE HasSearchChunk";
          "DROP TABLE SearchChunk";
        ] );
    ]
  in
  List.iter
    (fun (label, statements) ->
      let vault = temp_dir ("nema-health-partial-" ^ label) in
      let state = temp_dir ("nema-health-partial-state-" ^ label) in
      Unix.putenv "XDG_STATE_HOME" state;
      let cfg =
        make_config vault
      in
      let embedding = Embedding_config.of_config cfg in
      match Paths.ensure_state_dir () with
      | Error message -> Alcotest.fail message
      | Ok () -> (
          match
            Db.open_fresh ~path:(Paths.database_path ())
              ~embedding_config:embedding
          with
          | Error error -> Alcotest.fail (Db.show_error error)
          | Ok conn ->
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible:true
                  ~instance_id:("partial-" ^ label)
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Fun.protect
                ~finally:(fun () ->
                  Service.close service;
                  Db.close_connection conn)
                (fun () ->
                  Service.resume_pending_rebuild service;
                  let baseline =
                    match Service.health service with
                    | Error message -> Alcotest.fail message
                    | Ok health -> health
                  in
                  List.iter
                    (fun statement ->
                      match Db.Connection.exec conn statement with
                      | Ok () -> ()
                      | Error error ->
                          Alcotest.fail
                            (label ^ ": " ^ Eta_ladybug.show_error error))
                    statements;
                  let status, body =
                    call_handler service ~method_:"GET" ~path:"/health" ()
                  in
                  Alcotest.(check int) (label ^ " health status") 200 status;
                  let json = parse_json_body body in
                  (match Response_contract.validate ~path:"/health" ~status json with
                  | Ok () -> ()
                  | Error message -> Alcotest.fail (label ^ ": " ^ message));
                  match json with
                  | Output.Json.Object fields ->
                      Alcotest.(check bool)
                        (label ^ " not ready") true
                        (List.assoc_opt "ready" fields
                        = Some (Output.Json.Bool false));
                      (match List.assoc_opt "corpus" fields with
                      | Some (Output.Json.Object corpus) ->
                          Alcotest.(check bool)
                            (label ^ " corpus unavailable") true
                            (List.assoc_opt "status" corpus
                            = Some (Output.Json.String "unavailable"));
                          Alcotest.(check bool)
                            (label ^ " preserves generation") true
                            (List.assoc_opt "generation" corpus
                            = Some
                                (Output.Json.Int
                                   (Int64.to_int baseline.Health.generation)))
                      | _ -> Alcotest.fail (label ^ ": missing corpus"));
                      (match List.assoc_opt "checks" fields with
                      | Some (Output.Json.List checks) ->
                          Alcotest.(check bool)
                            (label ^ " schema check") true
                            (List.exists
                               (function
                                 | Output.Json.Object check ->
                                     List.assoc_opt "id" check
                                     = Some (Output.Json.String "schema")
                                 | _ -> false)
                               checks)
                      | _ -> Alcotest.fail (label ^ ": missing checks"))
                  | _ -> Alcotest.fail (label ^ ": health must be an object"))))
    cases

let test_partial_schema_startup_health_observes_available_facts () =
  let vault = temp_dir "nema-health-partial-startup-vault" in
  let state = temp_dir "nema-health-partial-startup-state" in
  Unix.putenv "XDG_STATE_HOME" state;
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () ->
      let db_path = Paths.database_path () in
      let expected_generation =
        match Db.open_fresh ~path:db_path ~embedding_config:embedding with
        | Error error -> Alcotest.fail (Db.show_error error)
        | Ok conn ->
            let doc =
              match
                Project.of_source ~path:"intact.md"
                  ~source:"# Intact\n\npartial_startup_facts\n"
                  ~embedding_config:embedding
              with
              | Error error ->
                  Alcotest.fail (Format.asprintf "%a" Parse_error.pp error)
              | Ok doc -> doc
            in
            (match
               test_upsert_document conn ~embedding_config:embedding
                 ~now:(Time_util.now_unix ()) doc
             with
            | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
            | Ok () -> ());
            let generation =
              match Nema__Corpus_store.read_generation conn with
              | Error error -> Alcotest.fail (Nema__Corpus_store.show_error error)
              | Ok generation -> generation
            in
            List.iter
              (fun statement ->
                match Db.Connection.exec conn statement with
                | Ok () -> ()
                | Error error -> Alcotest.fail (Eta_ladybug.show_error error))
              [
                "CALL DROP_FTS_INDEX('SearchChunk', 'fts_search_chunk_text')";
                "CALL DROP_VECTOR_INDEX('SearchChunk', 'hnsw_search_chunk_embedding')";
                "DROP TABLE HasSearchChunk";
                "DROP TABLE SearchChunk";
              ];
            Db.close_connection conn;
            generation
      in
      match Db.open_existing ~path:db_path ~embedding_config:embedding with
      | Error error -> Alcotest.fail (Db.show_error error)
      | Ok { conn; embedding_compatible; rebuild_required = _ } ->
          Fun.protect
            ~finally:(fun () -> Db.close_connection conn)
            (fun () ->
              let rebuild_required =
                Some "database does not satisfy the fixed physical schema"
              in
              let service =
                create_service ~config:cfg ~conn ~embedding_compatible
                  ?rebuild_required ~instance_id:"partial-startup-facts"
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Fun.protect ~finally:(fun () -> Service.close service) (fun () ->
                  let status, body =
                    call_handler service ~method_:"GET" ~path:"/health" ()
                  in
                  Alcotest.(check int) "startup health status" 200 status;
                  match parse_json_body body with
                  | Output.Json.Object fields -> (
                      match List.assoc_opt "corpus" fields with
                      | Some (Output.Json.Object corpus) ->
                          Alcotest.(check bool)
                            "intact Meta generation observed" true
                            (List.assoc_opt "generation" corpus
                            = Some
                                (Output.Json.Int
                                   (Int64.to_int expected_generation)));
                          Alcotest.(check bool)
                            "intact Document count observed" true
                            (List.assoc_opt "current_documents" corpus
                            = Some (Output.Json.Int 1))
                      | _ -> Alcotest.fail "missing corpus health")
                  | _ -> Alcotest.fail "health response must be an object"))

let test_embedding_config_mismatch_health_check () =
  let vault = temp_dir "nema-vault-embedding-hc" in
  let state = temp_dir "nema-state-embedding-hc" in
  let config_home = temp_dir "nema-config-embedding-hc" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  let old_config =
    make_config ~model:"old-model" vault
  in
  let live_config = make_config ~model:"new-model" vault in
  let old_embedding = Embedding_config.of_config old_config in
  let live_embedding = Embedding_config.of_config live_config in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      let db_path = Paths.database_path () in
      (match Db.open_fresh ~path:db_path ~embedding_config:old_embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn -> Db.close_connection conn);
      match Db.open_existing ~path:db_path ~embedding_config:live_embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok { conn; embedding_compatible; rebuild_required } ->
          Fun.protect
            ~finally:(fun () -> Db.close_connection conn)
            (fun () ->
              Alcotest.(check bool)
                "embedding incompatible" false embedding_compatible;
              Alcotest.(check bool)
                "structural schema compatible" true
                (Option.is_none rebuild_required);
              let service =
                create_service ~config:live_config ~conn ~embedding_compatible
                  ?rebuild_required ~instance_id:"embedding-hc-instance"
                  ~base_url:"http://127.0.0.1:0" ()
              in
              Service.resume_pending_rebuild service;
              Service.process_embeddings_once service ~bypass_quiet:true;
              match Service.health service with
              | Error message -> Alcotest.fail message
              | Ok h ->
                  Alcotest.(check bool)
                    "structurally ready" true h.Health.ready;
                  Alcotest.(check string)
                    "embedding unavailable" "unavailable"
                    (Health.embedding_status_to_string h.Health.embedding_status);
                  Alcotest.(check bool)
                    "worker unavailable" true
                    (h.Health.worker_state = Health.Unavailable);
                  let has_embedding_config =
                    List.exists
                      (function
                        | Output.Json.Object fields ->
                            List.assoc_opt "id" fields
                            = Some (Output.Json.String "embedding_config")
                        | _ -> false)
                      h.checks
                  in
                  Alcotest.(check bool)
                    "embedding config check present" true has_embedding_config))

let test_rebuild_resets_required_marker () =
  (* Simulate a rebuild that may have left partial derived state, then prove
     in-place rebuild clears the semantic recovery marker. *)
  let vault = temp_dir "nema-vault-mm" in
  let state = temp_dir "nema-state-mm" in
  let config_home = temp_dir "nema-config-mm" in
  Unix.putenv "XDG_STATE_HOME" state;
  Unix.putenv "XDG_CONFIG_HOME" config_home;
  write_file (Filename.concat vault "a.md") "# A\n\nschema_mismatch_token\n";
  let cfg =
    make_config vault
  in
  let embedding = Embedding_config.of_config cfg in
  match Paths.ensure_state_dir () with
  | Error message -> Alcotest.fail message
  | Ok () -> (
      let db_path = Paths.database_path () in
      (match Db.open_fresh ~path:db_path ~embedding_config:embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok conn -> Db.close_connection conn);
      let failed_rebuild =
        let accepted =
          Service_state.accepted_job ~kind:Service_state.Rebuild
            ~id:"partial-rebuild" ~accepted_at:1.
        in
        let ( let* ) = Result.bind in
        let* running = Service_state.start_job ~started_at:2. accepted in
        let* running = Service_state.with_rebuild_mutation_started running in
        Service_state.fail_job ~finished_at:3. ~generation:None ~summary:None
          ~error:
            {
              code = "internal_error";
              message = "simulated partial rebuild";
              details = Output.Json.Null;
            }
          ~operational:(Some Service_state.Rebuild_mutation_started)
          running
      in
      let failed_rebuild =
        match failed_rebuild with
        | Ok job -> job
        | Error message -> Alcotest.fail message
      in
      let persisted =
        match
          Service_state.with_history ~kind:Service_state.Rebuild
            [ failed_rebuild ] Service_state.empty
        with
        | Ok state -> state
        | Error message -> Alcotest.fail message
      in
      (match Service_state.save persisted with
      | Ok () -> ()
      | Error message -> Alcotest.fail message);
      Alcotest.(check bool)
        "durable mutation requires recovery" true
        (Service_state.rebuild_recovery_required persisted);
      match Db.open_existing ~path:db_path ~embedding_config:embedding with
      | Error e -> Alcotest.fail (Db.show_error e)
      | Ok { conn; embedding_compatible; rebuild_required } ->
          Alcotest.(check bool) "compatible embeddings" true embedding_compatible;
          Alcotest.(check bool) "physical schema is current" true
            (rebuild_required = None);
          let service =
            create_service ~config:cfg ~conn ~embedding_compatible
              ?rebuild_required ~instance_id:"mm-instance"
              ~base_url:"http://127.0.0.1:0" ()
          in
          Fun.protect
            ~finally:(fun () ->
              Service.close service;
              Db.close_connection conn)
            (fun () ->
                      (match Service.accept_rebuild service with
              | Error e -> Alcotest.fail e.Error.message
              | Ok job ->
                  let rec pump n =
                    if n <= 0 then Alcotest.fail "rebuild did not complete"
                    else (
                      Service.run_maintenance_once service;
                      match
                        Service.job_status service ~kind:Service_state.Rebuild
                          ~id:(Service_state.id job)
                      with
                      | Error e -> Alcotest.fail e.Error.message
                      | Ok job -> (
                          match Service_state.state job with
                          | Service_state.Completed -> ()
                          | Failed ->
                              Alcotest.fail
                                (match Service_state.error job with
                                | Some err -> err.message
                                | None -> "rebuild failed")
                          | Accepted | Running -> pump (n - 1)))
                  in
                  pump 20);
              Alcotest.(check bool)
                "ready after schema rebuild" true (Service.ready service);
              (match Service_state.load () with
              | Error message -> Alcotest.fail message
              | Ok state ->
                  Alcotest.(check bool)
                    "successful rebuild clears recovery evidence" false
                    (Service_state.rebuild_recovery_required state));
              write_file (Filename.concat vault "after-rebuild.md")
                "# After rebuild\n\npost_rebuild_watch_token\n";
              Service.run_maintenance_once service;
              Unix.sleepf 0.6;
              Service.run_maintenance_once service;
              let status, _ =
                call_handler service ~method_:"POST" ~path:"/note/show"
                  ~body:{|{"ref":"after-rebuild.md"}|} ()
              in
              Alcotest.(check int)
                "watcher publishes after schema rebuild" 200 status))

let test_rebuild_coalesce_and_search () =
  with_ready_service
    ~vault_contents:
      [ ("a.md", "# A\n\nunique_rebuild_token\n"); ("b.md", "# B\n\nsecond\n") ]
    (fun service _vault_path ->
      let status, body =
        call_handler service ~method_:"POST" ~path:"/rebuild" ~body:"{}" ()
      in
      Alcotest.(check int) "rebuild accepted" 202 status;
      let first_id =
        match parse_json_body body with
        | Output.Json.Object fields -> (
            match
              ( List.assoc_opt "kind" fields,
                List.assoc_opt "id" fields,
                List.assoc_opt "state" fields )
            with
            | ( Some (Output.Json.String "rebuild"),
                Some (Output.Json.String id),
                Some (Output.Json.String _) ) ->
                id
            | _ -> Alcotest.fail "rebuild accept shape")
        | _ -> Alcotest.fail "rebuild accept not object"
      in
      let status, body =
        call_handler service ~method_:"POST" ~path:"/rebuild" ~body:"{}" ()
      in
      Alcotest.(check int) "rebuild coalesce status" 202 status;
      (match parse_json_body body with
      | Output.Json.Object fields -> (
          match List.assoc_opt "id" fields with
          | Some (Output.Json.String id) ->
              Alcotest.(check string) "coalesced id" first_id id
          | _ -> Alcotest.fail "missing coalesce id")
      | _ -> Alcotest.fail "coalesce body");
      (* Drive the accepted rebuild to completion. *)
      let rec pump n =
        if n <= 0 then Alcotest.fail "rebuild did not complete"
        else (
          Service.run_maintenance_once service;
          match Service.job_status service ~kind:Service_state.Rebuild ~id:first_id with
          | Error e -> Alcotest.fail e.Error.message
          | Ok job -> (
              match Service_state.state job with
              | Service_state.Completed -> ()
              | Failed ->
                  Alcotest.fail
                    (match Service_state.error job with
                    | Some err -> err.message
                    | None -> "rebuild failed")
              | Accepted | Running -> pump (n - 1)))
      in
      pump 20;
      Alcotest.(check bool) "ready after rebuild" true (Service.ready service);
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:"{\"query\":\"unique_rebuild_token\"}" ()
      in
      Alcotest.(check int) "search after rebuild" 200 status;
      match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | Output.Json.List [] -> Alcotest.fail "expected hits after rebuild"
      | _ -> Alcotest.fail "search after rebuild not array")

let test_http_handler_surface () =
  with_ready_service
    ~vault_contents:
      [
        ( "hub.md",
          "---\ntags: [alpha]\n---\n# Hub\n\nSee [[spoke]] and unique_http_token.\n"
        );
        ("spoke.md", "# Spoke\n\nleaf note\n");
      ]
    (fun service _vault_path ->
      let status, body = call_handler service ~method_:"GET" ~path:"/health" () in
      Alcotest.(check int) "health status" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields ->
          let keys = List.map fst fields |> List.sort String.compare in
          Alcotest.(check (list string))
            "health top-level keys"
            [
              "checks";
              "corpus";
              "embedding";
              "instance_id";
              "pid";
              "ready";
              "watcher";
            ]
            keys;
          Alcotest.(check bool)
            "ready true" true
            (match List.assoc_opt "ready" fields with
            | Some (Output.Json.Bool true) -> true
            | _ -> false)
      | _ -> Alcotest.fail "health not object");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/search"
          ~body:"{\"query\":\"unique_http_token\"}" ()
      in
      Alcotest.(check int) "search status" 200 status;
      (match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | Output.Json.List [] -> Alcotest.fail "expected search hits"
      | _ -> Alcotest.fail "search not array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/note/show"
          ~body:"{\"ref\":\"hub.md\"}" ()
      in
      Alcotest.(check int) "note status" 200 status;
      (match parse_json_body body with
      | Output.Json.Object fields ->
          Alcotest.(check bool)
            "note path" true
            (match List.assoc_opt "path" fields with
            | Some (Output.Json.String "hub.md") -> true
            | _ -> false)
      | _ -> Alcotest.fail "note not object");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/links"
          ~body:"{\"ref\":\"hub.md\"}" ()
      in
      Alcotest.(check int) "links status" 200 status;
      (match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | Output.Json.List [] -> Alcotest.fail "expected links"
      | _ -> Alcotest.fail "links not array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/backlinks"
          ~body:"{\"ref\":\"spoke.md\"}" ()
      in
      Alcotest.(check int) "backlinks status" 200 status;
      (match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | Output.Json.List [] -> Alcotest.fail "expected backlinks"
      | _ -> Alcotest.fail "backlinks not array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/tagged"
          ~body:"{\"tag\":\"alpha\"}" ()
      in
      Alcotest.(check int) "tagged status" 200 status;
      (match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | Output.Json.List [] -> Alcotest.fail "expected tagged rows"
      | _ -> Alcotest.fail "tagged not array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/graph/orphans"
          ~body:"{}" ()
      in
      Alcotest.(check int) "orphans status" 200 status;
      (match parse_json_body body with
      | Output.Json.List _ -> ()
      | _ -> Alcotest.fail "orphans not array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:
            "{\"query\":\"MATCH (d:Document) RETURN d.path AS path ORDER BY path\"}"
          ()
      in
      Alcotest.(check int) "cypher status" 200 status;
      (match parse_json_body body with
      | Output.Json.List (_ :: _) -> ()
      | Output.Json.List [] -> Alcotest.fail "expected cypher rows"
      | _ -> Alcotest.fail "cypher not array");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/cypher"
          ~body:
            "{\"query\":\"CREATE (d:Document {path:'x.md'}) RETURN d.path AS path\"}"
          ()
      in
      Alcotest.(check int) "mutating cypher rejected" 400 status;
      (match parse_json_body body with
      | Output.Json.Object fields ->
          let code =
            match List.assoc_opt "error" fields with
            | Some (Output.Json.Object error_fields) ->
                List.assoc_opt "code" error_fields
            | _ -> List.assoc_opt "code" fields
          in
          Alcotest.(check bool)
            "cypher_not_read_only" true
            (match code with
            | Some (Output.Json.String "cypher_not_read_only") -> true
            | _ -> false)
      | _ -> Alcotest.fail "error not object");
      let status, body =
        call_handler service ~method_:"POST" ~path:"/sync" ~body:"{}" ()
      in
      Alcotest.(check int) "sync accepted" 202 status;
      match parse_json_body body with
      | Output.Json.Object fields ->
          Alcotest.(check bool)
            "sync kind" true
            (match List.assoc_opt "kind" fields with
            | Some (Output.Json.String "sync") -> true
            | _ -> false)
      | _ -> Alcotest.fail "sync accept not object")

let () =
  Alcotest.run "nema-service"
    [
      ( "indexer-search",
        [
          Alcotest.test_case "index and bm25" `Quick test_index_and_bm25;
          Alcotest.test_case "note DB read is a lazy Eta effect" `Quick
            test_note_show_defers_database_read_until_run;
          Alcotest.test_case "search DB reads are a lazy Eta effect" `Quick
            test_search_defers_database_read_until_run;
          Alcotest.test_case "graph DB reads are a lazy Eta effect" `Quick
            test_graph_query_defers_database_read_until_run;
          Alcotest.test_case "rejects corrupt hydration row" `Quick
            test_search_rejects_corrupt_hydration_row;
          Alcotest.test_case "embedding verify incomplete" `Quick
            test_embedding_verify_incomplete;
          Alcotest.test_case "embedding verify requires matching cache rows"
            `Quick test_embedding_verify_requires_matching_cache_rows;
          Alcotest.test_case "health stale embedding generation" `Quick
            test_health_rejects_stale_embedding_generation;
          Alcotest.test_case "health database reads are lazy effects" `Quick
            test_health_database_reads_are_lazy_effects;
          Alcotest.test_case "Meta rejects illegal embedding state" `Quick
            test_meta_rejects_illegal_embedding_state;
          Alcotest.test_case "vector preconditions" `Quick
            test_filter_vector_precondition_errors;
          Alcotest.test_case "graph and note" `Quick
            test_graph_and_note_after_index;
          Alcotest.test_case "graph rejects multiple resolution targets" `Quick
            test_graph_links_reject_multiple_resolution_targets;
          Alcotest.test_case "stale in default search" `Quick
            test_stale_included_in_default_search;
          Alcotest.test_case "two chunks per document" `Quick
            test_two_chunks_per_document_cap;
          Alcotest.test_case "hybrid fusion before cap" `Quick
            test_hybrid_fuses_before_cap_and_top;
          Alcotest.test_case "malformed retains stale" `Quick
            test_malformed_file_marks_stale_not_delete;
          Alcotest.test_case "stale recovers with same valid hash" `Quick
            test_stale_document_recovers_with_same_valid_hash;
          Alcotest.test_case "property filter search" `Quick
            test_property_filter_search;
          Alcotest.test_case "reference filter search" `Quick
            test_reference_filter_search;
          Alcotest.test_case "ambiguous note ref" `Quick
            test_note_ambiguous_reference;
          Alcotest.test_case "absolute note ref rejected" `Quick
            test_note_rejects_absolute_path;
          Alcotest.test_case "heading fragment resolution" `Quick
            test_heading_fragment_resolution;
          Alcotest.test_case "block fragment resolution" `Quick
            test_block_fragment_resolution;
          Alcotest.test_case "external url not reference" `Quick
            test_external_url_not_document_reference;
          Alcotest.test_case "opaque mermaid indexed" `Quick
            test_opaque_mermaid_indexed;
          Alcotest.test_case "nested tag hierarchy" `Quick
            test_nested_tag_hierarchy;
          Alcotest.test_case "embed kind resolution" `Quick
            test_embed_kind_resolution;
          Alcotest.test_case "parent section hierarchy" `Quick
            test_parent_section_hierarchy;
          Alcotest.test_case "Dataview remains uninterpreted text" `Quick
            test_dataview_field_remains_uninterpreted_text;
          Alcotest.test_case "property exists filter" `Quick
            test_property_exists_filter;
          Alcotest.test_case "property number and boolean eq" `Quick
            test_property_number_and_boolean_eq;
          Alcotest.test_case "large frontmatter number is lossless" `Quick
            test_large_frontmatter_number_is_lossless;
          Alcotest.test_case "not tag filter search" `Quick
            test_not_tag_filter_search;
          Alcotest.test_case "empty bm25 query" `Quick test_empty_bm25_query;
          Alcotest.test_case "vault unavailable health" `Quick
            test_vault_unavailable_health;
          Alcotest.test_case "unavailable health unindexed count" `Quick
            test_unavailable_health_uses_authoritative_unindexed_count;
          Alcotest.test_case "vault unavailable blocks queries" `Quick
            test_vault_unavailable_blocks_queries;
          Alcotest.test_case "search hit backlinks and fields" `Quick
            test_search_hit_backlinks_and_fields;
          Alcotest.test_case "vault skips .obsidian" `Quick
            test_vault_skips_obsidian_dir;
          Alcotest.test_case "note show null frontmatter" `Quick
            test_note_show_null_frontmatter;
          Alcotest.test_case "note show rejects corrupt rows" `Quick
            test_note_show_rejects_corrupt_derived_rows;
          Alcotest.test_case "note ref rejects basename fallback" `Quick
            test_note_ref_does_not_guess_invalid_path_basename;
          Alcotest.test_case "cypher document node export" `Quick
            test_cypher_returns_document_node;
          Alcotest.test_case "rejects corrupt alias JSON" `Quick
            test_corrupt_alias_json_rejected;
          Alcotest.test_case "embedding cache reuse on reindex" `Quick
            test_embedding_cache_reuse_on_reindex;
          Alcotest.test_case "embedding cache and superseded" `Quick
            test_embedding_cache_and_superseded_skip;
          Alcotest.test_case "set-oriented embedding batch preserves indexes"
            `Quick test_set_oriented_embedding_batch_preserves_search_indexes;
          Alcotest.test_case "tag casefold tagged query" `Quick
            test_tag_casefold_and_tagged_query;
          Alcotest.test_case "tag display recomputed" `Quick
            test_tag_display_recomputed_deterministically;
          Alcotest.test_case "watch delete recomputes tag display" `Quick
            test_watch_delete_recomputes_tag_display;
          Alcotest.test_case "freshness current excludes stale" `Quick
            test_freshness_current_excludes_stale;
          Alcotest.test_case "incoming reference filter" `Quick
            test_incoming_reference_filter_search;
          Alcotest.test_case "path under filter search" `Quick
            test_path_under_filter_search;
          Alcotest.test_case "path under excludes equal path" `Quick
            test_path_under_excludes_equal_document_path;
          Alcotest.test_case "embedding quiet period" `Quick
            test_embedding_quiet_period_eligibility;
        ] );
      ( "cypher",
        [
          Alcotest.test_case "classifier" `Quick test_cypher_classifier;
          Alcotest.test_case "relationship endpoints" `Quick
            test_cypher_relationship_endpoints;
          Alcotest.test_case "bare relationship endpoints" `Quick
            test_cypher_bare_relationship_endpoints;
        ] );
      ( "filter",
        [
          Alcotest.test_case "freshness and node limit" `Quick
            test_rrf_and_candidate_depth;
        ] );
      ( "meta",
        [
          Alcotest.test_case "config mismatch verify" `Quick
            test_verify_config_mismatch;
        ] );
      ( "service",
        [
          Alcotest.test_case "startup and sync" `Quick
            test_service_startup_and_sync;
          Alcotest.test_case "search snapshot db failure" `Quick
            test_search_snapshot_db_failure_is_internal;
          Alcotest.test_case "vector search empty complete corpus" `Quick
            test_vector_search_empty_complete_corpus;
          Alcotest.test_case "rebuild schema changes vector dimensions" `Quick
            test_rebuild_schema_changes_vector_dimensions;
          Alcotest.test_case "rebuild rejects unexpected physical state" `Quick
            test_rebuild_rejects_unexpected_physical_state;
          Alcotest.test_case "partial rebuild requires recreate" `Quick
            test_partial_rebuild_requires_recreate;
          Alcotest.test_case "http handler surface" `Quick
            test_http_handler_surface;
          Alcotest.test_case "HTTP API decodes typed routes" `Quick
            test_http_api_decodes_typed_routes;
          Alcotest.test_case "rebuild coalesce and search" `Quick
            test_rebuild_coalesce_and_search;
          Alcotest.test_case "rebuild clears recovery marker" `Quick
            test_rebuild_resets_required_marker;
          Alcotest.test_case "rebuild-required health" `Quick
            test_rebuild_required_health_check;
          Alcotest.test_case "embedding config mismatch health" `Quick
            test_embedding_config_mismatch_health_check;
          Alcotest.test_case "sync coalesce" `Quick test_sync_coalesce;
          Alcotest.test_case "unknown job 404" `Quick test_unknown_job_status_404;
          Alcotest.test_case "unavailable when not ready" `Quick
            test_service_unavailable_when_not_ready;
          Alcotest.test_case "vsearch incomplete details" `Quick
            test_http_vsearch_incomplete_details;
          Alcotest.test_case "service-state rejects unknown root field" `Quick
            test_service_state_rejects_unknown_root_field;
          Alcotest.test_case "job persistence failure is internal" `Quick
            test_job_persistence_failure_is_internal_error;
          Alcotest.test_case "job start requires durable running state" `Quick
            test_job_does_not_start_when_running_state_cannot_persist;
          Alcotest.test_case "job completion requires durable terminal state"
            `Quick test_job_does_not_complete_when_terminal_state_cannot_persist;
          Alcotest.test_case "delete missing vault file" `Quick
            test_document_delete_on_missing_file;
          Alcotest.test_case "invalid json body" `Quick
            test_http_invalid_json_body;
          Alcotest.test_case "generation bumps on sync" `Quick
            test_generation_bumps_on_sync_change;
          Alcotest.test_case "db lock single owner" `Quick
            test_db_lock_single_owner;
          Alcotest.test_case "document rename via sync" `Quick
            test_document_rename_via_sync;
          Alcotest.test_case "watch overflow rescan" `Quick
            test_watch_overflow_triggers_rescan;
          Alcotest.test_case "watch overflow retries" `Quick
            test_watch_overflow_retries_after_vault_returns;
          Alcotest.test_case "watch path event incremental" `Quick
            test_watch_path_event_incremental_reconcile;
          Alcotest.test_case "watch populated directory move" `Quick
            test_watch_populated_directory_move;
          Alcotest.test_case "watch runtime exclusions" `Quick
            test_watch_runtime_exclusions;
          Alcotest.test_case "watch coalesce quiet period" `Quick
            test_watch_coalesce_waits_quiet_period;
          Alcotest.test_case "background Sync wake" `Quick
            test_background_sync_wakes_without_polling;
          Alcotest.test_case "background quiescence" `Quick
            test_background_quiescence_has_no_periodic_work;
          Alcotest.test_case "background watcher wake" `Quick
            test_background_watcher_wakes_without_polling;
          Alcotest.test_case "background persistence failure exits" `Quick
            test_background_exits_on_job_persistence_failure;
          Alcotest.test_case "background running Sync watcher deadline" `Quick
            test_background_running_sync_waits_for_watcher_deadline;
          Alcotest.test_case "background running Sync without worker deadline"
            `Quick
            test_background_running_sync_uses_watcher_without_worker_deadline;
          Alcotest.test_case "accepted rebuild serves previous generation" `Quick
            test_accepted_rebuild_serves_previous_generation;
          Alcotest.test_case "http top must be positive" `Quick
            test_http_top_must_be_positive;
          Alcotest.test_case "bm25 without embedding provider" `Quick
            test_bm25_available_without_embedding_provider;
          Alcotest.test_case "cypher params optional and bound" `Quick
            test_cypher_params_optional_and_bound;
          Alcotest.test_case "neighborhood depth default and invalid" `Quick
            test_neighborhood_depth_default_and_invalid;
          Alcotest.test_case "graph links row shape" `Quick
            test_graph_links_row_shape_http;
          Alcotest.test_case "tagged rejects hash and empty" `Quick
            test_graph_tagged_rejects_hash_and_empty;
          Alcotest.test_case "cross kind job waits" `Quick
            test_cross_kind_job_waits_while_other_runs;
          Alcotest.test_case "unknown route and no cancel" `Quick
            test_unknown_route_and_no_cancel;
          Alcotest.test_case "empty object endpoint bodies" `Quick
            test_empty_object_endpoint_bodies;
          Alcotest.test_case "bm25 http score not distance" `Quick
            test_bm25_http_exposes_score_not_distance;
          Alcotest.test_case "search chunk embedding matches cache" `Quick
            test_search_chunk_embedding_matches_cache;
          Alcotest.test_case "shared cache keeps distinct chunks" `Quick
            test_shared_embedding_cache_keeps_distinct_chunks;
          Alcotest.test_case "queued embedding demand waiting" `Quick
            test_queued_embedding_demand_waiting_vs_eligible;
          Alcotest.test_case "orphans sorted ascending" `Quick
            test_orphans_sorted_ascending;
          Alcotest.test_case "tag filter matches descendants" `Quick
            test_tag_filter_matches_descendants;
          Alcotest.test_case "worker waiting during quiet period" `Quick
            test_worker_waiting_during_quiet_period;
          Alcotest.test_case "pending applies embedding cache" `Quick
            test_pending_applies_embedding_cache_before_dispatch;
          Alcotest.test_case "structural publication owns generation" `Quick
            test_structural_publication_owns_generation;
          Alcotest.test_case "Corpus publication is a lazy Eta effect" `Quick
            test_corpus_publication_defers_transaction_until_run;
          Alcotest.test_case "Lifecycle database open is lazy" `Quick
            test_lifecycle_database_open_is_lazy;
          Alcotest.test_case "Corpus reconciliation reads are lazy" `Quick
            test_corpus_reconciliation_reads_are_lazy;
          Alcotest.test_case "embedding state publication is lazy" `Quick
            test_embedding_state_publication_is_lazy;
          Alcotest.test_case "embedding worker reads are lazy" `Quick
            test_embedding_worker_reads_are_lazy;
          Alcotest.test_case "cached embedding materialization transactional"
            `Quick test_cached_embedding_materialization_is_transactional;
          Alcotest.test_case "property wikilink reference resolves" `Quick
            test_property_wikilink_reference_resolves;
          Alcotest.test_case "repeated property references have distinct ids"
            `Quick test_repeated_property_references_have_distinct_ids;
          Alcotest.test_case "sync honors embedding retry delay" `Quick
            test_sync_honors_embedding_retry_delay;
          Alcotest.test_case "repeated Retry-After attempts are bounded" `Quick
            test_repeated_retry_after_attempts_are_bounded;
          Alcotest.test_case "restart restores failed Sync cooldown" `Quick
            test_restart_restores_failed_sync_cooldown;
          Alcotest.test_case "no pending clears retry without provider" `Quick
            test_no_pending_embeddings_clear_retry_without_provider;
          Alcotest.test_case "automatic retry success clears failed cooldown"
            `Quick test_automatic_retry_success_clears_failed_sync_cooldown;
          Alcotest.test_case "persisted retry does not override missing key"
            `Quick test_persisted_retry_does_not_override_missing_api_key;
          Alcotest.test_case "embedding provider fixed at construction" `Quick
            test_embedding_provider_is_fixed_at_construction;
          Alcotest.test_case "local markdown link resolves" `Quick
            test_local_markdown_link_resolves;
          Alcotest.test_case "rebuild_required blocks queries" `Quick
            test_rebuild_required_blocks_queries;
          Alcotest.test_case "search payload omits empty breadcrumb" `Quick
            test_search_payload_omits_empty_breadcrumb;
          Alcotest.test_case "health compact json drops checks" `Quick
            test_health_compact_json_drops_checks;
          Alcotest.test_case "frontmatter alias resolves wikilink" `Quick
            test_frontmatter_alias_resolves_wikilink;
          Alcotest.test_case "embedding generation still current" `Quick
            test_embedding_generation_still_current;
          Alcotest.test_case "frontmatter rejects unsupported yaml" `Quick
            test_frontmatter_rejects_unsupported_yaml_features;
          Alcotest.test_case "gate writer blocks new readers" `Quick
            test_gate_writer_blocks_new_readers;
          Alcotest.test_case "ambiguous frontmatter alias ref" `Quick
            test_ambiguous_frontmatter_alias_ref;
          Alcotest.test_case "search payload clips with ellipsis" `Quick
            test_search_payload_clips_with_ellipsis;
          Alcotest.test_case "graph links accept basename ref" `Quick
            test_graph_links_accept_basename_ref;
          Alcotest.test_case "property array exists not eq" `Quick
            test_property_array_exists_not_eq;
          Alcotest.test_case "property date not coerced from string" `Quick
            test_property_date_not_coerced_from_string;
          Alcotest.test_case "any filter union search" `Quick
            test_any_filter_union_search;
          Alcotest.test_case "neighborhood sorted distance then path" `Quick
            test_neighborhood_sorted_by_distance_then_path;
          Alcotest.test_case "backlinks sort by count then title" `Quick
            test_backlinks_sort_by_count_then_title;
          Alcotest.test_case "search backlinks include self reference" `Quick
            test_search_hit_backlinks_include_self_reference;
          Alcotest.test_case "rrf k is sixty" `Quick test_rrf_k_is_sixty;
          Alcotest.test_case "embedding input changed at updates" `Quick
            test_embedding_input_changed_at_updates_on_key_change;
          Alcotest.test_case "embedding input changed at uses chunk identity"
            `Quick test_embedding_input_changed_at_requires_same_chunk_identity;
          Alcotest.test_case "invalid embedding changed at rejected" `Quick
            test_invalid_embedding_changed_at_rejected;
          Alcotest.test_case "search null and empty filter rejected" `Quick
            test_search_null_and_empty_filter_rejected;
          Alcotest.test_case "invalid property JSON pointers rejected" `Quick
            test_search_rejects_invalid_property_json_pointers;
          Alcotest.test_case "job history newest first" `Quick
            test_job_history_newest_first;
          Alcotest.test_case "filter missing target empty set" `Quick
            test_filter_missing_target_is_empty_set;
          Alcotest.test_case "search missing query rejected" `Quick
            test_search_missing_query_rejected;
          Alcotest.test_case "property object exists not eq" `Quick
            test_property_object_exists_not_eq;
          Alcotest.test_case "note show vault relative path" `Quick
            test_note_show_vault_relative_path_http;
          Alcotest.test_case "search filter unknown member" `Quick
            test_search_filter_unknown_member_rejected;
          Alcotest.test_case "hybrid without embedding provider" `Quick
            test_hybrid_without_embedding_provider;
          Alcotest.test_case "graph and cypher without provider" `Quick
            test_graph_and_cypher_without_embedding_provider;
          Alcotest.test_case "graph backlinks row shape" `Quick
            test_graph_backlinks_row_shape_http;
          Alcotest.test_case "embedding generation must match corpus" `Quick
            test_embedding_ready_requires_matching_generation;
          Alcotest.test_case "search hit backlinks cap five" `Quick
            test_search_hit_backlinks_cap_five;
          Alcotest.test_case "health nested shape" `Quick
            test_health_nested_shape_and_ready_when_degraded;
          Alcotest.test_case "orphans and tagged row shape" `Quick
            test_graph_orphans_and_tagged_row_shape;
          Alcotest.test_case "rebuild vault unavailable preserves corpus" `Quick
            test_rebuild_fails_when_vault_unavailable_preserves_corpus;
          Alcotest.test_case "sync vault unavailable no delete" `Quick
            test_sync_vault_unavailable_does_not_delete;
          Alcotest.test_case "resume pending rebuild job" `Quick
            test_resume_pending_rebuild_job;
          Alcotest.test_case "resume rebuild preserves started_at" `Quick
            test_resume_running_rebuild_preserves_started_at;
          Alcotest.test_case "unmarked resumed rebuild preserves corpus" `Quick
            test_unmarked_resumed_rebuild_failure_preserves_corpus;
          Alcotest.test_case "marked resumed rebuild requires recovery" `Quick
            test_marked_resumed_rebuild_failure_requires_recovery;
          Alcotest.test_case "resume pending sync job" `Quick
            test_resume_pending_sync_job;
          Alcotest.test_case "neighborhood shortest hop unique" `Quick
            test_neighborhood_shortest_hop_unique;
          Alcotest.test_case "sync fails when embedding provider unavailable"
            `Quick test_sync_fails_when_embedding_provider_unavailable;
          Alcotest.test_case "graph links sorted by raw_target" `Quick
            test_graph_links_sorted_by_raw_target;
          Alcotest.test_case "filtered bm25 keeps unfiltered scores" `Quick
            test_filtered_bm25_keeps_unfiltered_scores;
          Alcotest.test_case "bm25 tie breaks by search_chunk_id" `Quick
            test_bm25_tie_breaks_by_search_chunk_id;
          Alcotest.test_case "empty vault sync completes without provider" `Quick
            test_empty_vault_sync_completes_without_provider;
          Alcotest.test_case "startup leaves sync for maintenance" `Quick
            test_startup_rebuild_resume_leaves_sync_for_maintenance;
          Alcotest.test_case "resume preserves sync waiter during rebuild" `Quick
            test_resume_preserves_sync_waiter_during_rebuild;
          Alcotest.test_case "resume running sync before accepted rebuild" `Quick
            test_resume_running_sync_before_accepted_rebuild;
          Alcotest.test_case "running sync reconciles watch first" `Quick
            test_running_sync_reconciles_watch_before_completion;
          Alcotest.test_case "path add resolves reference" `Quick
            test_path_add_resolves_existing_reference;
          Alcotest.test_case "watch path delete" `Quick
            test_watch_path_delete_removes_document;
          Alcotest.test_case "rebuild omits malformed" `Quick
            test_rebuild_omits_malformed_documents;
          Alcotest.test_case "sync job summary fields" `Quick
            test_sync_job_summary_fields;
          Alcotest.test_case "sync content-hash despite mtime" `Quick
            test_sync_detects_content_change_with_same_mtime;
          Alcotest.test_case "http default top twenty" `Quick
            test_http_default_top_is_twenty;
          Alcotest.test_case "hybrid search with vectors" `Quick
            test_hybrid_search_with_vectors;
          Alcotest.test_case "vector search distance" `Quick
            test_vector_search_exposes_distance;
          Alcotest.test_case "tagged relationship origin" `Quick
            test_tagged_relationship_origin;
          Alcotest.test_case "self-link orphan and filter" `Quick
            test_self_link_still_orphan_and_filterable;
          Alcotest.test_case "reference filter section and block" `Quick
            test_reference_filter_section_and_block_targets;
          Alcotest.test_case "backlinks section and block targets" `Quick
            test_backlinks_include_section_and_block_targets;
          Alcotest.test_case "kind frontmatter ordinary property" `Quick
            test_kind_frontmatter_is_ordinary_property;
          Alcotest.test_case "rebuild job summary fields" `Quick
            test_rebuild_job_summary_fields;
          Alcotest.test_case "property origin any" `Quick
            test_property_origin_any_filter;
          Alcotest.test_case "freshness stale only" `Quick
            test_freshness_stale_only;
          Alcotest.test_case "graph neighborhood http" `Quick
            test_graph_neighborhood_http;
          Alcotest.test_case "property null eq filter" `Quick
            test_property_null_eq_filter;
          Alcotest.test_case "path eq filter search" `Quick
            test_path_eq_filter_search;
          Alcotest.test_case "embedding unavailable without key" `Quick
            test_embedding_worker_unavailable_without_key;
          Alcotest.test_case "invalid utf8 unindexed" `Quick
            test_invalid_utf8_marks_unindexed;
          Alcotest.test_case "incremental preserves unindexed health" `Quick
            test_incremental_reconcile_preserves_unindexed_health;
          Alcotest.test_case "property date eq filter" `Quick
            test_property_date_eq_filter;
          Alcotest.test_case "health check fields" `Quick
            test_health_check_fields;
          Alcotest.test_case "partial schema health stays available" `Quick
            test_partial_schema_health_is_always_available;
          Alcotest.test_case "partial startup health observes available facts"
            `Quick test_partial_schema_startup_health_observes_available_facts;
          Alcotest.test_case "disjoint symlink indexed" `Quick
            test_vault_disjoint_symlink_indexed;
          Alcotest.test_case "file symlink excluded" `Quick
            test_vault_file_symlink_excluded;
          Alcotest.test_case "internal symlink excluded" `Quick
            test_vault_internal_symlink_excluded;
          Alcotest.test_case "directory callback uses index topology" `Quick
            test_vault_directory_callback_uses_index_topology;
        ] );
    ]
