open Cmdliner
open Nema

let exit_infos =
  let open Cmd.Exit in
  [
    info (Output.Exit.code Ok) ~doc:"Command completed successfully.";
    info (Output.Exit.code Usage_error) ~doc:"Input file or markdown parse error.";
    info (Output.Exit.code Needs_sync)
      ~doc:"Check mode found stale derived state that needs sync.";
    info (Output.Exit.code Internal_error) ~doc:"Unexpected internal error or file I/O error.";
  ]

let json =
  let doc = "Emit compact JSON, even when stdout is a TTY." in
  Arg.(value & flag & info [ "json" ] ~doc)

let pretty =
  let doc = "Emit pretty-printed JSON." in
  Arg.(value & flag & info [ "pretty" ] ~doc)

let help_default = Term.(ret (const (`Help (`Pager, None))))
let command_help_default cmd_name =
  Term.ret (Term.const (`Help (`Pager, Some cmd_name)))

let vault_path =
  let doc = "Use PATH as the workspace root instead of discovering one from the current directory." in
  Arg.(value & opt (some string) None & info [ "workspace" ] ~docv:"PATH" ~doc)

let global_vault =
  let doc = "Use the global Nema workspace instead of local discovery." in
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
            document |> Json_view.of_document |> Cli_render.render_json ~json ~pretty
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
  let doc = "Workspace root to initialize." in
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
        Scaffold.write_default_config marker;
        let database = Scaffold.db_path marker in
        if Sys.file_exists database then (
          Output.Stderr.error
            ("workspace already initialized at " ^ marker ^ "; delete .nema/ to recreate");
          Output.Exit.code Usage_error)
        else
          let config = Config.load ~workspace_root:root in
          Scaffold.with_lock_file (Filename.concat marker "lock") (fun () ->
              match config with
              | Error error -> Error (Config.show_error error)
              | Ok config -> (
                  match
                    Db.open_fresh ~path:database
                      ~config
                      ~embedding_config:(Embedding_config.of_config config)
                      ~index_rules_hash:(Config.index_rules_hash config)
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
  let doc = "Initialize a Nema workspace database." in
  let term = Term.(const init_vault $ vault_path $ global_vault $ init_path) in
  Cmd.v (Cmd.info "init" ~doc ~exits:exit_infos) term

let edit =
  let doc = "Open the new note with the EDITOR environment variable after creating it." in
  Arg.(value & flag & info [ "edit" ] ~doc)

let note_kind =
  let doc = "Create the note using configured kind KIND." in
  Arg.(value & opt (some string) None & info [ "kind" ] ~docv:"KIND" ~doc)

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

let sync_after_note_write conn vault ~action ~path =
  match
    Scaffold.run_effect Indexer.pp_error
      (Indexer.index_vault conn ~vault ~force:false)
  with
  | Error error ->
      Error
        (`Error
          (Printf.sprintf "%s note but failed to sync index: path=%s error=%s"
             action path error))
  | Ok summary when summary.files_failed > 0 ->
      Error
        (`Error
          (Printf.sprintf
             "%s note but index sync failed for %d file(s): path=%s"
             action summary.files_failed path))
  | Ok _ ->
      print_endline path;
      Ok (Output.Exit.code Ok)

let note_new vault_path global_vault kind edit frontmatter_flags json_input title =
  let input =
    match json_input with
    | Some _ when title <> None || frontmatter_flags <> [] || kind <> None ->
        Error "--json cannot be combined with TITLE, --kind, or --frontmatter"
    | Some json -> (
        match Scaffold.read_json_argument json with
        | Error _ as error -> error
        | Ok text -> Note.parse_new_json text |> Result.map_error Note.show_error)
    | None -> (
        match (kind, title) with
        | None, _ -> Error "--kind is required unless --json is used"
        | _, None -> Error "TITLE is required unless --json is used"
        | Some kind, Some title -> (
            match Scaffold.parse_frontmatter_flags frontmatter_flags with
            | Error _ as error -> error
            | Ok frontmatter -> Ok (kind, title, frontmatter, None)))
  in
  match input with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok (kind, title, frontmatter, body) ->
      Scaffold.with_vault_conn vault_path global_vault (fun vault conn ->
          match
            Scaffold.run_effect Note.pp_error
              (Note.create ~vault ~kind ~title ~frontmatter ?body ~edit ())
          with
          | Error error -> Error (`Error error)
          | Ok path -> sync_after_note_write conn vault ~action:"created" ~path)

let note_show vault_path global_vault json pretty ref =
  Scaffold.with_vault vault_path global_vault (fun vault ->
      match Note.show ~vault ~ref with
      | Error error -> Error (`Error (Note.show_error error))
      | Ok record ->
          (let mode = Output.Mode.resolve ~json:(Some json) ~pretty:(Some pretty) () in
          if json || mode = Output.Mode.Compact then
            print_endline (Output.Json.to_string (Note.record_to_json record))
          else print_endline (Note.record_to_pretty record));
          Ok (Output.Exit.code Ok))

let note_update vault_path global_vault frontmatter_flags json_input ref =
  let input =
    match json_input with
    | Some _ when frontmatter_flags <> [] ->
        Error "--json cannot be combined with --frontmatter"
    | Some json -> (
        match Scaffold.read_json_argument json with
        | Error _ as error -> error
        | Ok text -> Note.parse_update_json text |> Result.map_error Note.show_error)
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
  | Ok (frontmatter, body) ->
      Scaffold.with_vault_conn vault_path global_vault (fun vault conn ->
          match Note.update ~vault ~ref ~frontmatter ~body with
          | Error error -> Error (`Error (Note.show_error error))
          | Ok path -> sync_after_note_write conn vault ~action:"updated" ~path)

let note_new_cmd =
  let doc = "Create a new note." in
  let term =
    Term.(
      const note_new $ vault_path $ global_vault $ note_kind $ edit $ frontmatter_flag
      $ json_input $ optional_title)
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
    ~default:(command_help_default "note")
    [ note_new_cmd; note_show_cmd; note_update_cmd ]

let force =
  let doc = "Ignore freshness and reindex every markdown file." in
  Arg.(value & flag & info [ "force" ] ~doc)

let check =
  let doc = "Report whether configured sources are out of sync without mutating the database." in
  Arg.(value & flag & info [ "check" ] ~doc)

(* The embedding decision is config-driven only. With [embedding] enabled in
   config, [sync] and [rebuild] always run the embedding phase after structural
   indexing; with it disabled, they never do. There is no flag to force or skip
   it, so the structural index and section embeddings cannot drift out of sync. *)
type embed_outcome =
  | Embeddings_disabled
  | Embeddings_done of Indexer.embedding_summary
  | Embeddings_error of string

let embedding_outcome conn vault =
  if not vault.Vault.config.embedding_enabled then Embeddings_disabled
  else
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | None | Some "" ->
        Embeddings_error
          "OPENROUTER_API_KEY is required for embeddings; disable embeddings in config to skip"
    | Some key -> (
        match Scaffold.run_embedding_phase conn vault key with
        | Error message -> Embeddings_error message
        | Ok summary -> Embeddings_done summary)

let run_structural_and_embed conn vault force =
  match Scaffold.run_effect Indexer.pp_error (Indexer.index_vault conn ~vault ~force) with
  | Error message -> Error (`Error message)
  | Ok summary ->
      print_endline
        (Output.Json.to_string
           (Output.Json.Object
              [ ("phase", String "structural"); ("summary", Cli_render.summary_json summary) ]));
      if summary.Indexer.files_failed > 0 then Ok (Output.Exit.code Internal_error)
      else
      match embedding_outcome conn vault with
      | Embeddings_disabled -> Ok (Output.Exit.code Ok)
      | Embeddings_done embedding ->
          print_endline
            (Output.Json.to_string
               (Output.Json.Object
                  [ ("phase", String "embedding");
                    ("summary", Cli_render.embedding_summary_json embedding) ]));
          Ok (Output.Exit.code Ok)
      | Embeddings_error message ->
          Output.Stderr.error message;
          Ok (Output.Exit.code Usage_error)

let format_drift (summary : Indexer.drift_summary) =
  Printf.sprintf
    "files_scanned=%d files_current=%d files_new=%d files_changed=%d files_deleted=%d files_failed=%d"
    summary.Indexer.files_scanned summary.files_current summary.files_new
    summary.files_changed summary.files_deleted summary.files_failed

let format_summary (summary : Indexer.summary) =
  Printf.sprintf
    "files_scanned=%d files_indexed=%d files_skipped=%d files_failed=%d files_deleted=%d"
    summary.Indexer.files_scanned summary.files_indexed summary.files_skipped
    summary.files_failed summary.files_deleted

let embedding_coverage conn vault =
  Health.section_embedding_coverage conn (Embedding_config.of_config vault.Vault.config)
  |> Result.map_error (fun _ -> "could not inspect embedding coverage")

let embedding_stale = function None -> false | Some (total, valid) -> total <> valid

let embedding_check_json = function
  | None -> None
  | Some (total, valid) -> Some (Cli_render.embedding_coverage_json ~total ~valid)

let print_sync_check ~json ~pretty ~drift ~embedding =
  let stale = Indexer.drift_stale drift || embedding_stale embedding in
  let () =
    if json || pretty then
      Cli_render.sync_record ~mode:"check" ~stale ~drift
        ?embedding:(embedding_check_json embedding) ()
      |> Cli_render.render_json ~json ~pretty |> print_endline
    else
      let embedding_text =
        match embedding with
        | None -> ""
        | Some (total, valid) ->
            Printf.sprintf " sections_current=%d sections_total=%d" valid total
      in
      Printf.printf "sync check: stale=%b %s%s\n" stale (format_drift drift)
        embedding_text
  in
  if stale then Output.Exit.code Needs_sync else Output.Exit.code Ok

let print_sync_apply ~json ~pretty ~summary ~embedding =
  let embedding = Option.map Cli_render.embedding_summary_json embedding in
  let () =
    if json || pretty then
      Cli_render.sync_record ~mode:"apply"
        ~summary:(Cli_render.summary_json summary) ?embedding ()
      |> Cli_render.render_json ~json ~pretty |> print_endline
    else Printf.printf "synced: %s\n" (format_summary summary)
  in
  if summary.files_failed > 0 then Output.Exit.code Internal_error else Output.Exit.code Ok

let sync_vault vault_path global_vault check force json pretty =
  if check && force then (
    Output.Stderr.error "--check cannot be combined with --force";
    Output.Exit.code Usage_error)
  else
    Scaffold.with_vault_conn vault_path global_vault (fun vault conn ->
        if check then
          match
            Scaffold.run_effect Indexer.pp_error (Indexer.check_vault conn ~vault)
          with
          | Error message -> Error (`Error message)
          | Ok drift ->
              (* With embeddings enabled, --check reports embedding drift too, so
                 a plain `nema sync --check` is a complete staleness picture.
                 Disabled config reports structural drift only. *)
              if not vault.Vault.config.embedding_enabled then
                Ok (print_sync_check ~json ~pretty ~drift ~embedding:None)
              else
                match embedding_coverage conn vault with
                | Error message -> Error (`Error message)
                | Ok embedding ->
                    Ok
                      (print_sync_check ~json ~pretty ~drift ~embedding:(Some embedding))
        else
          match
            Scaffold.run_effect Indexer.pp_error
              (Indexer.index_vault conn ~vault ~force)
          with
          | Error message -> Error (`Error message)
          | Ok summary -> (
              if summary.Indexer.files_failed > 0 then
                Ok (print_sync_apply ~json ~pretty ~summary ~embedding:None)
              else
              match embedding_outcome conn vault with
              | Embeddings_disabled ->
                  Ok (print_sync_apply ~json ~pretty ~summary ~embedding:None)
              | Embeddings_done embedding ->
                  Ok (print_sync_apply ~json ~pretty ~summary ~embedding:(Some embedding))
              | Embeddings_error message ->
                  Error (`Exit (Output.Exit.code Usage_error, message))))

let rebuild_vault vault_path global_vault =
  Scaffold.with_vault vault_path global_vault (fun vault ->
      if
        vault.Vault.config.embedding_enabled
        && Option.is_none (Sys.getenv_opt "OPENROUTER_API_KEY")
      then
        Error
          (`Exit
            ( Output.Exit.code Usage_error,
              "OPENROUTER_API_KEY is required for rebuild embeddings; disable embeddings in config to skip" ))
      else
        let marker = Vault.marker_dir vault.Vault.root in
        let database = Scaffold.db_path marker in
        Scaffold.mkdir_p marker;
        (match
           Scaffold.with_lock_file (Filename.concat marker "lock") (fun () ->
               Scaffold.remove_database_artifacts database;
               match
                 Db.open_fresh ~path:database
                   ~config:vault.Vault.config
                   ~embedding_config:(Embedding_config.of_config vault.Vault.config)
                   ~index_rules_hash:(Config.index_rules_hash vault.Vault.config)
               with
               | Error error -> Ok (Error (`Error (Db.show_error error)))
               | Ok conn ->
                   Ok
                     (Scaffold.with_conn_close conn (fun () ->
                          run_structural_and_embed conn vault true)))
         with
        | Error message ->
            if Scaffold.is_lock_error message then
              Error (`Exit (Output.Exit.code Usage_error, message))
            else Error (`Error message)
        | Ok result -> result)
    )

let top =
  let doc = "Maximum number of search hits to return." in
  Arg.(value & opt int 20 & info [ "top" ] ~docv:"N" ~doc)

let search_query =
  let doc = "Search query text." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY" ~doc)

let search_error_exit error =
  Output.Stderr.error (Search.show_error error);
  match error with
  | Search.Invalid_value _ -> Output.Exit.code Usage_error
  | Search.Db_error _ | Search.Schema_error _ -> Output.Exit.code Internal_error

let search_vault vault_path global_vault top json pretty query =
  match Scaffold.validate_search_args query top with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok () ->
      Scaffold.with_vault_conn vault_path global_vault (fun vault conn ->
          match Search.bm25 conn ~query ~top_k:top with
          | Error error -> Ok (search_error_exit error)
          | Ok bm25 ->
              Ok
                (Scaffold.output_ranked_hits conn
                   ~relation_names:(Config.relation_names vault.Vault.config)
                   ~backlinks_cap:vault.Vault.config.search_backlinks_cap
                   ~json ~pretty bm25))

let vsearch_vault vault_path global_vault top json pretty query =
  match Scaffold.validate_search_args query top with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok () ->
      Scaffold.with_embedded_conn vault_path global_vault query
        (fun vault conn query_vec ->
          match
            Search.vector conn
              ~embedding_config:(Embedding_config.of_config vault.Vault.config)
              ~query_vec ~top_k:top
          with
          | Error error -> Ok (search_error_exit error)
          | Ok vector ->
              Ok
                (Scaffold.output_ranked_hits conn
                   ~relation_names:(Config.relation_names vault.Vault.config)
                   ~backlinks_cap:vault.Vault.config.search_backlinks_cap
                   ~json ~pretty vector))

let query_vault vault_path global_vault top json pretty query =
  match Scaffold.validate_search_args query top with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Usage_error
  | Ok () ->
      Scaffold.with_embedded_conn vault_path global_vault query
        (fun vault conn query_vec ->
          let config = Embedding_config.of_config vault.Vault.config in
          match Search.bm25 conn ~query ~top_k:top with
          | Error error -> Ok (search_error_exit error)
          | Ok bm25 -> (
              match
                Search.vector conn ~embedding_config:config ~query_vec ~top_k:top
              with
              | Error error -> Ok (search_error_exit error)
              | Ok vector ->
                  let fused = Search.rrf ~bm25 ~vector ~top_k:top () in
                  Ok
                    (Scaffold.output_ranked_hits conn
                       ~relation_names:(Config.relation_names vault.Vault.config)
                       ~backlinks_cap:vault.Vault.config.search_backlinks_cap
                       ~json ~pretty fused)))

let graph_result vault_path global_vault json pretty run rows_to_json =
  Scaffold.with_vault_conn vault_path global_vault (fun vault conn ->
      match run vault conn with
      | Error error ->
          Output.Stderr.error (Graph_query.show_error error);
          Ok (Output.Exit.code Internal_error)
      | Ok rows ->
          List.iter
            (fun row -> Cli_render.print_json_record ~json ~pretty (rows_to_json row))
            rows;
          Ok (Output.Exit.code Ok))

let graph_links vault_path global_vault json pretty note_id =
  graph_result vault_path global_vault json pretty
    (fun vault conn ->
      Graph_query.links conn
        ~relation_names:(Config.relation_names vault.Vault.config)
        ~note_id)
    (fun (target_note_id, edge_kind) ->
      Cli_render.graph_record "link"
        [
          ("note_id", String note_id);
          ("target_note_id", String target_note_id);
          ("edge_kind", String edge_kind);
        ])

let graph_backlinks vault_path global_vault json pretty note_id =
  graph_result vault_path global_vault json pretty
    (fun vault conn ->
      Graph_query.backlinks conn
        ~relation_names:(Config.relation_names vault.Vault.config)
        ~note_id)
    (fun (source_note_id, edge_kind) ->
      Cli_render.graph_record "backlink"
        [
          ("note_id", String note_id);
          ("source_note_id", String source_note_id);
          ("edge_kind", String edge_kind);
        ])

let graph_tagged vault_path global_vault json pretty tag =
  graph_result vault_path global_vault json pretty
    (fun _vault conn -> Graph_query.tagged conn ~tag)
    (fun note_id -> Cli_render.graph_record "tagged" [ ("note_id", String note_id); ("tag", String tag) ])

let graph_orphans vault_path global_vault json pretty =
  graph_result vault_path global_vault json pretty
    (fun vault conn ->
      Graph_query.orphans conn
        ~relation_names:(Config.relation_names vault.Vault.config)
        ())
    (fun note_id -> Cli_render.graph_record "orphan" [ ("note_id", String note_id) ])

let graph_neighborhood vault_path global_vault json pretty note_id depth =
  graph_result vault_path global_vault json pretty
    (fun vault conn ->
      Graph_query.neighborhood conn
        ~relation_names:(Config.relation_names vault.Vault.config)
        ~note_id ~depth)
    (fun (neighbor_note_id, distance) ->
      Cli_render.graph_record "neighbor"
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
      match Cli_render.parse_cypher_params params with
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
                      (fun row -> print_endline (Output.Json.to_string (Cli_render.row_json row)))
                      rows
                  else Cli_render.print_cypher_table columns rows;
                  Ok (Output.Exit.code Ok)))

let strict =
  let doc = "Exit non-zero when critical doctor checks are unhealthy." in
  Arg.(value & flag & info [ "strict" ] ~doc)

let online =
  let doc = "Run live provider checks in addition to local doctor checks." in
  Arg.(value & flag & info [ "online" ] ~doc)

let doctor_vault vault_path global_vault strict online json pretty =
  let records = ref [] in
  let has_critical = ref false in
  let add ~id ~status ~severity ~message ~remediation =
    if status = `Unhealthy && severity = `Critical then has_critical := true;
    records :=
      Cli_render.doctor_record ~id ~status ~severity ~message ~remediation
      :: !records
  in
  let add_key_check () =
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | Some value when value <> "" ->
        add ~id:"openrouter_key" ~status:`Healthy ~severity:`Info
          ~message:"OPENROUTER_API_KEY is set" ~remediation:"";
        true
    | _ ->
        add ~id:"openrouter_key" ~status:`Unhealthy ~severity:`Warning
          ~message:"OPENROUTER_API_KEY is not set"
          ~remediation:
          "set OPENROUTER_API_KEY before running sync, rebuild, vsearch, query, or embedding";
        false
  in
  begin
    let selection = Scaffold.vault_selection vault_path global_vault in
    match Vault.resolve selection with
    | Error error ->
        let message = Vault.show_error error in
        add_key_check () |> ignore;
        add ~id:"workspace" ~status:`Unhealthy ~severity:`Critical ~message
          ~remediation:
            "run from a configured workspace context, pass --workspace PATH, or configure --global"
    | Ok vault ->
        (match Vault.config_path selection with
        | Error _ -> ()
        | Ok path ->
            add ~id:"config_path" ~status:`Healthy ~severity:`Info
              ~message:("config path: " ^ path) ~remediation:"");
        add ~id:"workspace" ~status:`Healthy ~severity:`Info
          ~message:("workspace root: " ^ vault.root) ~remediation:"";
        let config = Embedding_config.of_config vault.config in
        add ~id:"config" ~status:`Healthy ~severity:`Info
          ~message:("embedding config hash: " ^ config.hash) ~remediation:"";
        let database = Scaffold.db_path (Vault.marker_dir vault.root) in
        if not (Sys.file_exists database) then
          let _key_present = add_key_check () in
          add ~id:"database" ~status:`Unhealthy ~severity:`Critical
            ~message:("database is missing: " ^ database)
            ~remediation:
              "run nema init, or nema rebuild for an initialized workspace"
        else
          match
            Db.open_vault ~path:database ~embedding_config:config
              ~index_rules_hash:(Config.index_rules_hash vault.config)
          with
          | Error (Db.Schema_mismatch message) ->
              let _key_present = add_key_check () in
              add ~id:"schema" ~status:`Unhealthy ~severity:`Critical ~message
                ~remediation:"run nema rebuild"
          | Error error ->
              let _key_present = add_key_check () in
              add ~id:"database" ~status:`Unhealthy ~severity:`Critical
                ~message:(Db.show_error error)
                ~remediation:"inspect the database or rebuild"
          | Ok conn ->
              Scaffold.with_conn_close conn (fun () ->
                  add ~id:"schema" ~status:`Healthy ~severity:`Info
                    ~message:"schema is compatible" ~remediation:"";
                  if vault.config.embedding_enabled then begin
                    (match Search.check_embedding_config conn ~embedding_config:config with
                    | Ok () ->
                        add ~id:"embedding_config" ~status:`Healthy ~severity:`Info
                          ~message:"indexed embedding config matches live config"
                          ~remediation:""
                    | Error error ->
                        add ~id:"embedding_config" ~status:`Unhealthy
                          ~severity:`Critical ~message:(Search.show_error error)
                          ~remediation:"run nema rebuild");
                    (match Health.section_embedding_coverage conn config with
                    | Ok (total, valid) ->
                        if total = valid then
                          add ~id:"embedding_coverage" ~status:`Healthy ~severity:`Info
                            ~message:
                              (Printf.sprintf
                                 "%d/%d sections have current embeddings" valid total)
                            ~remediation:""
                        else
                          add ~id:"embedding_coverage" ~status:`Unhealthy
                            ~severity:`Critical
                            ~message:
                              (Printf.sprintf
                                 "%d/%d sections have current embeddings" valid total)
                            ~remediation:"run nema rebuild"
                    | Error _ ->
                        add ~id:"embedding_coverage" ~status:`Unhealthy
                          ~severity:`Warning
                          ~message:"could not inspect embedding coverage"
                          ~remediation:"inspect database logs or rebuild")
                  end
                  else begin
                    add ~id:"embedding_config" ~status:`Skipped ~severity:`Info
                      ~message:"embeddings are disabled in config"
                      ~remediation:"set embedding.enabled = true and rebuild with embeddings";
                    add ~id:"embedding_coverage" ~status:`Skipped ~severity:`Info
                      ~message:"embedding coverage is not required while embeddings are disabled"
                      ~remediation:""
                  end;
                  add ~id:"indexes" ~status:`Healthy ~severity:`Info
                    ~message:
                      "FTS is rebuilt after structural indexing; vector index is rebuilt after embeddings"
                    ~remediation:"");
              let key_present =
                if vault.config.embedding_enabled then add_key_check () else false
              in
              if online && vault.config.embedding_enabled then
                if not key_present then
                  add ~id:"openrouter_online" ~status:`Skipped ~severity:`Warning
                    ~message:
                      "online provider probe skipped because OPENROUTER_API_KEY is missing"
                    ~remediation:
                      "set OPENROUTER_API_KEY and rerun doctor --online"
                else
                  match Sys.getenv_opt "OPENROUTER_API_KEY" with
                  | None | Some "" -> ()
                  | Some key -> (
                      match Scaffold.embed_query vault key "nema doctor" with
                      | Ok _ ->
                          add ~id:"openrouter_online" ~status:`Healthy ~severity:`Info
                            ~message:"OpenRouter embedding probe succeeded"
                            ~remediation:""
                      | Error message ->
                          add ~id:"openrouter_online" ~status:`Unhealthy
                            ~severity:`Warning ~message
                            ~remediation:
                              "check OPENROUTER_API_KEY, model availability, and network")
  end;
  List.rev !records
  |> List.iter (fun r -> Cli_render.print_json_record ~json ~pretty r);
  if strict && !has_critical then Output.Exit.code Internal_error
  else Output.Exit.code Ok

let sync_term =
  Term.(
    const sync_vault $ vault_path $ global_vault $ check $ force $ json $ pretty)

let sync_cmd =
  let doc = "Synchronize configured markdown sources with derived index state." in
  let man =
    [
      `S "DESCRIPTION";
      `P
        "Incrementally reindexes configured sources: only files whose contents \
         changed since the last run are reparsed. Use sync for ordinary file \
         edits, additions, and moves.";
      `P
        "If embeddings are enabled in config ([embedding] enabled = true), sync \
         also re-embeds new and changed sections, which requires \
         OPENROUTER_API_KEY. With embeddings disabled, sync stays fully local.";
      `P
        "sync does NOT pick up configuration changes that alter the schema \
         (note kinds, fields, relations, embedding dimensions). After such a \
         change the database fails loud with a schema mismatch; run 'nema \
         rebuild' instead.";
      `P "Flags: --check reports staleness without mutating; --force reindexes every file.";
    ]
  in
  Cmd.v (Cmd.info "sync" ~doc ~man ~exits:exit_infos) sync_term

let index_cmd =
  let doc = "Alias for sync." in
  Cmd.v (Cmd.info "index" ~doc ~exits:exit_infos) sync_term

let rebuild_cmd =
  let doc = "Recreate Nema-owned derived index state from scratch." in
  let man =
    [
      `S "DESCRIPTION";
      `P
        "Discards the derived database and rebuilds it from the configured \
         sources, reindexing every file. Required after any configuration \
         change that alters the schema: adding or changing note kinds, fields, \
         relations, or embedding dimensions. Nema fails loud with a schema \
         mismatch until you rebuild; it never migrates in place.";
      `P
        "If embeddings are enabled in config, rebuild re-embeds EVERY section, \
         not just changed ones. This calls the embedding provider for the whole \
         vault and can be slow and costly; it requires OPENROUTER_API_KEY and \
         fails up front if the key is missing. Disable embeddings in config to \
         rebuild locally.";
      `P
        "For ordinary file edits and moves that do not change the schema, use \
         'nema sync' instead — it is incremental and far cheaper.";
    ]
  in
  let term = Term.(const rebuild_vault $ vault_path $ global_vault) in
  Cmd.v (Cmd.info "rebuild" ~doc ~man ~exits:exit_infos) term

let doctor_cmd =
  let doc = "Report Nema workspace health." in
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
  let doc = "Read-only Cypher query to run against the Nema graph schema." in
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
    ~default:(command_help_default "graph")
    [
      graph_links_cmd;
      graph_backlinks_cmd;
      graph_tagged_cmd;
      graph_orphans_cmd;
      graph_neighborhood_cmd;
    ]

let skills_dir =
  let doc = "Directory to install skills into. The skill is written under DIR/nema/SKILL.md." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"DIR" ~doc)

let skills_install dir =
  match Scaffold.install_skills ~dir:(Scaffold.normalize_path dir) with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Internal_error
  | Ok written ->
      List.iter print_endline written;
      Output.Exit.code Ok

let skills_install_cmd =
  let doc = "Install Nema's bundled skills into a skills directory, overwriting existing files." in
  Cmd.v (Cmd.info "install" ~doc ~exits:exit_infos)
    Term.(const skills_install $ skills_dir)

let skills_cmd =
  let doc = "Manage Nema's bundled agent skills." in
  Cmd.group (Cmd.info "skills" ~doc ~exits:exit_infos)
    ~default:(command_help_default "skills")
    [ skills_install_cmd ]

let cmd =
  let doc = "Markdown parser and query engine for linked notes." in
  Cmd.group (Cmd.info "nema" ~version:Scaffold.version ~doc ~exits:exit_infos)
    ~default:help_default
    [
      parse_cmd;
      init_cmd;
      sync_cmd;
      index_cmd;
      rebuild_cmd;
      doctor_cmd;
      search_cmd;
      vsearch_cmd;
      query_cmd;
      cypher_cmd;
      graph_cmd;
      note_cmd;
      skills_cmd;
    ]

let () =
  exit (Cmd.eval' ~term_err:(Output.Exit.code Usage_error) cmd)
