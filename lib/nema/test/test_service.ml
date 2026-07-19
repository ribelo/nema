open Nema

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
          ignore (Db.Connection.close conn);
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
            Indexer.upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Indexer.show_error e)
          | Ok () -> (
              match Indexer.resolve_all_references conn with
              | Error e -> Alcotest.fail (Indexer.show_error e)
              | Ok () -> (
                  match Indexer.read_generation conn with
                  | Error e -> Alcotest.fail (Indexer.show_error e)
                  | Ok gen -> (
                      match Indexer.bump_generation conn ~from_generation:gen with
                      | Error e -> Alcotest.fail (Indexer.show_error e)
                      | Ok _ -> (
                          match
                            Search.search conn ~mode:Search.Bm25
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

let test_verify_config_mismatch () =
  with_db (fun conn _embedding ->
      match
        Indexer.verify_embedding_ready conn ~expected_config_hash:"not-the-hash"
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
            Indexer.upsert_document conn ~embedding_config:embedding
              ~now:(Time_util.now_unix ()) doc
          with
          | Error e -> Alcotest.fail (Indexer.show_error e)
          | Ok () -> (
              match
                Indexer.verify_embedding_ready conn
                  ~expected_config_hash:embedding.hash
              with
              | Ok _ -> Alcotest.fail "expected incomplete embeddings"
              | Error _ ->
                  match Indexer.embedding_coverage conn with
                  | Error e -> Alcotest.fail (Indexer.show_error e)
                  | Ok (covered, total) ->
                      Alcotest.(check int) "covered" 0 covered;
                      Alcotest.(check bool) "has chunks" true (total > 0))))

let test_filter_vector_precondition_errors () =
  with_db (fun conn _embedding ->
      let incomplete =
        Search.search conn ~mode:Search.Vector ~query:"q" ~top:5 ~filter:None
          ~query_vec:None ~embedding_ready:false ~embedding_compatible:true
          ~provider_available:true ~covered:0 ~total:1 ~worker_state:"idle"
          ~next_batch_at:None
      in
      (match incomplete with
      | Error (Search.Api err) ->
          Alcotest.(check string)
            "code" "embedding_incomplete" (Error.code_to_string err.code)
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok _ -> Alcotest.fail "expected embedding_incomplete");
      let rebuild =
        Search.search conn ~mode:Search.Hybrid ~query:"q" ~top:5 ~filter:None
          ~query_vec:None ~embedding_ready:true ~embedding_compatible:false
          ~provider_available:true ~covered:1 ~total:1 ~worker_state:"idle"
          ~next_batch_at:None
      in
      match rebuild with
      | Error (Search.Api err) ->
          Alcotest.(check string)
            "code" "rebuild_required" (Error.code_to_string err.code)
      | Error e -> Alcotest.fail (Search.show_error e)
      | Ok _ -> Alcotest.fail "expected rebuild_required")

let test_rrf_and_candidate_depth () =
  let freshness =
    Filter.parse
      (Some (Output.Json.Object [ ("freshness", Output.Json.String "stale") ]))
  in
  (match freshness with
  | Ok (Some (Filter.Freshness Stale)) -> ()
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
  match oversized with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected node limit error"

let () =
  Alcotest.run "nema-service"
    [
      ( "indexer-search",
        [
          Alcotest.test_case "index and bm25" `Quick test_index_and_bm25;
          Alcotest.test_case "embedding verify incomplete" `Quick
            test_embedding_verify_incomplete;
          Alcotest.test_case "vector preconditions" `Quick
            test_filter_vector_precondition_errors;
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
    ]
