open Nema

let ladybug_ok label = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %a" label Db.pp_error error

let eta_ok label = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %a" label Eta_ladybug.pp_error error

let pp_pool_error ppf = function
  | Db.Pool.Ladybug error -> Eta_ladybug.pp_error ppf error
  | Db.Pool.Pool_shutdown -> Format.pp_print_string ppf "pool shutdown"
  | Db.Pool.Pool_shutdown_timeout ->
      Format.pp_print_string ppf "pool shutdown timeout"
  | Db.Pool.Timeout -> Format.pp_print_string ppf "timeout"

let require_ladybug_available () =
  match Eta_ladybug.available () with
  | Ok () -> true
  | Error (Eta_ladybug.Library_unavailable message) ->
      Format.eprintf "LadybugDB native library unavailable: %s@." message;
      Alcotest.skip ()
  | Error error -> Alcotest.failf "%a" Eta_ladybug.pp_error error

let with_connection f =
  if require_ladybug_available () then
    let db = Db.Database.open_memory () |> eta_ok "open memory database" in
    Fun.protect
      ~finally:(fun () -> ignore (Db.Database.close db))
      (fun () ->
        let conn = Db.Connection.connect db |> eta_ok "connect" in
        Fun.protect
          ~finally:(fun () -> ignore (Db.Connection.close conn))
          (fun () -> f conn))

let temp_path name =
  let root = Filename.concat (Filename.get_temp_dir_name ()) "nema-test" in
  (try Unix.mkdir root 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Filename.concat root
    (Printf.sprintf "%s-%d-%f.db" name (Unix.getpid ()) (Unix.gettimeofday ()))

let test_note_kind : Config.note_kind =
  {
    name = "note";
    folder = "notes";
    template = None;
    required = [];
    extra_fields = true;
    fields = [];
  }

let test_task_kind : Config.note_kind =
  {
    name = "task";
    folder = "tasks";
    template = None;
    required = [ "status" ];
    extra_fields = false;
    fields =
      [
        ( "status",
          {
            field_type =
              Config.Field_enum [ "open"; "blocked"; "done"; "dropped" ];
            relation = None;
          } );
        ( "depends_on",
          { field_type = Config.Field_link_list; relation = Some "depends_on" }
        );
        ("epic", { field_type = Config.Field_link; relation = Some "part_of" });
      ];
  }

let test_epic_kind : Config.note_kind =
  {
    name = "epic";
    folder = "epics";
    template = None;
    required = [];
    extra_fields = false;
    fields = [];
  }

let test_config : Config.t =
  {
    Config.default with
    note_kinds = [ test_note_kind; test_task_kind; test_epic_kind ];
  }

let config_with_dimensions dimensions =
  Embedding_config.of_config { test_config with embedding_dimensions = dimensions }

let config_with_model model =
  Embedding_config.of_config
    { test_config with embedding_model = model; embedding_dimensions = 4 }

let index_rules_hash = Config.index_rules_hash test_config

let open_fresh ~path ~embedding_config =
  Db.open_fresh ~path ~config:test_config ~embedding_config
    ~index_rules_hash:(Config.index_rules_hash test_config)

let open_fresh_with_config ~config ~path ~embedding_config =
  Db.open_fresh ~path ~config ~embedding_config
    ~index_rules_hash:(Config.index_rules_hash config)

let open_vault ~path ~embedding_config =
  Db.open_vault ~path ~embedding_config
    ~index_rules_hash:(Config.index_rules_hash test_config)

let vault_record root = ({ Vault.root; config = test_config } : Vault.t)

let close_conn conn =
  ignore (Db.Connection.close conn);
  Gc.full_major ()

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

let note body = "---\nkind: note\n---\n" ^ body

let note_with_frontmatter fields body =
  "---\nkind: note\n" ^ fields ^ "---\n" ^ body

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

let test_ensure_extensions_is_idempotent () =
  with_connection (fun conn ->
      Db.ensure_extensions conn
        [ Db.Extension.json; Db.Extension.fts; Db.Extension.vector ]
      |> ladybug_ok "ensure extensions";
      Db.ensure_extensions conn
        [ Db.Extension.json; Db.Extension.fts; Db.Extension.vector ]
      |> ladybug_ok "ensure extensions twice";
      let loaded =
        Db.Connection.loaded_extensions conn |> eta_ok "loaded extensions"
        |> List.map (fun (extension : Db.Extension.loaded) ->
               String.lowercase_ascii extension.name)
      in
      List.iter
        (fun name ->
          Alcotest.(check bool) (name ^ " loaded") true
            (List.exists (String.equal name) loaded))
        [ "json"; "fts"; "vector" ])

let test_connection_smoke () =
  with_connection (fun conn ->
      Db.ensure_extensions conn [ Db.Extension.json; Db.Extension.fts; Db.Extension.vector ]
      |> ladybug_ok "ensure extensions";
      Db.Connection.exec conn
        "CREATE NODE TABLE Foo(id STRING PRIMARY KEY, name STRING)"
      |> eta_ok "create node table";
      Db.Connection.exec conn "CREATE REL TABLE Bar(FROM Foo TO Foo)"
      |> eta_ok "create relationship table";
      Db.Connection.exec
        ~params:[ Db.Param.string "id" "a"; Db.Param.string "name" "Ada" ]
        conn "CREATE (:Foo {id: $id, name: $name})"
      |> eta_ok "insert parameterized node";
      let query =
        Db.Query.(
          match_ (Db.Pattern.node ~as_:"f" ~labels:[ "Foo" ] ())
          |> returning [ "f.name" ] ~decode:Db.Decode.(string "f.name"))
      in
      Alcotest.(check (list string)) "query result" [ "Ada" ]
        (Db.Connection.query conn query |> eta_ok "query");
      let rollback =
        Db.Connection.transaction conn (fun conn ->
            match
              Db.Connection.exec conn
                "CREATE (:Foo {id: 'rollback', name: 'Rollback'})"
            with
            | Error _ as error -> error
            | Ok () -> Error (Eta_ladybug.Invalid_value "rollback probe"))
      in
      (match rollback with
      | Error (Eta_ladybug.Invalid_value "rollback probe") -> ()
      | Error error ->
          Alcotest.failf "unexpected rollback error: %a" Eta_ladybug.pp_error error
      | Ok () -> Alcotest.fail "rollback transaction unexpectedly committed");
      let rollback_query =
        Db.Query.(
          match_
            (Db.Pattern.node ~as_:"f" ~labels:[ "Foo" ]
               ~props:[ ("id", "id") ] ())
          |> with_params [ Db.Param.string "id" "rollback" ]
          |> returning [ "f.name" ] ~decode:Db.Decode.(string "f.name"))
      in
      Alcotest.(check (list string)) "rolled back" []
        (Db.Connection.query conn rollback_query |> eta_ok "rollback query"))

let test_pool_smoke () =
  if require_ladybug_available () then
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let db = Db.Database.open_memory () |> eta_ok "open memory database" in
    Fun.protect
      ~finally:(fun () -> ignore (Db.Database.close db))
      (fun () ->
        let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
        let blocking_pool =
          Eta_blocking.Pool.create ~name:"nema-ladybug-test"
            {
              max_threads = 2;
              max_queued = 8;
              queue_policy = Eta_blocking.Pool.Wait;
              shutdown_policy = Eta_blocking.Pool.Drain;
            }
        in
        let timeout = Eta.Duration.ms 1_000 in
        let query =
          Db.Query.(
            match_ (Db.Pattern.node ~as_:"f" ~labels:[ "PoolFoo" ] ())
            |> returning [ "f.name" ] ~decode:Db.Decode.(string "f.name"))
        in
        let program =
          Db.Pool.create ~blocking_pool ~max_size:1 db
          |> Eta.Effect.bind (fun pool ->
                 Db.Pool.transaction ~blocking_pool ~timeout pool (fun conn ->
                     match
                       Db.Connection.exec conn
                         "CREATE NODE TABLE PoolFoo(id STRING PRIMARY KEY, name STRING)"
                     with
                     | Error _ as error -> error
                     | Ok () ->
                         Db.Connection.exec conn
                           "CREATE (:PoolFoo {id: 'p', name: 'Pooled'})")
                 |> Eta.Effect.bind (fun () ->
                        Db.Pool.query ~blocking_pool ~timeout pool query)
                 |> Eta.Effect.bind (fun rows ->
                        let stats = Db.Pool.stats pool in
                        Db.Pool.shutdown pool
                        |> Eta.Effect.bind (fun () ->
                               Eta_blocking.Pool.shutdown blocking_pool
                               |> Eta.Effect.map (fun () -> (stats.Eta.Pool.opened, rows)))))
        in
        match Eta.Runtime.run rt program with
        | Eta.Exit.Ok (opened, rows) ->
            Alcotest.(check bool) "pool opened" true (opened >= 1);
            Alcotest.(check (list string)) "pool query" [ "Pooled" ] rows
        | Eta.Exit.Error error ->
            Alcotest.failf "pool smoke failed: %a"
              (Eta.Cause.pp pp_pool_error) error)

let test_open_fresh_and_reopen () =
  if require_ladybug_available () then
    let path = temp_path "fresh" in
    let config = config_with_dimensions 4 in
    let conn = open_fresh ~path ~embedding_config:config |> ladybug_ok "open fresh" in
    close_conn conn;
    let conn = open_vault ~path ~embedding_config:config |> ladybug_ok "open vault" in
    let rows =
      Db.Connection.query conn
        (Db.Query.raw
           ~cypher:
             "MATCH (m:Meta) RETURN m.schema_version, m.embedding_dimensions, m.embedding_config_hash, m.index_rules_hash"
           ~decode:
             Db.Decode.(
               tuple2
                 (tuple3 (int "m.schema_version") (int "m.embedding_dimensions")
                    (string "m.embedding_config_hash"))
                 (string "m.index_rules_hash"))
           ())
      |> eta_ok "read meta"
    in
    close_conn conn;
    Alcotest.(check (list (pair (triple int64 int64 string) string)))
      "meta"
      [
        ((Int64.of_int Schema.schema_version, 4L, config.hash), index_rules_hash);
      ]
      rows

let test_open_vault_rejects_dimension_mismatch () =
  if require_ladybug_available () then
    let path = temp_path "dimension-mismatch" in
    let conn =
      open_fresh ~path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    close_conn conn;
    (match open_vault ~path ~embedding_config:(config_with_dimensions 8) with
    | Error (Db.Schema_mismatch message) ->
        Alcotest.(check bool) "message mentions rebuild" true
          (string_contains_substring "nema rebuild" message);
        Alcotest.(check bool) "message mentions dimensions" true
          (string_contains_substring "embedding_dimensions" message)
    | Error error -> Alcotest.failf "unexpected error: %a" Db.pp_error error
    | Ok conn ->
        close_conn conn;
        Alcotest.fail "dimension mismatch unexpectedly opened");
    match open_vault ~path ~embedding_config:(config_with_model "other-model") with
    | Error (Db.Schema_mismatch message) ->
        Alcotest.(check bool) "message mentions rebuild" true
          (string_contains_substring "nema rebuild" message);
        Alcotest.(check bool) "message mentions embedding config" true
          (string_contains_substring "embedding_config_hash" message)
    | Error error -> Alcotest.failf "unexpected error: %a" Db.pp_error error
    | Ok conn ->
        close_conn conn;
        Alcotest.fail "embedding config mismatch unexpectedly opened"

let test_open_vault_rejects_schema_version_mismatch () =
  if require_ladybug_available () then
    let path = temp_path "schema-mismatch" in
    let conn =
      open_fresh ~path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    Db.Connection.exec conn "MATCH (m:Meta) DELETE m" |> eta_ok "delete meta";
    Db.Connection.exec conn
      "CREATE (:Meta {schema_version: 999, embedding_provider: 'openrouter', embedding_model: 'stub', embedding_dimensions: 4, embedding_document_input_type: 'search_document', embedding_query_input_type: 'search_query', embedding_payload_version: 1, embedding_config_hash: 'hash', index_rules_hash: 'rules'})"
    |> eta_ok "insert mismatched meta";
    close_conn conn;
    match open_vault ~path ~embedding_config:(config_with_dimensions 4) with
    | Error (Db.Schema_mismatch message) ->
        Alcotest.(check bool) "message mentions schema_version" true
          (string_contains_substring "schema_version" message)
    | Error error -> Alcotest.failf "unexpected error: %a" Db.pp_error error
    | Ok conn ->
        close_conn conn;
        Alcotest.fail "schema mismatch unexpectedly opened"

let test_open_vault_rejects_missing_meta () =
  if require_ladybug_available () then
    let path = temp_path "missing-meta" in
    let conn =
      open_fresh ~path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    Db.Connection.exec conn "MATCH (m:Meta) DELETE m" |> eta_ok "delete meta";
    close_conn conn;
    match open_vault ~path ~embedding_config:(config_with_dimensions 4) with
    | Error (Db.Schema_mismatch message) ->
        Alcotest.(check bool) "message mentions missing Meta" true
          (string_contains_substring "missing Meta row" message)
    | Error error -> Alcotest.failf "unexpected error: %a" Db.pp_error error
    | Ok conn ->
        close_conn conn;
        Alcotest.fail "missing Meta unexpectedly opened"

let run_index_effect effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt effect with
  | Eta.Exit.Ok value -> value
  | Eta.Exit.Error error ->
      Alcotest.failf "index effect failed: %a"
        (Eta.Cause.pp Indexer.pp_error) error

let run_index_exits_with_error effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt effect with
  | Eta.Exit.Ok _ -> false
  | Eta.Exit.Error _ -> true

let index_error_message effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt effect with
  | Eta.Exit.Ok _ -> Alcotest.fail "expected error"
  | Eta.Exit.Error error ->
      Format.asprintf "%a" (Eta.Cause.pp Indexer.pp_error) error

let int_query conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(int "count") ())
  |> eta_ok cypher
  |> function
  | [ value ] -> value
  | _ -> Alcotest.fail ("unexpected count: " ^ cypher)

let string_query conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(string "value") ())
  |> eta_ok cypher
  |> function
  | [ value ] -> value
  | _ -> Alcotest.fail ("unexpected string: " ^ cypher)

let test_index_file_structural_smoke () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-index-%d-%f" (Unix.getpid ()) (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
	    let note_path = Filename.concat vault "note.md" in
	    write_file note_path
	      (note_with_frontmatter "title: Indexed Note\n"
	         "# Heading\nParagraph #tag [[Target]] [[note#Heading]] [[note#^block]] ![[Embed]] ^block\n");
	    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
	    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
	    Alcotest.(check int64) "note count" 3L
	      (int_query conn "MATCH (n:Note) RETURN count(n) AS count");
	    Alcotest.(check int64) "indexed note" 1L
	      (int_query conn "MATCH (n:Note {id: 'note'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "section count" 2L
	      (int_query conn "MATCH (s:Section) RETURN count(s) AS count");
	    Alcotest.(check int64) "heading section" 1L
	      (int_query conn
	         "MATCH (s:Section {id: 'note#1', level: 1, heading: 'Heading', heading_id: 'heading'}) RETURN count(s) AS count");
	    Alcotest.(check int64) "section parent edge" 1L
	      (int_query conn
	         "MATCH (:Section {id: 'note#1'})-[r:ParentSection]->(:Section {id: 'note#0'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "block count" 1L
	      (int_query conn "MATCH (b:Block) RETURN count(b) AS count");
	    Alcotest.(check int64) "has block" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'note'})-[r:HasBlock]->(:Block {id: 'note^block'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "tag count" 1L
	      (int_query conn "MATCH (t:Tag {name: 'tag'}) RETURN count(t) AS count");
	    Alcotest.(check int64) "section target edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'note'})-[r:LinksToSection]->(:Section {id: 'note#1'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "block target edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'note'})-[r:LinksToBlock]->(:Block {id: 'note^block'}) RETURN count(r) AS count");
	    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
	    Alcotest.(check int64) "idempotent indexed note" 1L
	      (int_query conn "MATCH (n:Note {id: 'note'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "idempotent has section" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'note'})-[r:HasSection]->(:Section {id: 'note#0'}) RETURN count(r) AS count");
	    write_file note_path (note "Plain replacement\n");
	    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
	    Alcotest.(check int64) "stale heading removed" 0L
	      (int_query conn "MATCH (s:Section {id: 'note#1'}) RETURN count(s) AS count");
	    Alcotest.(check int64) "stale block removed" 0L
	      (int_query conn "MATCH (b:Block {id: 'note^block'}) RETURN count(b) AS count");
	    Alcotest.(check int64) "stale tag edge removed" 0L
	      (int_query conn
	         "MATCH (:Note {id: 'note'})-[r:Tagged]->(:Tag {name: 'tag'}) RETURN count(r) AS count");
	    let duplicate_path = Filename.concat vault "duplicate.md" in
	    write_file duplicate_path (note_with_frontmatter "id: note\n" "Duplicate\n");
		    Alcotest.(check bool) "duplicate frontmatter id fails loudly" true
		      (run_index_exits_with_error
		         (Indexer.index_file conn ~vault:(vault_record vault) ~path:duplicate_path));
		    let outside_path = Filename.concat (Filename.get_temp_dir_name ()) "outside.md" in
		    write_file outside_path "Outside\n";
		    Alcotest.(check bool) "outside vault path fails loudly" true
		      (run_index_exits_with_error
		         (Indexer.index_file conn ~vault:(vault_record vault) ~path:outside_path));
		    close_conn conn

let test_index_file_empty_and_frontmatter_only_sections () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-empty-sections-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let empty_path = Filename.concat vault "empty.md" in
    let frontmatter_path = Filename.concat vault "frontmatter-only.md" in
    write_file empty_path (note "");
    write_file frontmatter_path (note_with_frontmatter "title: Metadata\n" "");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:empty_path);
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:frontmatter_path);
    Alcotest.(check int64) "empty file section" 1L
      (int_query conn
         "MATCH (s:Section {id: 'empty#0', level: 0, text: ''}) RETURN count(s) AS count");
    Alcotest.(check int64) "frontmatter-only section" 1L
      (int_query conn
         "MATCH (s:Section {id: 'frontmatter-only#0', level: 0, text: ''}) RETURN count(s) AS count");
    close_conn conn

let test_wikilinks_resolve_frontmatter_id_targets () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-link-resolve-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
	    let db_path = Filename.concat vault "db" in
	    let target_path = Filename.concat vault "target.md" in
	    let markdown_target_path = Filename.concat vault "markdown-only.md" in
	    let encoded_target_path = Filename.concat vault "My Note.md" in
	    let source_path = Filename.concat vault "source.md" in
	    let nested_source_path = Filename.concat vault "nested/source.md" in
	    mkdir_p (Filename.concat vault "folder");
	    mkdir_p (Filename.concat vault "longer");
	    mkdir_p (Filename.concat vault "scoped");
	    mkdir_p (Filename.concat vault "nested");
	    write_file target_path
	      (note_with_frontmatter "id: target-id\ntitle: Frontmatter Display Title\n"
	         "# Heading\nTarget body ^tb\n## Heading\nDuplicate heading\n");
	    write_file markdown_target_path
	      (note "# Md Heading\nMarkdown-only body ^mb\n");
	    write_file encoded_target_path
	      (note "# Encoded Heading\nEncoded target body ^space-id\n");
	    write_file (Filename.concat vault "list.md") (note "- item ^li\n");
	    write_file (Filename.concat vault "Alias.md") (note "# Filename Wins\nBody\n");
	    write_file (Filename.concat vault "aliased.md")
	      (note_with_frontmatter "aliases: [alias]\n" "# Alias Note\nBody\n");
	    write_file (Filename.concat vault "scoped/path.md")
	      (note_with_frontmatter "aliases: [Path Alias]\n" "# Path Title\nBody\n");
	    write_file (Filename.concat vault "nested/sibling.md")
	      (note "# Nested Sibling\nBody\n");
	    write_file (Filename.concat vault "longer/note.md") (note "# Long Note\nBody\n");
	    write_file (Filename.concat vault "folder/note.md") (note "# Folder Note\nBody\n");
	    write_file (Filename.concat vault "Case.md") (note "# Case Note\nBody\n");
	    write_file source_path
		      (note "# Source\nSelf block ^self\n\nSee [[target]] [[Heading]] [[Frontmatter Display Title]] [[target#Heading]] [[target#^tb]] [[#Source]] [[#^self]] [[list#^li]] [[alias]] [[note]] [[folder/note]] [[longer/note]] [[case]] [[scoped/Path Alias]] [[scoped/Path Title]] [[../etc/passwd]] [[/tmp/outside]] [[C:\\\\outside]] [[\\\\\\\\server\\\\share]] [md](markdown-only.md) [md section](markdown-only.md#Md Heading) [md block](markdown-only.md#^mb) [encoded](My%20Note.md) [encoded section](My%20Note.md#Encoded%20Heading) [encoded block](My%20Note.md#^space%2Did) [self md section](#Source) [external](https://example.com) [asset](image.png)\n");
	    write_file nested_source_path
	      (note "# Nested Source\n[sibling](sibling.md) [dot](./sibling.md) [parent](../markdown-only.md) [escape](../../outside.md)\n");
	    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
	    List.iter
	      (fun path -> run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path))
	      [
	        target_path;
	        markdown_target_path;
	        encoded_target_path;
	        Filename.concat vault "list.md";
	        Filename.concat vault "Alias.md";
	        Filename.concat vault "aliased.md";
	        Filename.concat vault "scoped/path.md";
	        Filename.concat vault "nested/sibling.md";
	        Filename.concat vault "longer/note.md";
	        Filename.concat vault "folder/note.md";
	        Filename.concat vault "Case.md";
	        source_path;
	        nested_source_path;
	      ];
    Alcotest.(check int64) "link resolved to target id" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'target-id'}) RETURN count(r) AS count");
    Alcotest.(check int64) "h1 title does not leave ghost" 0L
      (int_query conn
         "MATCH (n:Note {id: 'Heading', state: 'unresolved'}) RETURN count(n) AS count");
    Alcotest.(check int64) "frontmatter title is not link title fallback" 1L
      (int_query conn
         "MATCH (n:Note {id: 'Frontmatter Display Title', state: 'unresolved'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "heading resolved to target id section" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {id: 'target-id#1'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "duplicate heading does not create extra section edges" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {note_id: 'target-id'}) RETURN count(r) AS count");
    Alcotest.(check int64) "block resolved to target id block" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksToBlock]->(:Block {id: 'target-id^tb'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "current note section fragment resolves to source" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {id: 'source#1'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "current note block fragment resolves to source" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToBlock]->(:Block {id: 'source^self'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "list item block id indexed" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToBlock]->(:Block {id: 'list^li'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "no path-id ghost for resolved target" 0L
	      (int_query conn
	         "MATCH (n:Note {id: 'target', state: 'unresolved'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "filename beats alias case-insensitively" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'Alias'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "shortest alphabetical filename match" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'folder/note'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "path prefix narrows filename match" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'longer/note'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "filename match is case-insensitive" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'Case'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "path-scoped alias and title match use basename" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'scoped/path'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "markdown link resolves to note edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'markdown-only'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "markdown heading fragment resolves to section edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {id: 'markdown-only#1'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "markdown block fragment resolves to block edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToBlock]->(:Block {id: 'markdown-only^mb'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "percent-encoded markdown link resolves to note edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'My Note'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "percent-encoded markdown heading resolves to section edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {id: 'My Note#1'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "percent-encoded markdown block resolves to block edge" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToBlock]->(:Block {id: 'My Note^space-id'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "percent-encoded markdown link does not leave ghost" 0L
	      (int_query conn
	         "MATCH (n:Note {id: 'My%20Note', state: 'unresolved'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "same-note markdown fragment resolves to source section" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {id: 'source#1'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "external markdown link does not create ghost" 0L
	      (int_query conn
	         "MATCH (n:Note {id: 'https://example.com', state: 'unresolved'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "asset markdown link does not create ghost" 0L
	      (int_query conn
	         "MATCH (n:Note {id: 'image.png', state: 'unresolved'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "markdown sibling link resolves relative to source" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'nested/source'})-[r:LinksTo]->(:Note {id: 'nested/sibling'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "markdown parent link resolves inside workspace" 1L
	      (int_query conn
	         "MATCH (:Note {id: 'nested/source'})-[r:LinksTo]->(:Note {id: 'markdown-only'}) RETURN count(r) AS count");
	    Alcotest.(check int64) "escaping markdown link does not create ghost" 0L
	      (int_query conn
	         "MATCH (n:Note {id: '../../outside', state: 'unresolved'}) RETURN count(n) AS count");
	    Alcotest.(check int64) "relative escape ghost rejected" 0L
	      (int_query conn
	         "MATCH (n:Note {id: '../etc/passwd'}) RETURN count(n) AS count");
		    Alcotest.(check int64) "absolute ghost rejected" 0L
		      (int_query conn "MATCH (n:Note {id: '/tmp/outside'}) RETURN count(n) AS count");
		    Alcotest.(check int64) "windows drive ghost rejected" 0L
		      (int_query conn "MATCH (n:Note {id: 'C:\\\\outside'}) RETURN count(n) AS count");
		    Alcotest.(check int64) "windows UNC ghost rejected" 0L
		      (int_query conn "MATCH (n:Note {id: '\\\\\\\\server\\\\share'}) RETURN count(n) AS count");
		    write_file target_path
		      (note_with_frontmatter "id: target-id\ntitle: Frontmatter Display Title\n"
		         "# Heading\nRetitled body ^tb\n");
		    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
		    Alcotest.(check int64) "incoming section edge survives target reindex" 1L
		      (int_query conn
		         "MATCH (:Note {id: 'source'})-[r:LinksToSection]->(:Section {note_id: 'target-id', heading: 'Heading'}) RETURN count(r) AS count");
		    Alcotest.(check int64) "incoming block edge survives target reindex" 1L
		      (int_query conn
		         "MATCH (:Note {id: 'source'})-[r:LinksToBlock]->(:Block {note_id: 'target-id', block_id: 'tb'}) RETURN count(r) AS count");
		    close_conn conn

let test_multiple_late_fragment_links_same_target_survive () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-fragments-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let source_path = Filename.concat vault "source.md" in
    let target_path = Filename.concat vault "target.md" in
    write_file source_path (note "[[target#A]] [[target#B]]\n");
    write_file target_path (note "# A\na\n# B\nb\n");
    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    Alcotest.(check int64) "two section fragment edges" 2L
      (int_query conn
         "MATCH (:Note {id:'source'})-[:LinksToSection]->(:Section {note_id:'target'}) RETURN count(*) AS count");
    close_conn conn

let test_incoming_fragment_edges_survive_target_id_change () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-id-change-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let target_path = Filename.concat vault "target.md" in
    let source_path = Filename.concat vault "source.md" in
    write_file target_path
      (note_with_frontmatter "id: old\n" "# H\nbody ^b\n");
    write_file source_path (note "[[target#H]] [[target#^b]]\n");
    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    write_file target_path
      (note_with_frontmatter "id: new\n" "# H\nbody ^b\n");
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    Alcotest.(check int64) "section edge retargeted" 1L
      (int_query conn
         "MATCH (:Note {id:'source'})-[:LinksToSection]->(:Section {note_id:'new', heading:'H'}) RETURN count(*) AS count");
    Alcotest.(check int64) "block edge retargeted" 1L
      (int_query conn
         "MATCH (:Note {id:'source'})-[:LinksToBlock]->(:Block {note_id:'new', block_id:'b'}) RETURN count(*) AS count");
    close_conn conn

let test_note_metadata_and_alias_resolution () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-metadata-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let target_path = Filename.concat vault "meta.md" in
    let source_path = Filename.concat vault "source.md" in
    write_file target_path
      (note_with_frontmatter
         "id: meta-id\ntitle: Metadata Note\ncreated: 2026-05-29T10:11:12\naliases: [Alias One, Alias Two]\ntags: [project/work]\n"
         "# Metadata Note\nfield:: value #area/one\nfield:: second\n");
    write_file source_path (note "# Source\n[[Alias One]] [[Metadata Note]]\n");
    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    Alcotest.(check int64) "alias persisted" 1L
      (int_query conn
         "MATCH (n:Note {id: 'meta-id'}) WHERE list_contains(n.aliases, 'Alias One') RETURN count(n) AS count");
    Alcotest.(check int64) "created persisted" 1L
      (int_query conn
         "MATCH (n:Note {id: 'meta-id'}) WHERE n.created IS NOT NULL RETURN count(n) AS count");
    Alcotest.(check int64) "frontmatter persisted" 1L
      (int_query conn
         "MATCH (n:Note {id: 'meta-id'}) WHERE n.frontmatter IS NOT NULL RETURN count(n) AS count");
    Alcotest.(check int64) "inline fields persisted" 1L
      (int_query conn
         "MATCH (n:Note {id: 'meta-id'}) WHERE n.inline_fields IS NOT NULL RETURN count(n) AS count");
    Alcotest.(check int64) "frontmatter tag source persisted" 1L
      (int_query conn
         "MATCH (:Note {id: 'meta-id'})-[r:Tagged {source: 'frontmatter'}]->(:Tag {name: 'project/work', parent: 'project'}) RETURN count(r) AS count");
    Alcotest.(check int64) "inline tag parent persisted" 1L
      (int_query conn
         "MATCH (:Note {id: 'meta-id'})-[r:Tagged {source: 'inline'}]->(:Tag {name: 'area/one', parent: 'area'}) RETURN count(r) AS count");
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    Alcotest.(check int64) "alias link resolved" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'meta-id'}) RETURN count(r) AS count");
    close_conn conn

let test_frontmatter_kind_fields_and_relations () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-frontmatter-rel-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let dep_path = Filename.concat vault "dep.md" in
    let epic_path = Filename.concat vault "epic.md" in
    let task_path = Filename.concat vault "task.md" in
    write_file dep_path (note "# Dependency\n");
    write_file epic_path "---\nkind: epic\n---\n# Epic\n";
    write_file task_path
      "---\nkind: task\nstatus: open\ndepends_on: [\"[[Dependency]]\"]\nepic: \"[[Epic]]\"\n---\n# Task\n";
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    List.iter
      (fun path -> run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path))
      [ dep_path; epic_path; task_path ];
    Alcotest.(check int64) "task kind stored" 1L
      (int_query conn
         "MATCH (n:Note {id: 'task', kind: 'task'}) RETURN count(n) AS count");
    Alcotest.(check string) "status column stored" "open"
      (string_query conn
         "MATCH (n:Note {id: 'task'}) RETURN n.status AS value");
    Alcotest.(check int64) "status not duplicated to NoteField" 0L
      (int_query conn
         "MATCH (:Note {id: 'task'})-[:HasField]->(:NoteField {key: 'status'}) RETURN count(*) AS count");
    Alcotest.(check int64) "depends_on relation" 1L
      (int_query conn
         "MATCH (:Note {id: 'task'})-[r:depends_on {field: 'depends_on', path: 'depends_on[0]'}]->(:Note {id: 'dep'}) RETURN count(r) AS count");
    Alcotest.(check int64) "epic relation" 1L
      (int_query conn
         "MATCH (:Note {id: 'task'})-[r:part_of {field: 'epic', path: 'epic'}]->(:Note {id: 'epic'}) RETURN count(r) AS count");
    close_conn conn

let test_ghost_notes_promote_to_real_metadata_target () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-ghost-promote-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let source_path = Filename.concat vault "source.md" in
    let target_path = Filename.concat vault "target.md" in
    write_file source_path (note "# Source\n[[Alias One]] [[Metadata Note]] [[target]]\n");
    write_file target_path
      (note_with_frontmatter "id: meta-id\ntitle: Metadata Note\naliases: [Alias One]\n" "# Body\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    Alcotest.(check int64) "ghost alias exists before target" 1L
      (int_query conn
         "MATCH (n:Note {id: 'Alias One', state: 'unresolved'}) RETURN count(n) AS count");
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    Alcotest.(check int64) "alias ghost removed" 0L
      (int_query conn
         "MATCH (n:Note {id: 'Alias One', state: 'unresolved'}) RETURN count(n) AS count");
    Alcotest.(check int64) "title ghost removed" 0L
      (int_query conn
         "MATCH (n:Note {id: 'Metadata Note', state: 'unresolved'}) RETURN count(n) AS count");
    Alcotest.(check int64) "path ghost removed" 0L
      (int_query conn
         "MATCH (n:Note {id: 'target', state: 'unresolved'}) RETURN count(n) AS count");
    Alcotest.(check int64) "ghost links redirected to canonical note" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'meta-id'}) RETURN count(r) AS count");
    close_conn conn

let test_relation_edges_preserved_on_ghost_promote () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-relation-promote-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let task_path = Filename.concat vault "task.md" in
    let epic_path = Filename.concat vault "epic.md" in
    write_file task_path
      "---\nkind: task\nstatus: open\nepic: \"[[dep]]\"\n---\n# Task\n";
    write_file epic_path
      "---\nkind: epic\nid: dep-id\n---\n# Dep\n";
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:task_path);
    Alcotest.(check int64) "ghost target exists before epic" 1L
      (int_query conn
         "MATCH (n:Note {id: 'dep', state: 'unresolved'}) RETURN count(n) AS count");
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:epic_path);
    Alcotest.(check int64) "ghost removed after epic indexed" 0L
      (int_query conn
         "MATCH (n:Note {id: 'dep', state: 'unresolved'}) RETURN count(n) AS count");
    Alcotest.(check int64) "configured relation redirected to canonical id" 1L
      (int_query conn
         "MATCH (:Note {id:'task'})-[r:part_of]->(:Note {id:'dep-id'}) RETURN count(r) AS count");
    close_conn conn

let test_invalid_planned_candidate_does_not_suppress_ghost () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-invalid-candidate-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let bad_path = Filename.concat vault "bad.md" in
    let source_path = Filename.concat vault "source.md" in
    write_file bad_path "---\nkind: nope\n---\n# Bad\n";
    write_file source_path (note "[[bad]]\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let vault_record = { Vault.root = vault; config = Config.default } in
    let summary =
      run_index_effect (Indexer.index_vault conn ~vault:vault_record ~force:true)
    in
    Alcotest.(check int) "one failed file" 1 summary.files_failed;
    Alcotest.(check int64) "bad is unresolved ghost, not partial indexed target"
      1L
      (int_query conn
         "MATCH (n:Note {id:'bad', state:'unresolved'}) RETURN count(n) AS count");
    close_conn conn

let test_section_resolution_normalizes_unicode () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-section-unicode-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let target_path = Filename.concat vault "target.md" in
    let source_path = Filename.concat vault "source.md" in
    write_file target_path (note "# Cafe\u{0301}\nbody\n");
    write_file source_path (note "[[target#Café]]\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    Alcotest.(check int64) "unicode-equivalent heading edge" 1L
      (int_query conn
         "MATCH (:Note {id:'source'})-[:LinksToSection]->(:Section {note_id:'target'}) RETURN count(*) AS count");
    close_conn conn

let test_index_vault_resolves_planned_later_targets () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-planned-target-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    write_file (Filename.concat vault "a.md")
      (note "# Source\n[[b]] [[b#Heading]] [[b#^block]]\n");
    write_file (Filename.concat vault "b.md")
      (note_with_frontmatter "title: Display Only\n" "# Heading\nBody ^block\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let vault_record = { Vault.root = vault; config = Config.default } in
    let summary = run_index_effect (Indexer.index_vault conn ~vault:vault_record ~force:true) in
    Alcotest.(check int) "planned files indexed" 2 summary.files_indexed;
    Alcotest.(check int64) "planned note edge" 1L
      (int_query conn
         "MATCH (:Note {id: 'a'})-[r:LinksTo]->(:Note {id: 'b'}) RETURN count(r) AS count");
    Alcotest.(check int64) "planned section edge" 1L
      (int_query conn
         "MATCH (:Note {id: 'a'})-[r:LinksToSection]->(:Section {id: 'b#1'}) RETURN count(r) AS count");
    Alcotest.(check int64) "planned block edge" 1L
      (int_query conn
         "MATCH (:Note {id: 'a'})-[r:LinksToBlock]->(:Block {id: 'b^block'}) RETURN count(r) AS count");
    close_conn conn

let test_fresh_sources_reconciled_after_target_alias_removed () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-alias-remove-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    write_file (Filename.concat vault "target.md")
      (note_with_frontmatter "id: target\ntitle: Target\naliases: [Old]\n" "# Target\nBody\n");
    write_file (Filename.concat vault "source.md")
      (note_with_frontmatter "id: source\n" "# Source\n[[Old]]\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let vault_record = { Vault.root = vault; config = Config.default } in
    let summary =
      run_index_effect (Indexer.index_vault conn ~vault:vault_record ~force:true)
    in
    Alcotest.(check int) "initial files indexed" 2 summary.files_indexed;
    Alcotest.(check int64) "source links to target via alias" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[:LinksTo]->(:Note {id: 'target'}) RETURN count(*) AS count");
    write_file (Filename.concat vault "target.md")
      (note_with_frontmatter "id: target\ntitle: Target\n" "# Target\nBody\n");
    let summary =
      run_index_effect (Indexer.index_vault conn ~vault:vault_record ~force:false)
    in
    Alcotest.(check int) "changed target indexed" 1 summary.files_indexed;
    Alcotest.(check int) "fresh source skipped" 1 summary.files_skipped;
    Alcotest.(check int64) "stale alias link removed after reconcile" 0L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[:LinksTo]->(:Note {id: 'target'}) RETURN count(*) AS count");
    close_conn conn

let test_index_vault_incomplete_scan_preserves_notes () =
  if require_ladybug_available () then (
    let root =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-scan-incomplete-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    let vault_root = Filename.concat root "vault" in
    let notes_dir = Filename.concat vault_root "notes" in
    mkdir_p notes_dir;
    let db_path = Filename.concat root "db" in
    write_file (Filename.concat notes_dir "a.md") (note "# A\nBody\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let vault = vault_record vault_root in
    let summary =
      run_index_effect (Indexer.index_vault conn ~vault ~force:true)
    in
    Alcotest.(check int) "initial files indexed" 1 summary.files_indexed;
    Alcotest.(check int64) "note present after initial index" 1L
      (int_query conn "MATCH (n:Note) RETURN count(n) AS count");
    (* Make the directory holding the note unreadable so the scan cannot
       enumerate it. A partial listing must not be mistaken for deletions. *)
    Unix.chmod notes_dir 0o000;
    let errored =
      run_index_exits_with_error
        (Indexer.index_vault conn ~vault ~force:false)
    in
    Unix.chmod notes_dir 0o755;
    Alcotest.(check bool) "incomplete scan aborts the index run" true errored;
    Alcotest.(check int64) "note retained after failed scan" 1L
      (int_query conn "MATCH (n:Note) RETURN count(n) AS count");
    close_conn conn)

let test_index_file_rejects_parent_escape () =
  if require_ladybug_available () then (
    let root =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-escape-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    let vault = Filename.concat root "vault" in
    mkdir_p vault;
    let db_path = Filename.concat root "db" in
    (* A markdown file that is a sibling of the vault, reachable only via '..'. *)
    write_file (Filename.concat vault "../outside.md") (note "# Outside\nBody\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let escape = Filename.concat vault "../outside.md" in
    Alcotest.(check bool) "parent-escape path fails loudly" true
      (run_index_exits_with_error
         (Indexer.index_file conn ~vault:(vault_record vault) ~path:escape));
    Alcotest.(check int64) "no note indexed from outside the vault" 0L
      (int_query conn "MATCH (n:Note) RETURN count(n) AS count");
    close_conn conn)

let test_index_file_reindexes_changed_file () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-reindex-file-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = temp_path "reindex-file" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path (note "# Note\n\nold body\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    write_file note_path (note "# Note\n\nnew body\n");
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    Alcotest.(check int64) "one note" 1L
      (int_query conn "MATCH (n:Note {id:'note'}) RETURN count(n) AS count");
    Alcotest.(check int64) "new section text" 1L
      (int_query conn
         "MATCH (s:Section {note_id:'note'}) WHERE s.text CONTAINS 'new body' RETURN count(s) AS count");
    close_conn conn

let test_index_file_rejects_invalid_universal_keys () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-universal-keys-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let id_bool_path = Filename.concat vault "id-bool.md" in
    write_file id_bool_path (note_with_frontmatter "id: true\n" "Body\n");
    let error =
      index_error_message
        (Indexer.index_file conn ~vault:(vault_record vault) ~path:id_bool_path)
    in
    Alcotest.(check bool) "id bool error mentions id must be a string" true
      (string_contains_substring "id must be a string" error);
    let aliases_mixed_path = Filename.concat vault "aliases-mixed.md" in
    write_file aliases_mixed_path
      (note_with_frontmatter "aliases: [Good, false]\n" "Body\n");
    let error =
      index_error_message
        (Indexer.index_file conn ~vault:(vault_record vault)
           ~path:aliases_mixed_path)
    in
    Alcotest.(check bool)
      "aliases mixed error mentions list of strings" true
      (string_contains_substring "aliases must be a list of strings" error);
    let created_bad_path = Filename.concat vault "created-bad.md" in
    write_file created_bad_path
      (note_with_frontmatter "created: yesterday\n" "Body\n");
    let error =
      index_error_message
        (Indexer.index_file conn ~vault:(vault_record vault)
           ~path:created_bad_path)
    in
    Alcotest.(check bool)
      "created bad error mentions valid ISO 8601" true
      (string_contains_substring
         "created must be a valid ISO 8601 date or datetime" error);
    close_conn conn

let test_index_file_symlink_root_stores_canonical_path () =
  if require_ladybug_available () then
    let real_root =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-real-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    let link_root =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-link-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p real_root;
    Unix.symlink real_root link_root;
    let db_path = Filename.concat link_root "db" in
    let note_dir = Filename.concat link_root "dir" in
    let note_path = Filename.concat note_dir "note.md" in
    write_file note_path (note "# Note\nBody\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record link_root) ~path:note_path);
    Alcotest.(check string) "canonical source path"
      (Filename.concat real_root "dir/note.md")
      (string_query conn
         "MATCH (n:Note {id: 'dir/note'}) RETURN n.path AS value");
    close_conn conn;
    Sys.remove note_path;
    Unix.rmdir note_dir;
    Sys.readdir real_root
    |> Array.iter (fun name ->
           let path = Filename.concat real_root name in
           if not (Sys.is_directory path) then Sys.remove path);
    Sys.remove (Filename.concat (Filename.concat real_root ".nema") "lock");
    Unix.rmdir (Filename.concat real_root ".nema");
    Sys.remove link_root;
    Unix.rmdir real_root

let test_reindex_redirects_incoming_links_on_id_change () =
  if require_ladybug_available () then (
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-id-change-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let target_path = Filename.concat vault "target.md" in
    let source_path = Filename.concat vault "source.md" in
    write_file target_path (note_with_frontmatter "id: old\n" "# Target\nBody\n");
    write_file source_path (note "# Source\n[[target]]\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    Alcotest.(check int64) "source links to old canonical id" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'old'}) RETURN count(r) AS count");
    (* Change only the target's canonical id and reindex only the target. *)
    write_file target_path (note_with_frontmatter "id: new\n" "# Target\nBody\n");
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    Alcotest.(check int64) "incoming link redirected to new id" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'new'}) RETURN count(r) AS count");
    Alcotest.(check int64) "no link remains to the old id" 0L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'old'}) RETURN count(r) AS count");
    close_conn conn)

let test_h1_title_resolution () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-h1-resolve-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let target_path = Filename.concat vault "h1.md" in
    let source_path = Filename.concat vault "source.md" in
    write_file target_path (note "# H1 Target\nBody\n");
    write_file source_path (note "# Source\n[[H1 Target]]\n");
    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    Alcotest.(check string) "title from h1" "H1 Target"
      (string_query conn
         "MATCH (n:Note {id: 'h1'}) RETURN n.title AS value");
    Alcotest.(check int64) "h1 link resolved" 1L
      (int_query conn
         "MATCH (:Note {id: 'source'})-[r:LinksTo]->(:Note {id: 'h1'}) RETURN count(r) AS count");
    close_conn conn

let test_index_vault_freshness_and_parse_error () =
  if require_ladybug_available () then
    let vault_root =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-vault-index-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p (Filename.concat vault_root ".nema");
    let db_path = Filename.concat (Filename.concat vault_root ".nema") "db" in
    let good = Filename.concat vault_root "good.md" in
    let bad = Filename.concat vault_root "bad.md" in
    let good_source = note_with_frontmatter "id: frontmatter-id\n" "# Good\nBody\n" in
    write_file good good_source;
    write_file bad "---\nbad line\n---\n";
    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
    let vault = ({ root = vault_root; config = Config.default } : Vault.t) in
    let first = run_index_effect (Indexer.index_vault conn ~vault ~force:false) in
    Alcotest.(check int) "first scanned" 2 first.files_scanned;
    Alcotest.(check int) "first indexed" 1 first.files_indexed;
    Alcotest.(check int) "first failed" 1 first.files_failed;
    let second = run_index_effect (Indexer.index_vault conn ~vault ~force:false) in
    Alcotest.(check int) "second skipped" 1 second.files_skipped;
    Alcotest.(check int) "second failed" 1 second.files_failed;
    let future = Unix.gettimeofday () +. 10.0 in
    Unix.utimes good future future;
    let third = run_index_effect (Indexer.index_vault conn ~vault ~force:false) in
    Alcotest.(check int) "mtime reindexed" 1 third.files_indexed;
    Alcotest.(check int) "mtime failed" 1 third.files_failed;
    Sys.remove good;
    let fourth = run_index_effect (Indexer.index_vault conn ~vault ~force:false) in
    Alcotest.(check int) "deleted file scan count" 1 fourth.files_scanned;
    Alcotest.(check int) "deleted file bad still failed" 1 fourth.files_failed;
    Alcotest.(check int64) "deleted file note cleaned" 0L
      (int_query conn
         "MATCH (n:Note {id: 'frontmatter-id'}) RETURN count(n) AS count");
    close_conn conn

let test_check_vault_reports_drift_without_mutating () =
  if require_ladybug_available () then
    let vault_root =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-vault-drift-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p (Filename.concat vault_root ".nema");
    let db_path = Filename.concat (Filename.concat vault_root ".nema") "db" in
    let a_path = Filename.concat vault_root "a.md" in
    let b_path = Filename.concat vault_root "b.md" in
    write_file a_path (note "# A\nBody A\n");
    write_file b_path (note "# B\nBody B\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    let vault = ({ root = vault_root; config = Config.default } : Vault.t) in
    let drift = run_index_effect (Indexer.check_vault conn ~vault) in
    Alcotest.(check int) "initial scanned" 2 drift.files_scanned;
    Alcotest.(check int) "initial new" 2 drift.files_new;
    Alcotest.(check int) "initial stale" 0 drift.files_changed;
    Alcotest.(check bool) "initial needs sync" true (Indexer.drift_stale drift);
    ignore (run_index_effect (Indexer.index_vault conn ~vault ~force:false));
    let clean = run_index_effect (Indexer.check_vault conn ~vault) in
    Alcotest.(check int) "clean current" 2 clean.files_current;
    Alcotest.(check bool) "clean needs no sync" false (Indexer.drift_stale clean);
    write_file a_path (note "# A\nChanged body\n");
    Sys.remove b_path;
    let drift = run_index_effect (Indexer.check_vault conn ~vault) in
    Alcotest.(check int) "changed scanned" 1 drift.files_scanned;
    Alcotest.(check int) "changed files" 1 drift.files_changed;
    Alcotest.(check int) "deleted files" 1 drift.files_deleted;
    Alcotest.(check bool) "changed needs sync" true (Indexer.drift_stale drift);
    Alcotest.(check int64) "check did not delete missing note" 1L
      (int_query conn "MATCH (n:Note {id:'b'}) RETURN count(n) AS count");
    close_conn conn

let test_embed_pending_stub_provider () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-%d-%f" (Unix.getpid ()) (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path (note "# Heading\nBody\n");
	    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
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
	              (List.map
	                 (fun _ -> [ 0.1; 0.2; 0.3; 0.4 ])
	                 payloads));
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
		    write_file note_path (note "# Heading\nChanged body\n");
		    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
		    let summary = run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ()) in
		    Alcotest.(check int) "changed section embedded" 1 summary.sections_embedded;
		    Alcotest.(check int) "provider recalled after text change" 2 !calls;
		    close_conn conn

let test_embed_pending_recreates_missing_vector_index_when_all_sections_skipped () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-index-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path (note "# Heading\nBody\n");
    let embedding_config = config_with_dimensions 4 in
    let conn =
      open_fresh ~path:db_path ~embedding_config |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let calls = ref 0 in
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub-model";
        dimensions = 4;
        config_hash = embedding_config.hash;
        embed =
          (fun payloads ->
            incr calls;
            Eta.Effect.pure
              (List.map (fun _ -> [ 1.0; 0.0; 0.0; 0.0 ]) payloads));
      }
    in
    let first =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "initial embedded" 1 first.sections_embedded;
    Db.Connection.exec conn
      "CALL DROP_VECTOR_INDEX('SectionEmbedding', 'hnsw_section_embedding')"
    |> eta_ok "drop SectionEmbedding vector index";
    let second =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "rerun skipped" 1 second.sections_skipped;
    Alcotest.(check int) "provider not recalled" 1 !calls;
    (match
       Search.vector conn ~embedding_config ~query_vec:[| 1.0; 0.0; 0.0; 0.0 |]
         ~top_k:1
     with
    | Ok (_ :: _) -> ()
    | Ok [] -> Alcotest.fail "vector search returned no results"
    | Error error ->
        Alcotest.failf "vector search failed after embed_pending: %a"
          Search.pp_error error);
    close_conn conn

let test_health_embedding_coverage_excludes_empty_synthetic_sections () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-health-embedding-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "frontmatter-only.md" in
    write_file note_path (note_with_frontmatter "title: Metadata\n" "");
    let embedding_config = config_with_dimensions 4 in
    let conn =
      open_fresh ~path:db_path ~embedding_config |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub-model";
        dimensions = 4;
        config_hash = embedding_config.hash;
        embed =
          (fun payloads ->
            Eta.Effect.pure
              (List.map (fun _ -> [ 1.0; 0.0; 0.0; 0.0 ]) payloads));
      }
    in
    let summary =
      run_index_effect (Indexer.embed_pending conn ~workspace_root:vault provider ())
    in
    Alcotest.(check int) "sections scanned" 0 summary.sections_scanned;
    let total, current =
      Health.section_embedding_coverage conn embedding_config
      |> eta_ok "section embedding coverage"
    in
    Alcotest.(check (pair int int)) "embedding coverage" (0, 0)
      (total, current);
    close_conn conn

let test_embedding_wrong_vector_count_is_atomic_per_batch () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-embed-atomic-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path (note "# A\nBody A\n# B\nBody B\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    let provider : Indexer.embedding_provider =
      {
        model_id = "stub";
        dimensions = 4;
        config_hash = (config_with_dimensions 4).hash;
        embed = (fun _payloads -> Eta.Effect.pure [ [ 0.1; 0.2; 0.3; 0.4 ] ]);
      }
    in
    Alcotest.(check bool) "wrong vector count fails loudly" true
      (run_index_exits_with_error
         (Indexer.embed_pending conn ~workspace_root:vault provider ~batch_size:2 ()));
    Alcotest.(check int64) "no partial section embeddings" 0L
      (int_query conn
         "MATCH (e:SectionEmbedding) RETURN count(e) AS count");
    close_conn conn

let test_search_rrf () =
  let fused =
    Search.rrf
      ~bm25:[ ("b", 10.0); ("a", 8.0) ]
      ~vector:[ ("a", 0.1); ("c", 0.2) ]
      ~top_k:3 ()
  in
  Alcotest.(check (list string)) "rrf order" [ "a"; "b"; "c" ]
    (List.map fst fused);
  let tied =
    Search.rrf ~bm25:[ ("b", 1.0); ("a", 1.0) ] ~vector:[] ~top_k:2 ()
  in
  Alcotest.(check (list string)) "one-list order" [ "b"; "a" ]
    (List.map fst tied);
  let deduped =
    Search.rrf ~bm25:[ ("a", 1.0); ("a", 0.5); ("b", 0.1) ] ~vector:[] ~top_k:2 ()
  in
  Alcotest.(check (list string)) "dedupes within ranked list" [ "a"; "b" ]
    (List.map fst deduped);
  (match List.assoc_opt "b" deduped with
  | Some score ->
      Alcotest.(check (float 0.000001)) "duplicate rows collapse to one rank"
        (1.0 /. 62.0) score
  | None -> Alcotest.fail "expected b in deduped RRF results");
  Alcotest.(check (list string)) "empty rrf" []
    (Search.rrf ~bm25:[] ~vector:[] ~top_k:10 () |> List.map fst)

let test_bm25_query_text () =
  Alcotest.(check (option string)) "blank bm25" None
    (Search.bm25_query_text "  "
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "blank query failed: %a" Search.pp_error error));
  Alcotest.(check (option string)) "quoted literal bm25"
    (Some "\"alpha\" \"AND\" \"tag:\\\"x\\\"\"")
    (Search.bm25_query_text "alpha AND tag:\"x\""
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "literal query failed: %a" Search.pp_error error));
  Alcotest.(check (option string)) "tabs split bm25 terms"
    (Some "\"alpha\" \"beta\"")
    (Search.bm25_query_text "alpha\tbeta"
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "tab query failed: %a" Search.pp_error error));
  (match Search.bm25_query_text "bad\000query" with
   | Error (Search.Invalid_value _) -> ()
   | Error error -> Alcotest.failf "unexpected bm25 error: %a" Search.pp_error error
   | Ok _ -> Alcotest.fail "control-character query was accepted");
  (* DEL (ASCII 0x7F) is also a control character and must be rejected. *)
  let del = String.make 1 (Char.chr 127) in
  match Search.bm25_query_text ("bad" ^ del ^ "query") with
  | Error (Search.Invalid_value _) -> ()
  | Ok _ -> Alcotest.fail "DEL control character accepted"
  | Error error -> Alcotest.failf "%a" Search.pp_error error

let test_heading_breadcrumb () =
  Alcotest.(check string) "breadcrumb"
    "H1 > H2 > H3"
    (Search.heading_breadcrumb [ ""; "H1"; " H2 " ] "H3");
  Alcotest.(check string) "empty breadcrumb" ""
    (Search.heading_breadcrumb [] "")

let index_search_fixture conn vault =
  let files =
    [
      ("b.md", note "# Beta\nBanana carrot ^bb\n");
      ("c.md", note "# C\nEmbedded\n");
      ("d.md", note "# Delta\n[[b]]\n");
      ("e.md", note "# Echo\n[[b#Beta]]\n");
      ("f.md", note "# Foxtrot\n[[b#^bb]]\n");
      ("z.md", note "# Zulu\n[[b]]\n");
      ( "a.md",
        note "# Alpha\nApple banana #fruit [[b]] [[b#Beta]] [[b#^bb]] ![[c]]\n" );
      ("orphan.md", note "# Orphan\nLonely\n");
    ]
  in
  List.iter
    (fun (name, contents) ->
      let path = Filename.concat vault name in
      write_file path contents;
      run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path))
    files

let embed_search_fixture conn ~workspace_root =
  let provider : Indexer.embedding_provider =
    {
      model_id = "stub-model";
      dimensions = 4;
      config_hash = (config_with_dimensions 4).hash;
      embed =
        (fun payloads ->
          Eta.Effect.pure
            (List.map
               (fun payload ->
                 if string_contains_substring "Alpha" payload then
                   [ 1.0; 0.0; 0.0; 0.0 ]
                 else if string_contains_substring "Beta" payload then
                   [ 0.8; 0.2; 0.0; 0.0 ]
                 else [ 0.0; 1.0; 0.0; 0.0 ])
               payloads));
    }
  in
  ignore (run_index_effect (Indexer.embed_pending conn ~workspace_root provider ()))

let test_cypher_helpers () =
  (match Cypher.validate_read_only "MATCH (n:Note) CREATE (:Note {id: 'x'}) RETURN n.id" with
  | Error (Cypher.Mutating_keyword "CREATE") -> ()
  | Error error -> Alcotest.failf "unexpected mutation error: %a" Cypher.pp_error error
  | Ok () -> Alcotest.fail "mutating Cypher unexpectedly accepted");
  (match Cypher.validate_read_only "CALL DROP_FTS_INDEX('Section', 'fts_section_text')" with
  | Error (Cypher.Mutating_keyword "CALL DROP_FTS_INDEX") -> ()
  | Error error -> Alcotest.failf "unexpected mutation error: %a" Cypher.pp_error error
  | Ok () -> Alcotest.fail "CALL DROP_FTS_INDEX unexpectedly accepted");
  (match Cypher.validate_read_only "CALL CREATE_FTS_INDEX('Section', 'fts_section_text', ['text'])" with
  | Error (Cypher.Mutating_keyword "CALL CREATE_FTS_INDEX") -> ()
  | Error error -> Alcotest.failf "unexpected mutation error: %a" Cypher.pp_error error
  | Ok () -> Alcotest.fail "CALL CREATE_FTS_INDEX unexpectedly accepted");
  (match
     Cypher.validate_read_only
       "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', 'word') YIELD node, score RETURN node.id AS id, score"
   with
  | Ok () -> ()
  | Error error ->
      Alcotest.failf "CALL QUERY_FTS_INDEX unexpectedly rejected: %a" Cypher.pp_error
        error);
  (match
     Cypher.validate_read_only
       "MATCH (n:Note) WHERE n.title = 'DROP SET CREATE' RETURN n.id AS id"
   with
  | Ok () -> ()
  | Error error ->
      Alcotest.failf "string literal mutation words unexpectedly rejected: %a"
        Cypher.pp_error error);
  (match
     Cypher.validate_read_only
       "// CREATE in a comment\nMATCH (n:Note) WHERE n.remove IS NULL RETURN n.id AS id /* DELETE */"
   with
  | Ok () -> ()
  | Error error ->
      Alcotest.failf "comment/property mutation words unexpectedly rejected: %a"
        Cypher.pp_error error);
  (match Cypher.validate_read_only "CALL db.CREATE_THING() RETURN 1 AS value" with
  | Error (Cypher.Mutating_keyword "CALL DB.CREATE_THING") -> ()
  | Error error -> Alcotest.failf "unexpected mutating call error: %a" Cypher.pp_error error
  | Ok () -> Alcotest.fail "dotted mutating procedure was accepted");
  List.iter
    (fun (query, expected) ->
      match Cypher.validate_read_only query with
      | Error (Cypher.Mutating_keyword keyword) when keyword = expected -> ()
      | Error error ->
          Alcotest.failf "unexpected error for %S: %a" query Cypher.pp_error error
      | Ok () -> Alcotest.failf "non-read-only statement accepted: %S" query)
    [
      ("ATTACH '/tmp/x.db' AS x (dbtype duckdb)", "ATTACH");
      ("DETACH x", "DETACH");
      ("INSTALL fts", "INSTALL");
      ("LOAD fts", "LOAD");
      ("UNINSTALL fts", "UNINSTALL");
      ("USE x", "USE");
      ("EXPORT DATABASE '/tmp/out'", "EXPORT");
      ("IMPORT DATABASE '/tmp/out'", "IMPORT");
    ];
  List.iter
    (fun query ->
      match Cypher.validate_read_only query with
      | Ok () -> ()
      | Error error ->
          Alcotest.failf "read-only query rejected: %S: %a" query
            Cypher.pp_error error)
    [
      "MATCH (n:Note) RETURN n.id AS id";
      "OPTIONAL MATCH (n:Note) RETURN n.id AS id";
      "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', 'word') YIELD node, \
       score RETURN node.id AS id, score";
    ];
  Alcotest.(check (list string)) "cypher return columns"
    [ "id"; "title" ]
    (Cypher.return_columns
       "MATCH (n:Note) RETURN n.id AS id, n.title AS title ORDER BY title"
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "return parse failed: %a" Cypher.pp_error error));
  Alcotest.(check (list string)) "cypher return ignores comments"
    [ "id" ]
    (Cypher.return_columns
       "// RETURN bogus\nMATCH (n:Note) RETURN n.id AS id /* RETURN bogus */"
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "commented return parse failed: %a" Cypher.pp_error error));
  Alcotest.(check (list string)) "cypher return ignores union in comments"
    [ "id" ]
    (Cypher.return_columns "// UNION\nMATCH (n:Note) RETURN n.id AS id"
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "commented union parse failed: %a" Cypher.pp_error error));
  Alcotest.(check (list string)) "cypher return ignores nested subquery return"
    [ "id" ]
    (Cypher.return_columns
       "CALL { MATCH (n:Note) RETURN n } WITH n RETURN n.id AS id"
    |> Result.fold ~ok:Fun.id ~error:(fun error ->
           Alcotest.failf "subquery return parse failed: %a" Cypher.pp_error error));
  (match Cypher.return_columns "MATCH (n) RETURN *" with
  | Error (Cypher.Unsupported_return _) -> ()
  | Error error -> Alcotest.failf "unexpected RETURN * error: %a" Cypher.pp_error error
  | Ok _ -> Alcotest.fail "RETURN * unexpectedly accepted");
  (match Cypher.return_columns "MATCH (n) RETURN n.id" with
  | Error (Cypher.Unsupported_return _) -> ()
  | Error error -> Alcotest.failf "unexpected unaliased expression error: %a" Cypher.pp_error error
  | Ok _ -> Alcotest.fail "unaliased expression unexpectedly accepted");
  (match Cypher.return_columns "MATCH (n) RETURN n.id AS id UNION MATCH (m) RETURN m.id AS id" with
  | Error (Cypher.Unsupported_return _) -> ()
  | Error error -> Alcotest.failf "unexpected UNION error: %a" Cypher.pp_error error
  | Ok _ -> Alcotest.fail "UNION unexpectedly accepted")

let test_link_candidate_resolution () =
  let candidate id relative_path title aliases =
    {
      Private.Indexer_link_resolver.id;
      relative_path;
      filename = Filename.basename relative_path;
      title;
      aliases;
    }
  in
  let candidates =
    [
      candidate "alpha/zettel" "alpha/zettel.md" "Shared" [];
      candidate "beta/deep/zettel" "beta/deep/zettel.md" "Shared" [];
      candidate "gamma/deep/zettel" "gamma/deep/zettel.md" "Other" [ "Shared Alias" ];
    ]
  in
  Alcotest.(check (option string)) "shortest unique suffix beats full path length"
    (Some "beta/deep/zettel")
    (Private.Indexer_link_resolver.resolve_candidate candidates "deep/zettel");
  Alcotest.(check (option string)) "alias resolution uses same candidate chooser"
    (Some "gamma/deep/zettel")
    (Private.Indexer_link_resolver.resolve_candidate candidates "Shared Alias")

let test_search_backlinks_include_configured_relation () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-search-backlinks-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let target_path = Filename.concat vault "target.md" in
    let task_path = Filename.concat vault "task.md" in
    write_file target_path (note "# Target Header\nBody text.\n");
    write_file task_path
      "---\nkind: task\nstatus: open\ndepends_on: [\"[[Target Header]]\"]\n---\n# Task Title\nWork on the target.\n";
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    run_index_effect (Indexer.index_file conn ~vault:(vault_record vault) ~path:task_path);
    Alcotest.(check int64) "configured relation edge exists" 1L
      (int_query conn
         "MATCH (:Note {id:'task'})-[r:depends_on]->(:Note {id:'target'}) RETURN count(r) AS count");
    (match
       Search.hydrate_hit conn ~relation_names:(Config.relation_names test_config)
         ~backlinks_cap:5 ~section_id:"target#1"
     with
     | Error error -> Alcotest.failf "hydrate_hit failed: %a" Search.pp_error error
     | Ok None -> Alcotest.fail "missing section target#1"
     | Ok (Some hit) ->
         Alcotest.(check bool) "backlinks contain task via configured relation" true
           (List.exists
              (fun (id, title) -> String.equal id "task" && String.equal title "Task Title")
              hit.backlinks));
    close_conn conn

let test_search_hits_use_absolute_note_paths () =
  if require_ladybug_available () then
    let workspace =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-search-paths-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    let docs = Filename.concat workspace "docs" in
    mkdir_p docs;
    let db_path = Filename.concat workspace "db" in
    let readme_path = Filename.concat workspace "README.md" in
    let guide_path = Filename.concat docs "guide.md" in
    write_file readme_path "---\nkind: doc\n---\n# Readme\n";
    write_file guide_path "---\nkind: doc\n---\n# Guide\n";
    let doc_kind =
      {
        Config.name = "doc";
        folder = ".";
        template = None;
        required = [];
        extra_fields = true;
        fields = [];
      }
    in
    let config =
      {
        Config.default with
        default_vault = "docs";
        vaults = [ { Config.name = "docs"; path = "docs" } ];
        index_files =
          [ { Config.name = "readme"; path = "README.md"; kind = Some "doc" } ];
        note_kinds = [ doc_kind ];
        kindless_kind = Some "doc";
      }
    in
    let conn =
      open_fresh_with_config ~config ~path:db_path
        ~embedding_config:
          (Embedding_config.of_config { config with embedding_dimensions = 4 })
      |> ladybug_ok "open fresh"
    in
    let workspace_record = ({ Vault.root = workspace; config } : Vault.t) in
    let summary =
      run_index_effect (Indexer.index_vault conn ~vault:workspace_record ~force:true)
    in
    Alcotest.(check int) "configured files indexed" 2 summary.files_indexed;
    Alcotest.(check string) "README DB path" readme_path
      (string_query conn
         "MATCH (n:Note {id: 'README'}) RETURN n.path AS value");
    Alcotest.(check string) "guide DB path" guide_path
      (string_query conn
         "MATCH (n:Note {id: 'docs/guide'}) RETURN n.path AS value");
    let check_path section_id expected =
      match
        Search.hydrate_hit conn ~relation_names:(Config.relation_names config)
          ~backlinks_cap:0 ~section_id
      with
      | Error error -> Alcotest.failf "hydrate_hit failed: %a" Search.pp_error error
      | Ok None -> Alcotest.failf "missing section %s" section_id
      | Ok (Some hit) -> Alcotest.(check string) section_id expected hit.note_path
    in
    check_path "README#1" readme_path;
    check_path "docs/guide#1" guide_path;
    close_conn conn

let test_graph_query_helpers () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-graph-%d-%f" (Unix.getpid ()) (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let conn = open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4) |> ladybug_ok "open fresh" in
    ignore (index_search_fixture conn vault);
    let links =
      Graph_query.links conn ~relation_names:(Config.relation_names test_config)
        ~note_id:"a"
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "links failed: %a" Graph_query.pp_error error)
    in
    Alcotest.(check bool) "links_to b" true
      (List.exists (fun (id, kind) -> String.equal id "b" && String.equal kind "links_to") links);
    Alcotest.(check bool) "embeds c" true
      (List.exists (fun (id, kind) -> String.equal id "c" && String.equal kind "embeds") links);
    Alcotest.(check bool) "section link b" true
      (List.exists
         (fun (id, kind) -> String.equal id "b" && String.equal kind "links_to_section")
         links);
    let backlinks =
      Graph_query.backlinks conn ~relation_names:(Config.relation_names test_config)
        ~note_id:"b"
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "backlinks failed: %a" Graph_query.pp_error error)
    in
    Alcotest.(check bool) "backlink from a" true
      (List.exists (fun (id, _) -> String.equal id "a") backlinks);
    (match
       Search.hydrate_hit conn ~relation_names:(Config.relation_names test_config)
         ~backlinks_cap:2 ~section_id:"b#1"
     with
    | Error error -> Alcotest.failf "hydrate backlinks failed: %a" Search.pp_error error
    | Ok None -> Alcotest.fail "missing b section"
    | Ok (Some hit) ->
        Alcotest.(check string) "search hit text" "# Beta\nBanana carrot ^bb\n"
          hit.text;
        Alcotest.(check (list (pair string string))) "search backlinks capped sorted"
          [ ("a", "Alpha"); ("d", "Delta") ] hit.backlinks);
    (match
       Search.hydrate_hit conn ~relation_names:(Config.relation_names test_config)
         ~backlinks_cap:10 ~section_id:"b#1"
     with
    | Error error -> Alcotest.failf "hydrate section/block backlinks failed: %a" Search.pp_error error
    | Ok None -> Alcotest.fail "missing b section"
    | Ok (Some hit) ->
        Alcotest.(check bool) "search backlinks include section source" true
          (List.exists
             (fun (id, title) -> String.equal id "e" && String.equal title "Echo")
             hit.backlinks);
        Alcotest.(check bool) "search backlinks include block source" true
          (List.exists
             (fun (id, title) ->
               String.equal id "f" && String.equal title "Foxtrot")
             hit.backlinks));
    (match
       Search.hydrate_hit conn ~relation_names:(Config.relation_names test_config)
         ~backlinks_cap:5 ~section_id:"orphan#1"
     with
    | Error error -> Alcotest.failf "hydrate empty backlinks failed: %a" Search.pp_error error
    | Ok None -> Alcotest.fail "missing orphan section"
    | Ok (Some hit) ->
        Alcotest.(check (list (pair string string))) "search backlinks empty" []
          hit.backlinks);
    Alcotest.(check (list string)) "tagged exact" [ "a" ]
      (Graph_query.tagged conn ~tag:"fruit"
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "tagged failed: %a" Graph_query.pp_error error));
    Alcotest.(check (list string)) "orphans" [ "orphan" ]
      (Graph_query.orphans conn
         ~relation_names:(Config.relation_names test_config) ()
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "orphans failed: %a" Graph_query.pp_error error));
    let neighborhood =
      Graph_query.neighborhood conn
        ~relation_names:(Config.relation_names test_config) ~note_id:"a" ~depth:1
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "neighborhood failed: %a" Graph_query.pp_error error)
    in
    Alcotest.(check bool) "seed distance" true
      (List.exists (fun (id, distance) -> String.equal id "a" && distance = 0) neighborhood);
    Alcotest.(check bool) "neighbor b" true
      (List.exists (fun (id, distance) -> String.equal id "b" && distance = 1) neighborhood);
    let missing_neighborhood =
      Graph_query.neighborhood conn
        ~relation_names:(Config.relation_names test_config)
        ~note_id:"does-not-exist" ~depth:1
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "missing neighborhood failed: %a"
               Graph_query.pp_error error)
    in
    Alcotest.(check (list (pair string int))) "missing neighborhood" []
      missing_neighborhood;
    embed_search_fixture conn ~workspace_root:vault;
    let bm25 =
      Search.bm25 conn ~query:"Apple" ~top_k:1
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "bm25 failed: %a" Search.pp_error error)
    in
    Alcotest.(check bool) "bm25 respects top_k without substring fallback" true
      (List.length bm25 <= 1);
    (match Search.bm25 conn ~query:"bad\000query" ~top_k:1 with
    | Error (Search.Invalid_value message) ->
        Alcotest.(check bool) "bm25 control character rejected" true
          (string_contains_substring "control" message)
    | Error error -> Alcotest.failf "unexpected bm25 error: %a" Search.pp_error error
    | Ok _ -> Alcotest.fail "control-character BM25 query unexpectedly succeeded");
    let vector =
      Search.vector conn ~embedding_config:(config_with_dimensions 4)
        ~query_vec:[| 1.0; 0.0; 0.0; 0.0 |] ~top_k:2
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "vector failed: %a" Search.pp_error error)
    in
    Alcotest.(check int) "vector top_k" 2 (List.length vector);
    (match vector with
    | (_, first) :: (_, second) :: _ ->
        Alcotest.(check bool) "vector distance order" true (first <= second)
    | _ -> Alcotest.fail "expected at least two vector results");
    (match
       Search.vector conn ~embedding_config:(config_with_dimensions 4)
         ~query_vec:[| 1.0; 0.0 |] ~top_k:2
     with
    | Error (Search.Invalid_value _) -> ()
    | Error error -> Alcotest.failf "unexpected vector error: %a" Search.pp_error error
    | Ok _ -> Alcotest.fail "dimension mismatch unexpectedly succeeded");
    (match
       Search.vector conn ~embedding_config:(config_with_model "other-model")
         ~query_vec:[| 1.0; 0.0; 0.0; 0.0 |] ~top_k:2
     with
    | Error (Search.Schema_error message) ->
        Alcotest.(check bool) "stale config message" true
          (string_contains_substring "nema rebuild" message)
    | Error error -> Alcotest.failf "unexpected stale config error: %a" Search.pp_error error
    | Ok _ -> Alcotest.fail "stale embedding config unexpectedly searched");
    (match Cypher.validate_read_only "MATCH (n:Note) CREATE (:Note {id: 'x'}) RETURN n.id" with
    | Error (Cypher.Mutating_keyword "CREATE") -> ()
    | Error error -> Alcotest.failf "unexpected mutation error: %a" Cypher.pp_error error
    | Ok () -> Alcotest.fail "mutating Cypher unexpectedly accepted");
    (match Cypher.validate_read_only "CALL DROP_FTS_INDEX('Section', 'fts_section_text')" with
    | Error (Cypher.Mutating_keyword "CALL DROP_FTS_INDEX") -> ()
    | Error error -> Alcotest.failf "unexpected mutation error: %a" Cypher.pp_error error
    | Ok () -> Alcotest.fail "CALL DROP_FTS_INDEX unexpectedly accepted");
    (match Cypher.validate_read_only "CALL CREATE_FTS_INDEX('Section', 'fts_section_text', ['text'])" with
    | Error (Cypher.Mutating_keyword "CALL CREATE_FTS_INDEX") -> ()
    | Error error -> Alcotest.failf "unexpected mutation error: %a" Cypher.pp_error error
    | Ok () -> Alcotest.fail "CALL CREATE_FTS_INDEX unexpectedly accepted");
    (match
       Cypher.validate_read_only
         "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', 'word') YIELD node, score RETURN node.id, score"
     with
    | Ok () -> ()
    | Error error ->
        Alcotest.failf "CALL QUERY_FTS_INDEX unexpectedly rejected: %a" Cypher.pp_error
          error);
    (match
       Cypher.validate_read_only
         "MATCH (n:Note) WHERE n.title = 'DROP SET CREATE' RETURN n.id"
     with
    | Ok () -> ()
    | Error error ->
        Alcotest.failf "string literal mutation words unexpectedly rejected: %a"
          Cypher.pp_error error);
    (match
       Cypher.validate_read_only
         "// CREATE in a comment\nMATCH (n:Note) WHERE n.remove IS NULL RETURN n.id /* DELETE */"
     with
    | Ok () -> ()
    | Error error ->
        Alcotest.failf "comment/property mutation words unexpectedly rejected: %a"
          Cypher.pp_error error);
    (match Cypher.validate_read_only "CALL db.CREATE_THING() RETURN 1 AS value" with
    | Error (Cypher.Mutating_keyword "CALL DB.CREATE_THING") -> ()
    | Error error -> Alcotest.failf "unexpected mutating call error: %a" Cypher.pp_error error
    | Ok () -> Alcotest.fail "dotted mutating procedure was accepted");
    Alcotest.(check (list string)) "cypher return columns"
      [ "id"; "title" ]
      (Cypher.return_columns
         "MATCH (n:Note) RETURN n.id AS id, n.title AS title ORDER BY title"
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "return parse failed: %a" Cypher.pp_error error));
    Alcotest.(check (list string)) "cypher return ignores comments"
      [ "id" ]
      (Cypher.return_columns
         "// RETURN bogus\nMATCH (n:Note) RETURN n.id AS id /* RETURN bogus */"
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "commented return parse failed: %a" Cypher.pp_error error));
    let rows =
      Cypher.query conn
        ~cypher:
          "MATCH (n:Note) WHERE n.state = $state RETURN n.id AS id, n.title AS title ORDER BY id"
        ~params:[ Db.Param.string "state" "indexed" ]
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "cypher failed: %a" Cypher.pp_error error)
    in
    Alcotest.(check bool) "cypher multi-row" true (List.length rows >= 6);
    Alcotest.(check (option string)) "cypher first id" (Some "a")
      (match rows with row :: _ -> Db.Row.string "id" row | [] -> None);
    let filtered =
      Cypher.query conn
        ~cypher:"MATCH (n:Note) WHERE n.id IN $ids RETURN n.id AS id ORDER BY id"
        ~params:
          [
            Db.Param.list "ids"
              [ Db.Value.String "a"; Db.Value.String "missing" ];
          ]
      |> Result.fold ~ok:Fun.id ~error:(fun error ->
             Alcotest.failf "cypher list param failed: %a" Cypher.pp_error error)
    in
    Alcotest.(check (list string)) "cypher list param" [ "a" ]
      (List.filter_map (Db.Row.string "id") filtered);
    close_conn conn

let test_fragment_edges_created_when_target_appears_later () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-fragment-late-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let source_path = Filename.concat vault "source.md" in
    let target_path = Filename.concat vault "target.md" in
    write_file source_path (note "[[target#Heading]] [[target#^b]]\n");
    write_file target_path (note "# Heading\nBody ^b\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:source_path);
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:target_path);
    Alcotest.(check int64) "late section edge" 1L
      (int_query conn
         "MATCH (:Note {id:'source'})-[:LinksToSection]->(:Section {id:'target#1'}) RETURN count(*) AS count");
    Alcotest.(check int64) "late block edge" 1L
      (int_query conn
         "MATCH (:Note {id:'source'})-[:LinksToBlock]->(:Block {id:'target^b'}) RETURN count(*) AS count");
    close_conn conn

let test_index_dotted_key_vs_nested_object_distinct () =
  if require_ladybug_available () then
    let vault =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-dotted-key-%d-%f" (Unix.getpid ())
           (Unix.gettimeofday ()))
    in
    mkdir_p vault;
    let db_path = Filename.concat vault "db" in
    let note_path = Filename.concat vault "note.md" in
    write_file note_path
      (note_with_frontmatter "\"a.b\": literal\na:\n  b: nested\n" "Body\n");
    let conn =
      open_fresh ~path:db_path ~embedding_config:(config_with_dimensions 4)
      |> ladybug_ok "open fresh"
    in
    run_index_effect
      (Indexer.index_file conn ~vault:(vault_record vault) ~path:note_path);
    Alcotest.(check int64) "literal dotted key field exists" 1L
      (int_query conn
         "MATCH (:Note {id: 'note'})-[:HasField]->(:NoteField {key: 'a.b', path: \"a.b\", string_value: 'literal'}) RETURN count(*) AS count");
    Alcotest.(check int64) "nested object field exists" 1L
      (int_query conn
         "MATCH (:Note {id: 'note'})-[:HasField]->(:NoteField {key: 'a', path: 'a.b', string_value: 'nested'}) RETURN count(*) AS count");
    Alcotest.(check int64) "two distinct fields total" 2L
      (int_query conn
         "MATCH (:Note {id: 'note'})-[:HasField]->(f:NoteField) WHERE f.path = 'a.b' RETURN count(f) AS count");
    close_conn conn

let test_schema_ddl_shape () =
  Alcotest.(check bool) "positive schema version" true
    (Schema.schema_version > 0);
  let ddl = Schema.ddl ~config:test_config ~embedding_dimensions:4 in
  let joined = String.concat "\n" ddl in
  Alcotest.(check int) "node table count" 7
    (count_substring "CREATE NODE TABLE" joined);
  Alcotest.(check int) "rel table count" 11
    (count_substring "CREATE REL TABLE" joined);
  List.iter
    (fun name ->
      Alcotest.(check bool) (name ^ " node") true
        (List.exists
           (fun (table : Schema.node_table) -> String.equal table.name name)
           (Schema.node_tables ~config:test_config ~embedding_dimensions:4)))
	    [ "Note"; "NoteField"; "Section"; "SectionEmbedding"; "Block"; "Tag"; "Meta" ];
  Alcotest.(check bool) "status Note column" true
    (List.exists
       (fun (table : Schema.node_table) ->
         String.equal table.name "Note"
         && List.exists
              (fun (name, kind) -> String.equal name "status" && String.equal kind "STRING")
              table.columns)
       (Schema.node_tables ~config:test_config ~embedding_dimensions:4));
  List.iter
    (fun name ->
      Alcotest.(check bool) (name ^ " rel") true
        (List.exists
           (fun (table : Schema.rel_table) -> String.equal table.name name)
           (Schema.rel_tables test_config)))
    [
      "LinksTo";
      "Embeds";
      "LinksToSection";
      "LinksToBlock";
      "Tagged";
      "HasField";
      "depends_on";
      "part_of";
      "HasSection";
      "HasBlock";
      "ParentSection";
    ];
  let removed_relation = "Note" ^ "Relation" in
  Alcotest.(check bool) "generic relation table removed" false
    (List.exists
       (fun (table : Schema.rel_table) -> String.equal table.name removed_relation)
       (Schema.rel_tables test_config));
  Alcotest.(check bool) "embedding dimension" true
    (string_contains_substring "embedding FLOAT[4]" joined);
  Alcotest.(check bool) "fts index is structural artifact" true
    (string_contains_substring "CREATE_FTS_INDEX" Schema.fts_index.create_call);
  Alcotest.(check bool) "vector index is embedding-phase artifact" true
    (string_contains_substring "CREATE_VECTOR_INDEX" Schema.vector_index.create_call);
  Alcotest.(check int) "schema index count" 1
    (List.length (Schema.indexes ~embedding_dimensions:4));
  Alcotest.(check bool) "ddl creates fts index" true
    (string_contains_substring "CREATE_FTS_INDEX" joined);
  Alcotest.(check bool) "ddl defers vector index to embedding" false
    (string_contains_substring "CREATE_VECTOR_INDEX" joined)

let () =
  Alcotest.run "nema-db"
    [
      ( "db",
        [
          Alcotest.test_case "ensure extensions is idempotent" `Slow
            test_ensure_extensions_is_idempotent;
          Alcotest.test_case "connection smoke" `Slow test_connection_smoke;
          Alcotest.test_case "pool smoke" `Slow test_pool_smoke;
          Alcotest.test_case "open fresh and reopen" `Slow
            test_open_fresh_and_reopen;
          Alcotest.test_case "reject dimension mismatch" `Slow
            test_open_vault_rejects_dimension_mismatch;
          Alcotest.test_case "reject schema version mismatch" `Slow
            test_open_vault_rejects_schema_version_mismatch;
          Alcotest.test_case "reject missing Meta" `Slow
            test_open_vault_rejects_missing_meta;
	          Alcotest.test_case "index file structural smoke" `Slow
	            test_index_file_structural_smoke;
	          Alcotest.test_case "empty and frontmatter-only sections" `Slow
	            test_index_file_empty_and_frontmatter_only_sections;
	          Alcotest.test_case "wikilinks resolve frontmatter id targets" `Slow
	            test_wikilinks_resolve_frontmatter_id_targets;
          Alcotest.test_case "note metadata and alias resolution" `Slow
            test_note_metadata_and_alias_resolution;
          Alcotest.test_case "frontmatter fields and relations" `Slow
            test_frontmatter_kind_fields_and_relations;
          Alcotest.test_case "ghost notes promote to real metadata target" `Slow
            test_ghost_notes_promote_to_real_metadata_target;
          Alcotest.test_case "relation edges preserved on ghost promote" `Slow
            test_relation_edges_preserved_on_ghost_promote;
          Alcotest.test_case "index vault resolves planned later targets" `Slow
            test_index_vault_resolves_planned_later_targets;
          Alcotest.test_case "fresh sources reconciled after target alias removed"
            `Slow test_fresh_sources_reconciled_after_target_alias_removed;
          Alcotest.test_case "invalid planned candidate does not suppress ghost"
            `Slow test_invalid_planned_candidate_does_not_suppress_ghost;
          Alcotest.test_case "reindex redirects incoming links on id change"
            `Slow test_reindex_redirects_incoming_links_on_id_change;
          Alcotest.test_case "index vault incomplete scan preserves notes"
            `Slow test_index_vault_incomplete_scan_preserves_notes;
          Alcotest.test_case "index file rejects parent escape" `Slow
            test_index_file_rejects_parent_escape;
          Alcotest.test_case "index file reindexes changed file" `Slow
            test_index_file_reindexes_changed_file;
          Alcotest.test_case "index file rejects invalid universal keys" `Slow
            test_index_file_rejects_invalid_universal_keys;
          Alcotest.test_case "index file symlink root stores canonical path" `Slow
            test_index_file_symlink_root_stores_canonical_path;
	          Alcotest.test_case "index vault freshness and parse error" `Slow
	            test_index_vault_freshness_and_parse_error;
	          Alcotest.test_case "check vault reports drift without mutating"
	            `Slow test_check_vault_reports_drift_without_mutating;
	          Alcotest.test_case
	            "embed pending recreates missing vector index when skipped" `Slow
	            test_embed_pending_recreates_missing_vector_index_when_all_sections_skipped;
	          Alcotest.test_case
	            "health embedding coverage excludes empty synthetic sections"
	            `Slow
	            test_health_embedding_coverage_excludes_empty_synthetic_sections;
          Alcotest.test_case
            "embedding wrong vector count is atomic per batch" `Slow
            test_embedding_wrong_vector_count_is_atomic_per_batch;
          Alcotest.test_case "graph and search query helpers" `Slow
            test_graph_query_helpers;
          Alcotest.test_case "search backlinks include configured relation" `Slow
            test_search_backlinks_include_configured_relation;
          Alcotest.test_case "search hits use absolute note paths" `Slow
            test_search_hits_use_absolute_note_paths;
          Alcotest.test_case "fragment edges created when target appears later"
            `Slow test_fragment_edges_created_when_target_appears_later;
          Alcotest.test_case "multiple late fragment links same target survive" `Slow
            test_multiple_late_fragment_links_same_target_survive;
          Alcotest.test_case "incoming fragment edges survive target id change" `Slow
            test_incoming_fragment_edges_survive_target_id_change;
          Alcotest.test_case "section resolution normalizes unicode" `Slow
            test_section_resolution_normalizes_unicode;
          Alcotest.test_case "dotted key vs nested object distinct" `Slow
            test_index_dotted_key_vs_nested_object_distinct;
        ] );
      ( "search",
        [
          Alcotest.test_case "rrf" `Quick test_search_rrf;
          Alcotest.test_case "bm25 query text" `Quick test_bm25_query_text;
          Alcotest.test_case "heading breadcrumb" `Quick test_heading_breadcrumb;
          Alcotest.test_case "cypher helpers" `Quick test_cypher_helpers;
          Alcotest.test_case "link candidate resolution" `Quick
            test_link_candidate_resolution;
        ] );
      ( "schema",
        [
          Alcotest.test_case "ddl shape" `Quick test_schema_ddl_shape;
        ] );
    ]
