open Cmdliner
open Indago

let version = "dev"

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error message -> Error message

let render_json ~json ~pretty value =
  let mode =
    Output.Mode.resolve
      ~json:(if json then Some true else None)
      ~pretty:(if pretty then Some true else None)
      ()
  in
  Output.Json.to_string ~pretty:(mode = Output.Mode.Pretty) value

let parse_file json pretty path =
  try
    match read_file path with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok source -> (
        match Parser.parse source with
        | Error error ->
            Output.Stderr.error (Format.asprintf "%a" Parse_error.pp error);
            Output.Exit.code Usage_error
        | Ok document ->
            document |> Json_view.of_document |> render_json ~json ~pretty
            |> print_endline;
            Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let json =
  let doc = "Emit compact JSON, even when stdout is a TTY." in
  Arg.(value & flag & info [ "json" ] ~doc)

let pretty =
  let doc = "Emit pretty-printed JSON." in
  Arg.(value & flag & info [ "pretty" ] ~doc)

let file =
  let doc = "Markdown file to parse." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE" ~doc)

let exit_infos =
  let open Cmd.Exit in
  [
    info (Output.Exit.code Ok) ~doc:"Command completed successfully.";
    info (Output.Exit.code Usage_error) ~doc:"Input file or markdown parse error.";
    info (Output.Exit.code Internal_error) ~doc:"Unexpected internal error or file I/O error.";
  ]

let parse_cmd =
  let doc = "Parse a markdown file and emit its document JSON." in
  let term = Term.(const parse_file $ json $ pretty $ file) in
  Cmd.v (Cmd.info "parse" ~doc ~exits:exit_infos) term

let vault_path =
  let doc = "Use PATH as the vault root instead of discovering one from the current directory." in
  Arg.(value & opt (some string) None & info [ "vault" ] ~docv:"PATH" ~doc)

let global_vault =
  let doc = "Use the global Indago vault instead of local discovery." in
  Arg.(value & flag & info [ "global" ] ~doc)

let template =
  let doc = "Append template NAME from the vault or global template directory." in
  Arg.(value & opt (some string) None & info [ "template" ] ~docv:"NAME" ~doc)

let edit =
  let doc = "Open the new note with the EDITOR environment variable after creating it." in
  Arg.(value & flag & info [ "edit" ] ~doc)

let title =
  let doc = "Title for the new note." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"TITLE" ~doc)

let vault_selection vault_path global_vault =
  if global_vault then Vault.Global
  else match vault_path with Some path -> Explicit path | None -> Auto (Sys.getcwd ())

let normalize_path path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

let rec mkdir_p path =
  if path = "" || Sys.file_exists path then ()
  else (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)

let read_lock_holder path =
  try
    match String.trim (In_channel.with_open_bin path In_channel.input_all) with
    | "" -> "unknown"
    | pid -> pid
  with Sys_error _ -> "unknown"

let is_lock_error message =
  String.starts_with ~prefix:"vault is locked by another indago process" message

let with_lock_file path f =
  let fd = Unix.openfile path [ Unix.O_CREAT; Unix.O_RDWR ] 0o644 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      match Unix.lockf fd Unix.F_TLOCK 0 with
      | exception Unix.Unix_error (Unix.EACCES, _, _)
      | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
          Error
            (Printf.sprintf
               "vault is locked by another indago process: %s (pid %s)" path
               (read_lock_holder path))
      | exception Unix.Unix_error (_, _, message) -> Error message
      | () ->
          Unix.ftruncate fd 0;
          ignore (Unix.write_substring fd (string_of_int (Unix.getpid ())) 0
                    (String.length (string_of_int (Unix.getpid ()))));
          f ())

let db_path marker = Filename.concat marker "db"

let rec remove_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | exception Unix.Unix_error (_, _, message) -> failwith message
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
      Sys.readdir path
      |> Array.iter (fun name -> remove_path (Filename.concat path name));
      Unix.rmdir path
  | _ -> Unix.unlink path

let remove_database_artifacts database =
  let dir = Filename.dirname database in
  let base = Filename.basename database in
  if Sys.file_exists dir then
    Sys.readdir dir
    |> Array.iter (fun name ->
           if String.equal name base || String.starts_with ~prefix:(base ^ ".") name
           then remove_path (Filename.concat dir name))

let write_readme marker =
  let path = Filename.concat marker "README.md" in
  if not (Sys.file_exists path) then
    Out_channel.with_open_bin path (fun channel ->
        output_string channel
          "# Indago\n\nThis directory contains Indago's local database and lock file.\n")

let resolve_init_root vault_path global_vault positional =
  match (global_vault, vault_path, positional) with
  | true, None, None -> Ok (Vault.global_root ())
  | true, _, _ -> Error "--global cannot be combined with --vault or PATH"
  | false, Some _, Some _ -> Error "--vault cannot be combined with PATH"
  | false, Some path, None | false, None, Some path -> Ok (normalize_path path)
  | false, None, None -> Ok (Sys.getcwd ())

let init_vault vault_path global_vault positional =
  try
    match resolve_init_root vault_path global_vault positional with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok root ->
        let root = normalize_path root in
        mkdir_p root;
        let marker = Vault.marker_dir root in
        mkdir_p marker;
        let database = db_path marker in
        if Sys.file_exists database then (
          Output.Stderr.error
            ("vault already initialized at " ^ marker ^ "; delete .indago/ to recreate");
          Output.Exit.code Usage_error)
        else
          with_lock_file (Filename.concat marker "lock") (fun () ->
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
                      write_readme marker;
                      Ok marker))
          |> (function
          | Error message ->
              Output.Stderr.error message;
              if is_lock_error message then Output.Exit.code Usage_error
              else Output.Exit.code Internal_error
          | Ok marker ->
              print_endline marker;
              Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let note_new vault_path global_vault template edit title =
  try
    match Vault.resolve (vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault -> (
        match Note.create ~vault ~title ~template ~edit () with
        | Error message ->
            Output.Stderr.error message;
            Output.Exit.code Internal_error
        | Ok path ->
            print_endline path;
            Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let note_new_cmd =
  let doc = "Create a new Zettelkasten note." in
  let term =
    Term.(
      const note_new $ vault_path $ global_vault $ template $ edit $ title)
  in
  Cmd.v (Cmd.info "new" ~doc ~exits:exit_infos) term

let note_cmd =
  let doc = "Create and manage notes." in
  Cmd.group (Cmd.info "note" ~doc ~exits:exit_infos) [ note_new_cmd ]

let force =
  let doc = "Ignore freshness and reindex every markdown file." in
  Arg.(value & flag & info [ "force" ] ~doc)

let no_embed =
  let doc = "Skip the embedding phase." in
  Arg.(value & flag & info [ "no-embed" ] ~doc)

let summary_json (summary : Indexer.summary) =
  Output.Json.Object
    [
      ("files_scanned", Int summary.files_scanned);
      ("files_indexed", Int summary.files_indexed);
      ("files_skipped", Int summary.files_skipped);
      ("files_failed", Int summary.files_failed);
    ]

let embedding_summary_json (summary : Indexer.embedding_summary) =
  Output.Json.Object
    [
      ("sections_scanned", Int summary.sections_scanned);
      ("sections_embedded", Int summary.sections_embedded);
      ("sections_skipped", Int summary.sections_skipped);
      ("sections_failed", Int summary.sections_failed);
    ]

let search_hit_json score (hit : Search.hit) =
  Output.Json.Object
    [
      ("kind", String "hit");
      ("score", Float score);
      ("section_id", String hit.section_id);
      ("note_id", String hit.note_id);
      ("note_title", String hit.note_title);
      ("note_path", String hit.note_path);
      ("heading", String hit.heading);
      ("heading_breadcrumb", String hit.heading_breadcrumb);
      ("byte_start", Int hit.byte_start);
      ("byte_end", Int hit.byte_end);
    ]

let print_json_record ~json ~pretty record =
  print_endline (render_json ~json ~pretty record)

let run_effect pp_error effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt effect with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error -> Error (Format.asprintf "%a" (Eta.Cause.pp pp_error) error)

let run_search_effect effect =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  let client = Eta_http.Client.make ~sw ~net:(Eio.Stdenv.net env) () in
  match Eta.Runtime.run rt (effect client) with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error ->
      Error (Format.asprintf "%a" (Eta.Cause.pp Query_embed.pp_error) error)

let run_effect_with_http pp_error f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  let client = Eta_http.Client.make ~sw ~net:(Eio.Stdenv.net env) () in
  match Eta.Runtime.run rt (f client) with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error -> Error (Format.asprintf "%a" (Eta.Cause.pp pp_error) error)

let embedding_provider client vault api_key =
  Indexer.openrouter_embedding_provider client ~api_key
    ~model_id:vault.Vault.config.embedding_model
    ~dimensions:vault.config.embedding_dimensions

let run_embedding_phase conn vault key =
  let api_key = Eta_ai.api_key key in
  run_effect_with_http Indexer.pp_error (fun client ->
      Indexer.embed_pending conn (embedding_provider client vault api_key) ())

let print_phase phase summary =
  print_endline
    (Output.Json.to_string
       (Output.Json.Object [ ("phase", String phase); ("summary", summary) ]))

let index_vault vault_path global_vault force no_embed =
  try
    match Vault.resolve (vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault ->
        let marker = Vault.marker_dir vault.root in
        let database = db_path marker in
        if not (Sys.file_exists database) then (
          Output.Stderr.error
            ("vault is not initialized at " ^ marker ^ "; run indago init first");
          Output.Exit.code Usage_error)
        else
          with_lock_file (Filename.concat marker "lock") (fun () ->
              match
	                Db.open_vault ~path:database
	                  ~embedding_config:(Embedding_config.of_config vault.config)
              with
              | Error (Db.Schema_mismatch message) ->
                  Ok (`Exit (Output.Exit.code Usage_error, message))
              | Error error -> Error (Db.show_error error)
              | Ok conn ->
                  Fun.protect
                    ~finally:(fun () -> ignore (Db.Connection.close conn))
                    (fun () ->
                      match
                        run_effect Indexer.pp_error
                          (Indexer.index_vault conn ~vault ~force)
                      with
                      | Error _ as error -> error
                      | Ok summary ->
                          print_endline
                            (Output.Json.to_string
                               (Output.Json.Object
                                  [
                                    ("phase", String "structural");
                                    ("summary", summary_json summary);
                                  ]));
                          if no_embed then Ok (`Code (Output.Exit.code Ok))
                          else
                            match Sys.getenv_opt "OPENROUTER_API_KEY" with
                            | None | Some "" ->
                                Output.Stderr.error
                                  "OPENROUTER_API_KEY is required for embeddings; use --no-embed to skip";
                                Ok (`Code (Output.Exit.code Usage_error))
                            | Some key -> (
                                let api_key = Eta_ai.api_key key in
                                let result =
                                  run_effect_with_http Indexer.pp_error
                                    (fun client ->
	                                      let provider =
	                                        Indexer.openrouter_embedding_provider
	                                          client ~api_key
	                                          ~model_id:vault.config.embedding_model
	                                          ~dimensions:
	                                            vault.config.embedding_dimensions
                                      in
                                      Indexer.embed_pending conn provider ())
                                in
                                match result with
                                | Error _ as error -> error
                                | Ok summary ->
                                    print_endline
                                      (Output.Json.to_string
                                         (Output.Json.Object
                                            [
                                              ("phase", String "embedding");
                                              ( "summary",
                                                embedding_summary_json summary );
                                            ]));
                                    Ok (`Code (Output.Exit.code Ok)))))
          |> (function
          | Error message ->
              Output.Stderr.error message;
              if is_lock_error message then Output.Exit.code Usage_error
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
    match Vault.resolve (vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault ->
        let marker = Vault.marker_dir vault.root in
        let database = db_path marker in
        if (not no_embed) && Option.is_none (Sys.getenv_opt "OPENROUTER_API_KEY")
        then (
          Output.Stderr.error
            "OPENROUTER_API_KEY is required for rebuild embeddings; use --no-embed to skip";
          Output.Exit.code Usage_error)
        else (
          mkdir_p marker;
          with_lock_file (Filename.concat marker "lock") (fun () ->
              try
                remove_database_artifacts database;
                match
                  Db.open_fresh ~path:database
                    ~embedding_config:(Embedding_config.of_config vault.config)
                with
                | Error error -> Error (Db.show_error error)
                | Ok conn ->
                    Fun.protect
                      ~finally:(fun () -> ignore (Db.Connection.close conn))
                      (fun () ->
                        match
                          run_effect Indexer.pp_error
                            (Indexer.index_vault conn ~vault ~force:true)
                        with
                        | Error _ as error -> error
                        | Ok summary ->
                            print_phase "structural" (summary_json summary);
                            if no_embed then Ok (`Code (Output.Exit.code Ok))
                            else
                              match Sys.getenv_opt "OPENROUTER_API_KEY" with
                              | None | Some "" ->
                                  Ok
                                    (`Exit
                                      ( Output.Exit.code Usage_error,
                                        "OPENROUTER_API_KEY is required for rebuild embeddings" ))
                              | Some key -> (
                                  match run_embedding_phase conn vault key with
                                  | Error _ as error -> error
                                  | Ok summary ->
                                      print_phase "embedding"
                                        (embedding_summary_json summary);
                                      Ok (`Code (Output.Exit.code Ok))))
              with exn -> Error (Printexc.to_string exn))
          |> function
          | Error message ->
              Output.Stderr.error message;
              if is_lock_error message then Output.Exit.code Usage_error
              else Output.Exit.code Internal_error
          | Ok (`Exit (code, message)) ->
              Output.Stderr.error message;
              code
          | Ok (`Code code) -> code)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let open_vault_conn vault =
  let marker = Vault.marker_dir vault.Vault.root in
  let database = db_path marker in
  if not (Sys.file_exists database) then
    Error
      (`Exit
        ( Output.Exit.code Usage_error,
          "vault is not initialized at " ^ marker ^ "; run indago init first" ))
  else
    match
	      Db.open_vault ~path:database
	        ~embedding_config:(Embedding_config.of_config vault.config)
    with
    | Error (Db.Schema_mismatch message) ->
        Error (`Exit (Output.Exit.code Usage_error, message))
    | Error error -> Error (`Error (Db.show_error error))
    | Ok conn -> Ok conn

let resolve_open_vault vault_path global_vault =
  match Vault.resolve (vault_selection vault_path global_vault) with
  | Error message -> Error (`Error message)
  | Ok vault -> (
      match open_vault_conn vault with
      | Error _ as error -> error
      | Ok conn -> Ok (vault, conn))

let hydrate_hits conn fused =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (section_id, score) :: rest -> (
        match Search.hydrate_hit conn ~section_id with
        | Error error -> Error (Search.show_error error)
        | Ok None -> loop acc rest
        | Ok (Some hit) -> loop ((score, hit) :: acc) rest)
  in
  loop [] fused

let output_ranked_hits conn ~json ~pretty ranked =
  match hydrate_hits conn ranked with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Internal_error
  | Ok hits ->
      List.iter
        (fun (score, hit) ->
          print_json_record ~json ~pretty (search_hit_json score hit))
        hits;
      Output.Exit.code Ok

let validate_search_args query top =
  if String.trim query = "" then Error "search query must not be empty"
  else if top <= 0 then Error "--top must be positive"
  else Ok ()

let search_vault vault_path global_vault top json pretty query =
  try
    match validate_search_args query top with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok () -> (
        match resolve_open_vault vault_path global_vault with
        | Error (`Exit (code, message)) ->
            Output.Stderr.error message;
            code
        | Error (`Error message) ->
            Output.Stderr.error message;
            Output.Exit.code Internal_error
        | Ok (_, conn) ->
            Fun.protect
              ~finally:(fun () -> ignore (Db.Connection.close conn))
              (fun () ->
                match Search.bm25 conn ~query ~top_k:top with
                | Error error ->
                    Output.Stderr.error (Search.show_error error);
                    Output.Exit.code Internal_error
                | Ok bm25 -> output_ranked_hits conn ~json ~pretty bm25))
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let embed_query vault key query =
  let api_key = Eta_ai.api_key key in
  let embed client =
    Query_embed.embed ~http:client ~api_key vault.Vault.config query
  in
  run_search_effect embed

let vsearch_vault vault_path global_vault top json pretty query =
  try
    match validate_search_args query top with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok () ->
        begin
	                match Sys.getenv_opt "OPENROUTER_API_KEY" with
                | None | Some "" ->
                    Output.Stderr.error
                      "OPENROUTER_API_KEY is required for search embeddings";
                    Output.Exit.code Usage_error
                | Some key ->
                    begin
                      match Vault.resolve (vault_selection vault_path global_vault) with
                      | Error message ->
                          Output.Stderr.error message;
                          Output.Exit.code Internal_error
                      | Ok vault ->
                          begin
	                            match embed_query vault key query with
                            | Error message ->
                                Output.Stderr.error message;
                                Output.Exit.code Internal_error
                            | Ok query_vec ->
                                begin
                                  match open_vault_conn vault with
                                  | Error (`Exit (code, message)) ->
                                      Output.Stderr.error message;
                                      code
                                  | Error (`Error message) ->
                                      Output.Stderr.error message;
                                      Output.Exit.code Internal_error
                                  | Ok conn ->
                                      Fun.protect
                                        ~finally:(fun () ->
                                          ignore (Db.Connection.close conn))
                                        (fun () ->
	                                          match
	                                            Search.vector conn
	                                              ~embedding_config:
	                                                (Embedding_config.of_config
	                                                   vault.config)
	                                              ~query_vec
	                                              ~top_k:top
                                          with
                                          | Error error ->
                                              Output.Stderr.error
                                                (Search.show_error error);
                                              Output.Exit.code Internal_error
                                          | Ok vector ->
                                              output_ranked_hits conn ~json
                                                ~pretty vector)
	        end
                    end
              end
        end
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let query_vault vault_path global_vault top json pretty query =
  try
    match validate_search_args query top with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok () ->
        begin
	                match Sys.getenv_opt "OPENROUTER_API_KEY" with
                | None | Some "" ->
                    Output.Stderr.error
                      "OPENROUTER_API_KEY is required for search embeddings";
                    Output.Exit.code Usage_error
                | Some key ->
                    begin
                      match Vault.resolve (vault_selection vault_path global_vault) with
                      | Error message ->
                          Output.Stderr.error message;
                          Output.Exit.code Internal_error
                      | Ok vault ->
                          begin
	                            match embed_query vault key query with
                            | Error message ->
                                Output.Stderr.error message;
                                Output.Exit.code Internal_error
                            | Ok query_vec ->
                                begin
                                  match open_vault_conn vault with
                                  | Error (`Exit (code, message)) ->
                                      Output.Stderr.error message;
                                      code
                                  | Error (`Error message) ->
                                      Output.Stderr.error message;
                                      Output.Exit.code Internal_error
                                  | Ok conn ->
                                      Fun.protect
                                        ~finally:(fun () ->
                                          ignore (Db.Connection.close conn))
                                        (fun () ->
                                          match Search.bm25 conn ~query
                                                  ~top_k:top with
                                          | Error error ->
                                              Output.Stderr.error
                                                (Search.show_error error);
                                              Output.Exit.code Internal_error
                                          | Ok bm25 ->
                                              begin
                                                match
	                                                  Search.vector conn ~query_vec
	                                                    ~embedding_config:
	                                                      (Embedding_config.of_config
	                                                         vault.config)
	                                                    ~top_k:top
                                                with
                                                | Error error ->
                                                    Output.Stderr.error
                                                      (Search.show_error error);
                                                    Output.Exit.code Internal_error
                                                | Ok vector ->
                                                    let fused =
                                                      Search.rrf ~bm25 ~vector
                                                        ~top_k:top ()
                                                    in
                                                    output_ranked_hits conn ~json
                                                      ~pretty fused
                                              end)
	        end
                    end
              end
        end
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let graph_record kind fields = Output.Json.Object (("kind", Output.Json.String kind) :: fields)

let graph_result vault_path global_vault json pretty run rows_to_json =
  try
    match resolve_open_vault vault_path global_vault with
    | Error (`Exit (code, message)) ->
        Output.Stderr.error message;
        code
    | Error (`Error message) ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok (_, conn) ->
        Fun.protect
          ~finally:(fun () -> ignore (Db.Connection.close conn))
          (fun () ->
            match run conn with
            | Error error ->
                Output.Stderr.error (Graph_query.show_error error);
                Output.Exit.code Internal_error
            | Ok rows ->
                List.iter
                  (fun row -> print_json_record ~json ~pretty (rows_to_json row))
                  rows;
                Output.Exit.code Ok)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let graph_links vault_path global_vault json pretty note_id =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.links conn ~note_id)
    (fun (target_note_id, edge_kind) ->
      graph_record "link"
        [
          ("note_id", String note_id);
          ("target_note_id", String target_note_id);
          ("edge_kind", String edge_kind);
        ])

let graph_backlinks vault_path global_vault json pretty note_id =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.backlinks conn ~note_id)
    (fun (source_note_id, edge_kind) ->
      graph_record "backlink"
        [
          ("note_id", String note_id);
          ("source_note_id", String source_note_id);
          ("edge_kind", String edge_kind);
        ])

let graph_tagged vault_path global_vault json pretty tag =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.tagged conn ~tag)
    (fun note_id -> graph_record "tagged" [ ("note_id", String note_id); ("tag", String tag) ])

let graph_orphans vault_path global_vault json pretty =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.orphans conn ())
    (fun note_id -> graph_record "orphan" [ ("note_id", String note_id) ])

let graph_neighborhood vault_path global_vault json pretty note_id depth =
  graph_result vault_path global_vault json pretty
    (fun conn -> Graph_query.neighborhood conn ~note_id ~depth)
    (fun (neighbor_note_id, distance) ->
      graph_record "neighbor"
        [
          ("note_id", String note_id);
          ("neighbor_note_id", String neighbor_note_id);
          ("distance", Int distance);
        ])

type doctor_status = Healthy | Unhealthy | Skipped
type doctor_severity = Info | Warning | Critical

let doctor_status_string = function
  | Healthy -> "healthy"
  | Unhealthy -> "unhealthy"
  | Skipped -> "skipped"

let doctor_severity_string = function
  | Info -> "info"
  | Warning -> "warning"
  | Critical -> "critical"

let doctor_record ~id ~status ~severity ~message ~remediation =
  Output.Json.Object
    [
      ("kind", String "check");
      ("id", String id);
      ("status", String (doctor_status_string status));
      ("severity", String (doctor_severity_string severity));
      ("message", String message);
      ("remediation", String remediation);
    ]

let int_query_result conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(int "count") ())
  |> Result.map (function [ value ] -> Some (Int64.to_int value) | _ -> None)

let section_embedding_coverage conn config =
  Db.Connection.query conn
    (Db.Query.raw
       ~cypher:"MATCH (s:Section) RETURN s.embedding_config_hash"
       ~decode:Db.Decode.(value "s.embedding_config_hash")
       ())
  |> Result.map (fun hashes ->
         let valid =
           hashes
           |> List.filter (function
                | Db.Value.String hash -> String.equal hash config.Embedding_config.hash
                | _ -> false)
           |> List.length
         in
         (List.length hashes, valid))

let doctor_vault vault_path global_vault strict online json pretty =
  let records = ref [] in
  let has_critical = ref false in
  let add ~id ~status ~severity ~message ~remediation =
    if status = Unhealthy && severity = Critical then has_critical := true;
    records :=
      doctor_record ~id ~status ~severity ~message ~remediation :: !records
  in
  let add_key_check () =
    match Sys.getenv_opt "OPENROUTER_API_KEY" with
    | Some value when value <> "" ->
        add ~id:"openrouter_key" ~status:Healthy ~severity:Info
          ~message:"OPENROUTER_API_KEY is set" ~remediation:"";
        true
    | _ ->
        add ~id:"openrouter_key" ~status:Unhealthy ~severity:Warning
          ~message:"OPENROUTER_API_KEY is not set"
          ~remediation:
            "set OPENROUTER_API_KEY before running embedding, vsearch, query, or rebuild";
        false
  in
  begin
    match Vault.resolve (vault_selection vault_path global_vault) with
  | Error message ->
      add ~id:"vault" ~status:Unhealthy ~severity:Critical ~message
        ~remediation:"run from a vault, pass --vault PATH, or run indago init"
  | Ok vault ->
      add ~id:"vault" ~status:Healthy ~severity:Info
        ~message:("vault root: " ^ vault.root) ~remediation:"";
      let config = Embedding_config.of_config vault.config in
      add ~id:"config" ~status:Healthy ~severity:Info
        ~message:("embedding config hash: " ^ config.hash) ~remediation:"";
      let database = db_path (Vault.marker_dir vault.root) in
      if not (Sys.file_exists database) then
        add ~id:"database" ~status:Unhealthy ~severity:Critical
          ~message:("database is missing: " ^ database)
          ~remediation:"run indago init, or indago rebuild for an initialized vault"
      else
        match Db.open_vault ~path:database ~embedding_config:config with
        | Error (Db.Schema_mismatch message) ->
            add ~id:"schema" ~status:Unhealthy ~severity:Critical ~message
              ~remediation:"run indago rebuild"
        | Error error ->
            add ~id:"database" ~status:Unhealthy ~severity:Critical
              ~message:(Db.show_error error) ~remediation:"inspect the database or rebuild"
        | Ok conn ->
            Fun.protect
              ~finally:(fun () -> ignore (Db.Connection.close conn))
              (fun () ->
                add ~id:"schema" ~status:Healthy ~severity:Info
                  ~message:"schema is compatible" ~remediation:"";
                (match Search.check_embedding_config conn ~embedding_config:config with
                | Ok () ->
                    add ~id:"embedding_config" ~status:Healthy ~severity:Info
                      ~message:"indexed embedding config matches live config"
                      ~remediation:""
                | Error error ->
                    add ~id:"embedding_config" ~status:Unhealthy
                      ~severity:Critical ~message:(Search.show_error error)
                      ~remediation:"run indago rebuild");
                (match section_embedding_coverage conn config with
                | Ok (total, valid) ->
                    if total = valid then
                      add ~id:"embedding_coverage" ~status:Healthy
                        ~severity:Info
                        ~message:
                          (Printf.sprintf
                             "%d/%d sections have current embeddings" valid
                             total)
                        ~remediation:""
                    else
                      add ~id:"embedding_coverage" ~status:Unhealthy
                        ~severity:Critical
                        ~message:
                          (Printf.sprintf
                             "%d/%d sections have current embeddings" valid
                             total)
                        ~remediation:"run indago rebuild"
                | Error _ ->
                    add ~id:"embedding_coverage" ~status:Unhealthy
                      ~severity:Warning
                      ~message:"could not inspect embedding coverage"
                      ~remediation:"inspect database logs or rebuild");
		                add ~id:"indexes" ~status:Healthy ~severity:Info
		                  ~message:"FTS is rebuilt after structural indexing; vector index is rebuilt after embeddings"
		                  ~remediation:"");
      let key_present = add_key_check () in
      if online then
        if not key_present then
          add ~id:"openrouter_online" ~status:Skipped ~severity:Warning
            ~message:"online provider probe skipped because OPENROUTER_API_KEY is missing"
            ~remediation:"set OPENROUTER_API_KEY and rerun doctor --online"
        else
          match Sys.getenv_opt "OPENROUTER_API_KEY" with
          | None | Some "" -> ()
          | Some key -> (
              match embed_query vault key "indago doctor" with
              | Ok _ ->
                  add ~id:"openrouter_online" ~status:Healthy ~severity:Info
                    ~message:"OpenRouter embedding probe succeeded"
                    ~remediation:""
              | Error message ->
	                  add ~id:"openrouter_online" ~status:Unhealthy
	                    ~severity:Warning ~message
	                    ~remediation:"check OPENROUTER_API_KEY, model availability, and network")
      else ()
  end;
  List.rev !records
  |> List.iter (fun record -> print_json_record ~json ~pretty record);
  if strict && !has_critical then Output.Exit.code Internal_error
  else Output.Exit.code Ok

let init_path =
  let doc = "Vault root to initialize. Defaults to the current directory." in
  Arg.(value & pos 0 (some string) None & info [] ~docv:"PATH" ~doc)

let init_cmd =
  let doc = "Initialize an Indago vault database." in
  let term = Term.(const init_vault $ vault_path $ global_vault $ init_path) in
  Cmd.v (Cmd.info "init" ~doc ~exits:exit_infos) term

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

let strict =
  let doc = "Exit non-zero when critical doctor checks are unhealthy." in
  Arg.(value & flag & info [ "strict" ] ~doc)

let online =
  let doc = "Run live provider checks in addition to local doctor checks." in
  Arg.(value & flag & info [ "online" ] ~doc)

let doctor_cmd =
  let doc = "Report Indago vault health." in
  let term =
    Term.(
      const doctor_vault $ vault_path $ global_vault $ strict $ online $ json
      $ pretty)
  in
  Cmd.v (Cmd.info "doctor" ~doc ~exits:exit_infos) term

let top =
  let doc = "Maximum number of search hits to return." in
  Arg.(value & opt int 20 & info [ "top" ] ~docv:"N" ~doc)

let search_query =
  let doc = "Search query text." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY" ~doc)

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
  Cmd.group (Cmd.info "indago" ~version ~doc ~exits:exit_infos)
    [
      parse_cmd;
	      init_cmd;
	      index_cmd;
	      rebuild_cmd;
	      doctor_cmd;
	      search_cmd;
      vsearch_cmd;
      query_cmd;
      graph_cmd;
      note_cmd;
    ]

let () =
  exit (Cmd.eval' ~term_err:(Output.Exit.code Usage_error) cmd)
