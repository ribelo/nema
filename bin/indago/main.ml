open Cmdliner
open Indago

let exit_infos =
  let open Cmd.Exit in
  [
    info (Output.Exit.code Ok) ~doc:"Command completed successfully.";
    info (Output.Exit.code Usage_error) ~doc:"Input file or markdown parse error.";
    info (Output.Exit.code Internal_error) ~doc:"Unexpected internal error or file I/O error.";
  ]

let json =
  let doc = "Emit compact JSON, even when stdout is a TTY." in
  Arg.(value & flag & info [ "json" ] ~doc)

let pretty =
  let doc = "Emit pretty-printed JSON." in
  Arg.(value & flag & info [ "pretty" ] ~doc)

let vault_path =
  let doc = "Use PATH as the vault root instead of discovering one from the current directory." in
  Arg.(value & opt (some string) None & info [ "vault" ] ~docv:"PATH" ~doc)

let global_vault =
  let doc = "Use the global Indago vault instead of local discovery." in
  Arg.(value & flag & info [ "global" ] ~doc)

let file =
  let doc = "Markdown file to parse." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE" ~doc)

let parse_file json pretty path =
  try
    match Scaffold.read_file path with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok source -> (
        match Parser.parse source with
        | Error error ->
            Output.Stderr.error (Format.asprintf "%a" Parse_error.pp error);
            Output.Exit.code Usage_error
        | Ok document ->
            document |> Json_view.of_document |> Scaffold.render_json ~json ~pretty
            |> print_endline;
            Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let parse_cmd =
  let doc = "Parse a markdown file and emit its document JSON." in
  let term = Term.(const parse_file $ json $ pretty $ file) in
  Cmd.v (Cmd.info "parse" ~doc ~exits:exit_infos) term

let init_path =
  let doc = "Vault root to initialize. Defaults to the current directory." in
  Arg.(value & pos 0 (some string) None & info [] ~docv:"PATH" ~doc)

let init_vault vault_path global_vault positional =
  try
    match Scaffold.resolve_init_root vault_path global_vault positional with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok root ->
        let root = Scaffold.normalize_path root in
        Scaffold.mkdir_p root;
        let marker = Vault.marker_dir root in
        Scaffold.mkdir_p marker;
        let database = Scaffold.db_path marker in
        if Sys.file_exists database then (
          Output.Stderr.error
            ("vault already initialized at " ^ marker ^ "; delete .indago/ to recreate");
          Output.Exit.code Usage_error)
        else
          Scaffold.with_lock_file (Filename.concat marker "lock") (fun () ->
              match Config.load ~vault_root:root with
              | Error message -> Error message
              | Ok config -> (
                  match
                    Db.open_fresh ~path:database
                      ~embedding_config:(Embedding_config.of_config config)
                  with
                  | Error error -> Error (Db.show_error error)
                  | Ok conn ->
                      ignore (Db.Connection.close conn);
                      Scaffold.write_readme marker;
                      Ok marker))
          |> (function
          | Error message ->
              Output.Stderr.error message;
              if Scaffold.is_lock_error message then Output.Exit.code Usage_error
              else Output.Exit.code Internal_error
          | Ok marker ->
              print_endline marker;
              Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let init_cmd =
  let doc = "Initialize an Indago vault database." in
  let term = Term.(const init_vault $ vault_path $ global_vault $ init_path) in
  Cmd.v (Cmd.info "init" ~doc ~exits:exit_infos) term

let template =
  let doc = "Append template NAME from the vault or global template directory." in
  Arg.(value & opt (some string) None & info [ "template" ] ~docv:"NAME" ~doc)

let edit =
  let doc = "Open the new note with the EDITOR environment variable after creating it." in
  Arg.(value & flag & info [ "edit" ] ~doc)

let optional_title =
  let doc = "Title for the new note." in
  Arg.(value & pos 0 (some string) None & info [] ~docv:"TITLE" ~doc)

let note_ref =
  let doc = "Note path or filename stem." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"REF" ~doc)

let frontmatter_flag =
  let doc = "Set frontmatter KEY=VALUE. Repeatable; later values win." in
  Arg.(value & opt_all string [] & info [ "frontmatter" ] ~docv:"KEY=VALUE" ~doc)

let json_input =
  let doc = "Read command input from JSON. Use '-' to read stdin." in
  Arg.(value & opt (some string) None & info [ "json" ] ~docv:"JSON" ~doc)

let note_new vault_path global_vault template edit frontmatter_flags json_input title =
  try
    let input =
      match json_input with
      | Some _ when title <> None || frontmatter_flags <> [] ->
          Error "--json cannot be combined with TITLE or --frontmatter"
      | Some json -> (
          match Scaffold.read_json_argument json with
          | Error _ as error -> error
          | Ok text -> Note.parse_new_json text)
      | None -> (
          match title with
          | None -> Error "TITLE is required unless --json is used"
          | Some title -> (
              match Scaffold.parse_frontmatter_flags frontmatter_flags with
              | Error _ as error -> error
              | Ok frontmatter -> Ok (title, frontmatter, None)))
    in
    match input with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok (title, frontmatter, body) -> (
        match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
        | Error message ->
            Output.Stderr.error message;
            Output.Exit.code Internal_error
        | Ok vault -> (
            match Note.create ~vault ~title ~frontmatter ?body ~template ~edit () with
            | Error message ->
                Output.Stderr.error message;
                Output.Exit.code Internal_error
            | Ok path ->
                print_endline path;
                Output.Exit.code Ok))
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let note_show vault_path global_vault json pretty ref =
  try
    match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault -> (
        match Note.show ~vault ~ref with
        | Error message ->
            Output.Stderr.error message;
            Output.Exit.code Usage_error
        | Ok record ->
            let mode =
              Output.Mode.resolve
                ~json:(if json then Some true else None)
                ~pretty:(if pretty then Some true else None)
                ()
            in
            if json || mode = Output.Mode.Compact then
              print_endline (Output.Json.to_string (Note.record_to_json record))
            else print_endline (Note.record_to_pretty record);
            Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let note_update vault_path global_vault frontmatter_flags json_input ref =
  try
    let input =
      match json_input with
      | Some _ when frontmatter_flags <> [] ->
          Error "--json cannot be combined with --frontmatter"
      | Some json -> (
          match Scaffold.read_json_argument json with
          | Error _ as error -> error
          | Ok text -> Note.parse_update_json text)
      | None -> (
          match Scaffold.parse_frontmatter_flags frontmatter_flags with
          | Error _ as error -> error
          | Ok [] -> Error "note update requires --frontmatter or --json"
          | Ok frontmatter -> Ok (frontmatter, None))
    in
    match input with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok (frontmatter, body) -> (
        match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
        | Error message ->
            Output.Stderr.error message;
            Output.Exit.code Internal_error
        | Ok vault -> (
            match Note.update ~vault ~ref ~frontmatter ~body with
            | Error message ->
                Output.Stderr.error message;
                Output.Exit.code Usage_error
            | Ok path ->
                print_endline path;
                Output.Exit.code Ok))
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let note_new_cmd =
  let doc = "Create a new Zettelkasten note." in
  let term =
    Term.(
      const note_new $ vault_path $ global_vault $ template $ edit
      $ frontmatter_flag $ json_input $ optional_title)
  in
  Cmd.v (Cmd.info "new" ~doc ~exits:exit_infos) term

let note_show_cmd =
  let doc = "Show a note's frontmatter and body." in
  let term =
    Term.(const note_show $ vault_path $ global_vault $ json $ pretty $ note_ref)
  in
  Cmd.v (Cmd.info "show" ~doc ~exits:exit_infos) term

let note_update_cmd =
  let doc = "Update a note's frontmatter and body." in
  let term =
    Term.(
      const note_update $ vault_path $ global_vault $ frontmatter_flag
      $ json_input $ note_ref)
  in
  Cmd.v (Cmd.info "update" ~doc ~exits:exit_infos) term

let note_cmd =
  let doc = "Create and manage notes." in
  Cmd.group (Cmd.info "note" ~doc ~exits:exit_infos)
    [ note_new_cmd; note_show_cmd; note_update_cmd ]

let force =
  let doc = "Ignore freshness and reindex every markdown file." in
  Arg.(value & flag & info [ "force" ] ~doc)

let no_embed =
  let doc = "Skip the embedding phase." in
  Arg.(value & flag & info [ "no-embed" ] ~doc)

let index_vault vault_path global_vault force no_embed =
  try
    match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault ->
        let marker = Vault.marker_dir vault.root in
        let database = Scaffold.db_path marker in
        if not (Sys.file_exists database) then (
          Output.Stderr.error
            ("vault is not initialized at " ^ marker ^ "; run indago init first");
          Output.Exit.code Usage_error)
        else
          Scaffold.with_lock_file (Filename.concat marker "lock") (fun () ->
              match
                Db.open_vault ~path:database
                  ~embedding_config:(Embedding_config.of_config vault.config)
              with
              | Error (Db.Schema_mismatch message) -> Ok (`Exit (Output.Exit.code Usage_error, message))
              | Error error -> Error (`Error (Db.show_error error))
              | Ok conn ->
                  Scaffold.with_conn_close conn (fun () ->
                      match
                        Scaffold.run_effect Indexer.pp_error
                          (Indexer.index_vault conn ~vault ~force)
                      with
                      | Error _ as error -> error
                      | Ok summary ->
                          print_endline
                            (Output.Json.to_string
                               (Output.Json.Object
                                  [
                                    ("phase", String "structural");
                                    ("summary", Scaffold.summary_json summary);
                                  ]));
                          if no_embed then Ok (`Code (Output.Exit.code Ok))
                          else
                            match Sys.getenv_opt "OPENROUTER_API_KEY" with
                            | None | Some "" ->
                                Output.Stderr.error
                                  "OPENROUTER_API_KEY is required for embeddings; use --no-embed to skip";
                                Ok (`Code (Output.Exit.code Usage_error))
                            | Some key -> (
                                match Scaffold.run_embedding_phase conn vault key with
                                | Error _ as error -> error
                                | Ok summary ->
                                    print_endline
                                      (Output.Json.to_string
                                         (Output.Json.Object
                                            [
                                              ("phase", String "embedding");
                                              ( "summary",
                                                Scaffold.embedding_summary_json summary );
                                            ]));
                                    Ok (`Code (Output.Exit.code Ok)))))
          |> (function
          | Error message ->
              Output.Stderr.error message;
              if Scaffold.is_lock_error message then Output.Exit.code Usage_error
              else Output.Exit.code Internal_error
          | Ok (`Exit (code, message)) ->
              Output.Stderr.error message;
              code
          | Ok (`Code code) -> code)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let rebuild_vault vault_path global_vault no_embed =
  try
    match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault ->
        let marker = Vault.marker_dir vault.root in
        let database = Scaffold.db_path marker in
        if (not no_embed) && Option.is_none (Sys.getenv_opt "OPENROUTER_API_KEY")
        then (
          Output.Stderr.error
            "OPENROUTER_API_KEY is required for rebuild embeddings; use --no-embed to skip";
          Output.Exit.code Usage_error)
        else (
          Scaffold.mkdir_p marker;
          Scaffold.with_lock_file (Filename.concat marker "lock") (fun () ->
              try
                Scaffold.remove_database_artifacts database;
                match
                  Db.open_fresh ~path:database
                    ~embedding_config:(Embedding_config.of_config vault.config)
                with
                | Error error -> Error (Db.show_error error)
                | Ok conn ->
                    Scaffold.with_conn_close conn (fun () ->
                        match
                          Scaffold.run_effect Indexer.pp_error
                            (Indexer.index_vault conn ~vault ~force:true)
                        with
                        | Error _ as error -> error
                        | Ok summary ->
                            print_endline
                              (Output.Json.to_string
                                 (Output.Json.Object
                                    [
                                      ("phase", String "structural");
                                      ("summary", Scaffold.summary_json summary);
                                    ]));
                            if no_embed then Ok (Output.Exit.code Ok)
                            else
                              match Sys.getenv_opt "OPENROUTER_API_KEY" with
                              | None | Some "" ->
                                  Ok (Output.Exit.code Usage_error)
                              | Some key -> (
                                  match Scaffold.run_embedding_phase conn vault key with
                                  | Error _ as error -> error
                                  | Ok summary ->
                                      print_endline
                                        (Output.Json.to_string
                                           (Output.Json.Object
                                              [
                                                ("phase", String "embedding");
                                                ( "summary",
                                                  Scaffold.embedding_summary_json summary );
                                              ]));
                                      Ok (Output.Exit.code Ok)))
              with exn -> Error (Printexc.to_string exn))
          |> function
          | Error message ->
              Output.Stderr.error message;
              if Scaffold.is_lock_error message then Output.Exit.code Usage_error
              else Output.Exit.code Internal_error
          | Ok code -> code)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let top =
  let doc = "Maximum number of search hits to return." in
  Arg.(value & opt int 20 & info [ "top" ] ~docv:"N" ~doc)

let search_query =
  let doc = "Search query text." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY" ~doc)

let search_vault vault_path global_vault top json pretty query =
  match Scaffold.validate_search_args query top with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok () ->
      Scaffold.with_vault_conn vault_path global_vault (fun vault conn ->
          match Search.bm25 conn ~query ~top_k:top with
          | Error error ->
              Output.Stderr.error (Search.show_error error);
              Ok (Output.Exit.code Internal_error)
          | Ok bm25 ->
              Ok
                (Scaffold.output_ranked_hits conn
                   ~backlinks_cap:vault.Vault.config.search_backlinks_cap
                   ~json ~pretty bm25))

let vsearch_vault vault_path global_vault top json pretty query =
  match Scaffold.validate_search_args query top with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok () -> (
      match Sys.getenv_opt "OPENROUTER_API_KEY" with
      | None | Some "" ->
          Output.Stderr.error "OPENROUTER_API_KEY is required for search embeddings";
          Output.Exit.code Usage_error
      | Some key -> (
          match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
          | Error message ->
              Output.Stderr.error message;
              Output.Exit.code Internal_error
          | Ok vault -> (
              match Scaffold.embed_query vault key query with
              | Error message ->
                  Output.Stderr.error message;
                  Output.Exit.code Internal_error
              | Ok query_vec -> (
                  match Scaffold.open_vault_conn vault with
                  | Error (`Exit (code, message)) ->
                      Output.Stderr.error message;
                      code
                  | Error (`Error message) ->
                      Output.Stderr.error message;
                      Output.Exit.code Internal_error
                  | Ok conn ->
                      Scaffold.with_conn_close conn (fun () ->
                          match
                            Search.vector conn
                              ~embedding_config:(Embedding_config.of_config vault.config)
                              ~query_vec ~top_k:top
                          with
                          | Error error ->
                              Output.Stderr.error (Search.show_error error);
                              Output.Exit.code Internal_error
                          | Ok vector ->
                              Scaffold.output_ranked_hits conn
                                ~backlinks_cap:vault.config.search_backlinks_cap
                                ~json ~pretty vector)))))

let query_vault vault_path global_vault top json pretty query =
  match Scaffold.validate_search_args query top with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok () -> (
      match Sys.getenv_opt "OPENROUTER_API_KEY" with
      | None | Some "" ->
          Output.Stderr.error "OPENROUTER_API_KEY is required for search embeddings";
          Output.Exit.code Usage_error
      | Some key -> (
          match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
          | Error message ->
              Output.Stderr.error message;
              Output.Exit.code Internal_error
          | Ok vault -> (
              match Scaffold.embed_query vault key query with
              | Error message ->
                  Output.Stderr.error message;
                  Output.Exit.code Internal_error
              | Ok query_vec -> (
                  match Scaffold.open_vault_conn vault with
                  | Error (`Exit (code, message)) ->
                      Output.Stderr.error message;
                      code
                  | Error (`Error message) ->
                      Output.Stderr.error message;
                      Output.Exit.code Internal_error
                  | Ok conn ->
                      Scaffold.with_conn_close conn (fun () ->
                          match Search.bm25 conn ~query ~top_k:top with
                          | Error error ->
                              Output.Stderr.error (Search.show_error error);
                              Output.Exit.code Internal_error
                          | Ok bm25 -> (
                              match
                                Search.vector conn
                                  ~embedding_config:(Embedding_config.of_config vault.config)
                                  ~query_vec ~top_k:top
                              with
                              | Error error ->
                                  Output.Stderr.error (Search.show_error error);
                                  Output.Exit.code Internal_error
                              | Ok vector ->
                                  let fused = Search.rrf ~bm25 ~vector ~top_k:top () in
                                  Scaffold.output_ranked_hits conn
                                    ~backlinks_cap:vault.config.search_backlinks_cap
                                    ~json ~pretty fused))))))

let graph_result vault_path global_vault json pretty run rows_to_json =
  Scaffold.with_vault_conn vault_path global_vault (fun _ conn ->
      match run conn with
      | Error error ->
          Output.Stderr.error (Graph_query.show_error error);
          Ok (Output.Exit.code Internal_error)
      | Ok rows ->
          List.iter
            (fun row -> Scaffold.print_json_record ~json ~pretty (rows_to_json row))
            rows;
          Ok (Output.Exit.code Ok))

let graph_links vault_path global_vault json pretty note_id =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.links conn ~note_id)
    (fun (target_note_id, edge_kind) ->
      Scaffold.graph_record "link"
        [
          ("note_id", String note_id);
          ("target_note_id", String target_note_id);
          ("edge_kind", String edge_kind);
        ])

let graph_backlinks vault_path global_vault json pretty note_id =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.backlinks conn ~note_id)
    (fun (source_note_id, edge_kind) ->
      Scaffold.graph_record "backlink"
        [
          ("note_id", String note_id);
          ("source_note_id", String source_note_id);
          ("edge_kind", String edge_kind);
        ])

let graph_tagged vault_path global_vault json pretty tag =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.tagged conn ~tag)
    (fun note_id -> Scaffold.graph_record "tagged" [ ("note_id", String note_id); ("tag", String tag) ])

let graph_orphans vault_path global_vault json pretty =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.orphans conn ())
    (fun note_id -> Scaffold.graph_record "orphan" [ ("note_id", String note_id) ])

let graph_neighborhood vault_path global_vault json pretty note_id depth =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.neighborhood conn ~note_id ~depth)
    (fun (neighbor_note_id, distance) ->
      Scaffold.graph_record "neighbor"
        [
          ("note_id", String note_id);
          ("neighbor_note_id", String neighbor_note_id);
          ("distance", Int distance);
        ])

let cypher_vault vault_path global_vault json pretty params cypher =
  match (Cypher.validate_read_only cypher, Cypher.return_columns cypher) with
  | Error error, _ | _, Error error ->
      Output.Stderr.error (Cypher.show_error error);
      Output.Exit.code Usage_error
  | Ok (), Ok columns -> (
      match Scaffold.parse_cypher_params params with
      | Error message ->
          Output.Stderr.error message;
          Output.Exit.code Usage_error
      | Ok params ->
          Scaffold.with_vault_conn vault_path global_vault (fun _ conn ->
              match Cypher.query conn ~cypher ~params with
              | Error error ->
                  Output.Stderr.error (Cypher.show_error error);
                  Ok (Output.Exit.code Usage_error)
              | Ok rows ->
                  let mode =
                    Output.Mode.resolve
                      ~json:(if json then Some true else None)
                      ~pretty:(if pretty then Some true else None)
                      ()
                  in
                  if json || mode = Output.Mode.Compact then
                    List.iter
                      (fun row -> print_endline (Output.Json.to_string (Scaffold.row_json row)))
                      rows
                  else Scaffold.print_cypher_table columns rows;
                  Ok (Output.Exit.code Ok)))

let strict =
  let doc = "Exit non-zero when critical doctor checks are unhealthy." in
  Arg.(value & flag & info [ "strict" ] ~doc)

let online =
  let doc = "Run live provider checks in addition to local doctor checks." in
  Arg.(value & flag & info [ "online" ] ~doc)

let doctor_vault vault_path global_vault strict online json pretty =
  let key_record_and_present () =
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | Some value when value <> "" ->
        (Scaffold.doctor_record ~id:"openrouter_key" ~status:`Healthy ~severity:`Info
           ~message:"OPENROUTER_API_KEY is set" ~remediation:"", true)
    | _ ->
        (Scaffold.doctor_record ~id:"openrouter_key" ~status:`Unhealthy ~severity:`Warning
           ~message:"OPENROUTER_API_KEY is not set"
           ~remediation:
             "set OPENROUTER_API_KEY before running embedding, vsearch, query, or rebuild",
         false)
  in
  let rec record = Scaffold.doctor_record in
  let (key_record, key_present), vault_records, online_records =
    match Vault.resolve (Scaffold.vault_selection vault_path global_vault) with
    | Error message ->
        (key_record_and_present (),
         [ record ~id:"vault" ~status:`Unhealthy ~severity:`Critical ~message
             ~remediation:"run from a vault, pass --vault PATH, or run indago init" ],
         [])
    | Ok vault ->
        let vault_ok =
          record ~id:"vault" ~status:`Healthy ~severity:`Info
            ~message:("vault root: " ^ vault.root) ~remediation:"" in
        let config = Embedding_config.of_config vault.config in
        let config_ok =
          record ~id:"config" ~status:`Healthy ~severity:`Info
            ~message:("embedding config hash: " ^ config.hash) ~remediation:"" in
        let database = Scaffold.db_path (Vault.marker_dir vault.root) in
        if not (Sys.file_exists database) then
          (key_record_and_present (),
           [ vault_ok; config_ok;
             record ~id:"database" ~status:`Unhealthy ~severity:`Critical
               ~message:("database is missing: " ^ database)
               ~remediation:
                 "run indago init, or indago rebuild for an initialized vault" ],
           [])
        else
          match Db.open_vault ~path:database ~embedding_config:config with
          | Error (Db.Schema_mismatch message) ->
              (key_record_and_present (),
               [ vault_ok; config_ok;
                 record ~id:"schema" ~status:`Unhealthy ~severity:`Critical ~message
                   ~remediation:"run indago rebuild" ],
               [])
          | Error error ->
              (key_record_and_present (),
               [ vault_ok; config_ok;
                 record ~id:"database" ~status:`Unhealthy ~severity:`Critical
                   ~message:(Db.show_error error)
                   ~remediation:"inspect the database or rebuild" ],
               [])
          | Ok conn ->
              let (key_rec, kp), run_records =
                Scaffold.with_conn_close conn (fun () ->
                    let schema_ok =
                      record ~id:"schema" ~status:`Healthy ~severity:`Info
                        ~message:"schema is compatible" ~remediation:"" in
                    let embed_config =
                      match
                        Search.check_embedding_config conn ~embedding_config:config
                      with
                      | Ok () ->
                          record ~id:"embedding_config" ~status:`Healthy ~severity:`Info
                            ~message:"indexed embedding config matches live config"
                            ~remediation:""
                      | Error error ->
                          record ~id:"embedding_config" ~status:`Unhealthy
                            ~severity:`Critical ~message:(Search.show_error error)
                            ~remediation:"run indago rebuild"
                    in
                    let embed_coverage =
                      match Scaffold.section_embedding_coverage conn config with
                      | Ok (total, valid) ->
                          if total = valid then
                            record ~id:"embedding_coverage" ~status:`Healthy
                              ~severity:`Info
                              ~message:
                                (Printf.sprintf
                                   "%d/%d sections have current embeddings" valid
                                   total)
                              ~remediation:""
                          else
                            record ~id:"embedding_coverage" ~status:`Unhealthy
                              ~severity:`Critical
                              ~message:
                                (Printf.sprintf
                                   "%d/%d sections have current embeddings" valid
                                   total)
                              ~remediation:"run indago rebuild"
                      | Error _ ->
                          record ~id:"embedding_coverage" ~status:`Unhealthy
                            ~severity:`Warning
                            ~message:"could not inspect embedding coverage"
                            ~remediation:"inspect database logs or rebuild"
                    in
                    let indexes =
                      record ~id:"indexes" ~status:`Healthy ~severity:`Info
                        ~message:
                          "FTS is rebuilt after structural indexing; vector index is rebuilt after embeddings"
                        ~remediation:"" in
                    (key_record_and_present (),
                     [ vault_ok; config_ok; schema_ok; embed_config;
                       embed_coverage; indexes ]))
              in
              let online_records' =
                if online then
                  if not kp then
                    [ record ~id:"openrouter_online" ~status:`Skipped ~severity:`Warning
                        ~message:
                          "online provider probe skipped because OPENROUTER_API_KEY is missing"
                        ~remediation:
                          "set OPENROUTER_API_KEY and rerun doctor --online" ]
                  else
                    match Sys.getenv_opt "OPENROUTER_API_KEY" with
                    | None | Some "" -> []
                    | Some key -> (
                        match Scaffold.embed_query vault key "indago doctor" with
                        | Ok _ ->
                            [ record ~id:"openrouter_online" ~status:`Healthy
                                ~severity:`Info
                                ~message:"OpenRouter embedding probe succeeded"
                                ~remediation:"" ]
                        | Error message ->
                            [ record ~id:"openrouter_online" ~status:`Unhealthy
                                ~severity:`Warning ~message
                                ~remediation:
                                  "check OPENROUTER_API_KEY, model availability, and network" ])
                else []
              in
              (key_rec, kp), run_records, online_records'
  in
  let records = key_record :: vault_records @ online_records in
  let has_critical =
    List.exists
      (function
        | Output.Json.Object fields -> (
            match
              (List.assoc_opt "status" fields, List.assoc_opt "severity" fields)
            with
            | Some (Output.Json.String "unhealthy"), Some (Output.Json.String "critical")
              ->
                true
            | _ -> false)
        | _ -> false)
      records
  in
  List.iter (fun r -> Scaffold.print_json_record ~json ~pretty r) records;
  if strict && has_critical then Output.Exit.code Internal_error
  else Output.Exit.code Ok

let index_cmd =
  let doc = "Index markdown files in a vault." in
  let term =
    Term.(const index_vault $ vault_path $ global_vault $ force $ no_embed)
  in
  Cmd.v (Cmd.info "index" ~doc ~exits:exit_infos) term

let rebuild_cmd =
  let doc = "Recreate Indago-owned derived index state." in
  let term = Term.(const rebuild_vault $ vault_path $ global_vault $ no_embed) in
  Cmd.v (Cmd.info "rebuild" ~doc ~exits:exit_infos) term

let doctor_cmd =
  let doc = "Report Indago vault health." in
  let term =
    Term.(
      const doctor_vault $ vault_path $ global_vault $ strict $ online $ json
      $ pretty)
  in
  Cmd.v (Cmd.info "doctor" ~doc ~exits:exit_infos) term

let search_cmd =
  let doc = "Search indexed note sections with BM25 full-text search." in
  let term =
    Term.(const search_vault $ vault_path $ global_vault $ top $ json $ pretty $ search_query)
  in
  Cmd.v (Cmd.info "search" ~doc ~exits:exit_infos) term

let vsearch_cmd =
  let doc = "Search indexed note sections with vector similarity." in
  let term =
    Term.(
      const vsearch_vault $ vault_path $ global_vault $ top $ json
      $ pretty $ search_query)
  in
  Cmd.v (Cmd.info "vsearch" ~doc ~exits:exit_infos) term

let query_cmd =
  let doc = "Search indexed note sections with BM25 and vector fusion." in
  let term =
    Term.(
      const query_vault $ vault_path $ global_vault $ top $ json
      $ pretty $ search_query)
  in
  Cmd.v (Cmd.info "query" ~doc ~exits:exit_infos) term

let cypher_source =
  let doc = "Read-only Cypher query to run against the Indago graph schema." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY" ~doc)

let cypher_param =
  let doc = "Bind Cypher parameter NAME=VALUE. Repeatable." in
  Arg.(value & opt_all string [] & info [ "param" ] ~docv:"NAME=VALUE" ~doc)

let cypher_cmd =
  let doc =
    "Run read-only Cypher against the indexed graph. Schema contract: .spec/invariants.md."
  in
  let term =
    Term.(
      const cypher_vault $ vault_path $ global_vault $ json $ pretty
      $ cypher_param $ cypher_source)
  in
  Cmd.v (Cmd.info "cypher" ~doc ~exits:exit_infos) term

let note_id_arg =
  let doc = "Note id." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"NOTE_ID" ~doc)

let tag_arg =
  let doc = "Tag name." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"TAG" ~doc)

let depth =
  let doc = "Maximum neighborhood distance." in
  Arg.(value & opt int 1 & info [ "depth" ] ~docv:"N" ~doc)

let graph_links_cmd =
  let doc = "List links from a note." in
  Cmd.v (Cmd.info "links" ~doc ~exits:exit_infos)
    Term.(const graph_links $ vault_path $ global_vault $ json $ pretty $ note_id_arg)

let graph_backlinks_cmd =
  let doc = "List backlinks to a note." in
  Cmd.v (Cmd.info "backlinks" ~doc ~exits:exit_infos)
    Term.(const graph_backlinks $ vault_path $ global_vault $ json $ pretty $ note_id_arg)

let graph_tagged_cmd =
  let doc = "List notes with a tag." in
  Cmd.v (Cmd.info "tagged" ~doc ~exits:exit_infos)
    Term.(const graph_tagged $ vault_path $ global_vault $ json $ pretty $ tag_arg)

let graph_orphans_cmd =
  let doc = "List notes with no graph edges." in
  Cmd.v (Cmd.info "orphans" ~doc ~exits:exit_infos)
    Term.(const graph_orphans $ vault_path $ global_vault $ json $ pretty)

let graph_neighborhood_cmd =
  let doc = "List notes reachable from a note." in
  Cmd.v (Cmd.info "neighborhood" ~doc ~exits:exit_infos)
    Term.(
      const graph_neighborhood $ vault_path $ global_vault $ json $ pretty
      $ note_id_arg $ depth)

let graph_cmd =
  let doc = "Query the indexed note graph." in
  Cmd.group (Cmd.info "graph" ~doc ~exits:exit_infos)
    [
      graph_links_cmd;
      graph_backlinks_cmd;
      graph_tagged_cmd;
      graph_orphans_cmd;
      graph_neighborhood_cmd;
    ]

let cmd =
  let doc = "Markdown parser and query engine for linked notes." in
  Cmd.group (Cmd.info "indago" ~version:Scaffold.version ~doc ~exits:exit_infos)
    [
      parse_cmd;
      init_cmd;
      index_cmd;
      rebuild_cmd;
      doctor_cmd;
      search_cmd;
      vsearch_cmd;
      query_cmd;
      cypher_cmd;
      graph_cmd;
      note_cmd;
    ]

let () =
  exit (Cmd.eval' ~term_err:(Output.Exit.code Usage_error) cmd)
