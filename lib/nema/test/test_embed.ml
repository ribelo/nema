open Nema

let ladybug_ok label = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %a" label Db.pp_error error

let eta_ok label = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %a" label Eta_ladybug.pp_error error

let require_ladybug_available () =
  match Eta_ladybug.available () with
  | Ok () -> true
  | Error (Eta_ladybug.Library_unavailable message) ->
      Format.eprintf "LadybugDB native library unavailable: %s@." message;
      Alcotest.skip ()
  | Error error -> Alcotest.failf "%a" Eta_ladybug.pp_error error

let config_with_dimensions dimensions =
  Embedding_config.of_config { Config.default with embedding_dimensions = dimensions }

let index_rules_hash = Config.index_rules_hash Config.default

let open_fresh ~path ~embedding_config =
  Db.open_fresh ~path ~config:Config.default ~embedding_config ~index_rules_hash

let vault_record root = ({ Vault.root = root; config = Config.default } : Vault.t)

let close_conn conn = ignore (Db.Connection.close conn)

let mkdir_p path =
  let rec loop path =
    if path = "" || Sys.file_exists path then ()
    else (
      loop (Filename.dirname path);
      Unix.mkdir path 0o755)
  in
  loop path

let write_file path contents =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel contents)

let count_substring needle haystack =
  let needle_length = String.length needle in
  let haystack_length = String.length haystack in
  let rec loop index count =
    if index + needle_length > haystack_length then count
    else if String.sub haystack index needle_length = needle then
      loop (index + needle_length) (count + 1)
    else loop (index + 1) count
  in
  loop 0 0

let string_contains_substring needle haystack =
  count_substring needle haystack > 0

let run_index_effect effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt effect with
  | Eta.Exit.Ok value -> value
  | Eta.Exit.Error error ->
      Alcotest.failf "index effect failed: %a"
        (Eta.Cause.pp Indexer.pp_error) error

let expect_index_error expected effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt effect with
  | Eta.Exit.Ok _ -> Alcotest.fail "expected index effect error"
  | Eta.Exit.Error error ->
      let message = Format.asprintf "%a" (Eta.Cause.pp Indexer.pp_error) error in
      Alcotest.(check bool) "error message" true
        (string_contains_substring expected message)

let string_query conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(string "value") ())
  |> eta_ok cypher
  |> function
  | [ value ] -> value
  | _ -> Alcotest.fail ("unexpected string: " ^ cypher)

let int_query conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(int "count") ())
  |> eta_ok cypher
  |> function
  | [ value ] -> value
  | _ -> Alcotest.fail ("unexpected count: " ^ cypher)

let exec_ok conn cypher =
  Db.Connection.exec conn cypher |> eta_ok cypher

let vector dimensions =
  List.init dimensions (fun index -> float_of_int (index + 1) /. 1000.0)

let real_like_vector dimensions =
  List.init dimensions (fun index ->
      let value = float_of_int (index + 1) /. 1_000_000.0 in
      if index mod 2 = 0 then value else -.value)

let test_embed_pending_stub_provider () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-%d-%f" (Unix.getpid ()) (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path "---\nkind: note\n---\n# Heading\nBody\n";
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let calls = ref 0 in
    let seen_payloads = ref [] in
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub-model";
        dimensions = 4;
        config_hash = (config_with_dimensions 4).hash;
        embed =
          (fun payloads ->
            incr calls;
            seen_payloads := payloads;
            Eta.Effect.pure
              (List.map (fun _ -> [ 0.1; 0.2; 0.3; 0.4 ]) payloads));
      }
    in
    let summary = run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ()) in
    Alcotest.(check int) "sections scanned" 1 summary.sections_scanned;
    Alcotest.(check int) "sections embedded" 1 summary.sections_embedded;
    Alcotest.(check int) "provider calls" 1 !calls;
    Alcotest.(check bool) "heading payload includes breadcrumb" true
      (List.exists
         (string_contains_substring "Heading\nHeading\n\n# Heading\nBody")
         !seen_payloads);
    Alcotest.(check string) "model stored" "stub-model"
      (string_query conn
         "MATCH (e:SectionEmbedding {id: 'note#1'}) RETURN e.embedding_model_id AS value");
    Alcotest.(check string) "config hash stored" (config_with_dimensions 4).hash
      (string_query conn
         "MATCH (e:SectionEmbedding {id: 'note#1'}) RETURN e.embedding_config_hash AS value");
    let summary = run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ()) in
    Alcotest.(check int) "sections skipped" 1 summary.sections_skipped;
    Alcotest.(check int) "provider not recalled" 1 !calls;
    write_file note_path "---\nkind: note\n---\n# Heading\nChanged body\n";
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let summary = run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ()) in
    Alcotest.(check int) "changed section embedded" 1 summary.sections_embedded;
    Alcotest.(check int) "provider recalled after text change" 2 !calls;
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    exec_ok conn
      "CALL DROP_VECTOR_INDEX('SectionEmbedding', 'hnsw_section_embedding')";
    let summary = run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ()) in
    Alcotest.(check int) "reindexed section skipped" 1 summary.sections_skipped;
    Alcotest.(check int) "provider not recalled for unchanged reindex" 2 !calls;
    (match
       Search.vector conn ~embedding_config:(config_with_dimensions 4)
         ~query_vec:[| 0.1; 0.2; 0.3; 0.4 |] ~top_k:1
     with
    | Ok [ ("note#1", _) ] -> ()
    | Ok rows ->
        Alcotest.failf "unexpected vector rows: %s"
          (String.concat ", " (List.map fst rows))
    | Error error ->
        Alcotest.failf "re-embedding did not rebuild vector index: %a"
          Search.pp_error error);
    close_conn conn

let test_embed_pending_persists_configured_dimension_vector () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-dim-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path "---\nkind: note\n---\n# Heading\nBody\n";
    let dimensions = Config.default.embedding_dimensions in
    let embedding_config = config_with_dimensions dimensions in
    let conn =
      open_fresh ~path:db_path ~embedding_config |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub-model";
        dimensions;
        config_hash = embedding_config.hash;
        embed = (fun payloads -> Eta.Effect.pure (List.map (fun _ -> vector dimensions) payloads));
      }
    in
    let summary =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "section embedded" 1 summary.sections_embedded;
    Alcotest.(check string) "model stored" "stub-model"
      (string_query conn
         "MATCH (e:SectionEmbedding {id: 'note#1'}) RETURN e.embedding_model_id AS value");
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let summary =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "reindexed section skipped" 1 summary.sections_skipped;
    close_conn conn

let test_embed_pending_persists_reindexed_multi_section_vectors () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-multi-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "decision-log.md" in
    let initial_note =
      String.concat "\n"
        [
          "---";
          "kind: note";
          "---";
          "";
          "# Portfolio Journal";
          "";
          "Record every meaningful trade.";
          "";
          "## Purpose";
          "";
          "Remember why the decision happened.";
          "";
          "## Format";
          "";
          "- Date";
          "- Action";
          "- Symbol";
          "";
          "## 2026-05-09";
          "";
          "| Date | Action | Symbol |";
          "| --- | --- | --- |";
          "| 2026-05-09 | EXIT | MSFT |";
          "";
          "## 2026-05-11";
          "";
          "| Date | Action | Symbol |";
          "| --- | --- | --- |";
          "| 2026-05-11 | BUY | SOL.MI |";
          "";
        ]
    in
    let changed_note = initial_note ^ "Follow-up note.\n" in
    write_file note_path initial_note;
    let dimensions = Config.default.embedding_dimensions in
    let embedding_config = config_with_dimensions dimensions in
    let conn =
      open_fresh ~path:db_path ~embedding_config |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub-model";
        dimensions;
        config_hash = embedding_config.hash;
        embed =
          (fun payloads ->
            Eta.Effect.pure
              (List.map (fun _ -> real_like_vector dimensions) payloads));
      }
    in
    let summary =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "initial sections embedded" 6 summary.sections_embedded;
    write_file note_path changed_note;
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let summary =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "changed section embedded" 1 summary.sections_embedded;
    Alcotest.(check int64) "current embeddings"
      6L
      (int_query conn
         ("MATCH (e:SectionEmbedding) WHERE e.embedding_model_id = 'stub-model' "
        ^ "AND e.embedding_config_hash = '"
        ^ embedding_config.hash
        ^ "' RETURN count(e) AS count"));
    close_conn conn

let test_embed_pending_rejects_non_positive_batch_size () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-batch-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path "---\nkind: note\n---\n# Heading\nBody\n";
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub-model";
        dimensions = 4;
        config_hash = (config_with_dimensions 4).hash;
        embed = (fun _ -> Alcotest.fail "provider must not be called");
      }
    in
    expect_index_error "batch_size must be positive"
      (Indexer.embed_pending conn ~workspace_root:vault provider ~batch_size:0 ());
    close_conn conn

let () =
  Alcotest.run "nema-embed"
    [
      ( "embed",
        [
          Alcotest.test_case "embed pending stub provider" `Slow
            test_embed_pending_stub_provider;
          Alcotest.test_case
            "embed pending persists configured dimension vector" `Slow
            test_embed_pending_persists_configured_dimension_vector;
          Alcotest.test_case
            "embed pending persists reindexed multi-section vectors" `Slow
            test_embed_pending_persists_reindexed_multi_section_vectors;
          Alcotest.test_case "embed pending rejects non-positive batch size"
            `Slow test_embed_pending_rejects_non_positive_batch_size;
        ] );
    ]
