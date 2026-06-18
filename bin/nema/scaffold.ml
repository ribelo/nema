open Nema

type vault_error = [ `Error of string | `Exit of int * string ]

let version = "dev"

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error message -> Error message

let rec mkdir_p path =
  if path = "" || Sys.file_exists path then ()
  else (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)

let normalize_path path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

let db_path marker = Filename.concat marker "db"

let read_lock_holder path =
  try
    match String.trim (In_channel.with_open_bin path In_channel.input_all) with
    | "" -> "unknown"
    | pid -> pid
  with Sys_error _ -> "unknown"

let is_lock_error message =
  String.starts_with ~prefix:"workspace is locked by another nema process" message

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
               "workspace is locked by another nema process: %s (pid %s)" path
               (read_lock_holder path))
      | exception Unix.Unix_error (_, _, message) -> Error message
      | () ->
          Unix.ftruncate fd 0;
          ignore
            (Unix.write_substring fd
               (string_of_int (Unix.getpid ()))
               0
               (String.length (string_of_int (Unix.getpid ()))));
          f ())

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
          "# Nema\n\nThis directory contains Nema's local database and lock file.\n")

let write_default_config marker =
  let path = Filename.concat marker "config.toml" in
  if not (Sys.file_exists path) then
    Out_channel.with_open_bin path (fun channel ->
        output_string channel Config.default_config_toml)

let vault_selection vault_path global_vault =
  if global_vault then Vault.Global
  else match vault_path with Some path -> Explicit path | None -> Auto (Sys.getcwd ())

let resolve_init_root vault_path global_vault positional =
  match (global_vault, vault_path, positional) with
  | true, None, None -> (
      match Vault.resolve Global with
      | Ok vault -> Ok vault.Vault.root
      | Error error -> Error (Vault.show_error error))
  | true, _, _ -> Error "--global cannot be combined with --workspace or PATH"
  | false, Some _, Some _ -> Error "--workspace cannot be combined with PATH"
  | false, Some path, None | false, None, Some path -> Ok (normalize_path path)
  | false, None, None ->
      Error "workspace root is required; pass PATH, --workspace PATH, or --global"

let open_vault_conn vault =
  let marker = Vault.marker_dir vault.Vault.root in
  let database = db_path marker in
  if not (Sys.file_exists database) then
        Error
          (`Exit
            ( Output.Exit.code Usage_error,
              "workspace is not initialized at " ^ marker ^ "; run nema init first" ))
  else
    match
      Db.open_vault ~path:database
        ~embedding_config:(Embedding_config.of_config vault.config)
        ~index_rules_hash:(Config.index_rules_hash vault.config)
    with
    | Error (Db.Schema_mismatch message) ->
        Error (`Exit (Output.Exit.code Usage_error, message))
    | Error error -> Error (`Error (Db.show_error error))
    | Ok conn -> Ok conn

let with_conn_close conn f =
  Fun.protect ~finally:(fun () -> ignore (Db.Connection.close conn)) f

let resolve_open_vault vault_path global_vault =
  match Vault.resolve (vault_selection vault_path global_vault) with
  | Error error -> Error (`Error (Vault.show_error error))
  | Ok vault -> (
      match open_vault_conn vault with
      | Error _ as error -> error
      | Ok conn -> Ok (vault, conn))

let with_conn_close conn f =
  Fun.protect ~finally:(fun () -> ignore (Db.Connection.close conn)) f

let with_vault vault_path global_vault f =
  try
    match Vault.resolve (vault_selection vault_path global_vault) with
    | Error error ->
        let message = Vault.show_error error in
        Output.Stderr.error message;
        Output.Exit.code Usage_error
    | Ok vault -> (
        match f vault with
        | Error (`Exit (code, message)) ->
            Output.Stderr.error message;
            code
        | Error (`Error message) ->
            Output.Stderr.error message;
            Output.Exit.code Internal_error
        | Ok code -> code)
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let with_vault_conn vault_path global_vault f =
  with_vault vault_path global_vault (fun vault ->
      match open_vault_conn vault with
      | Error _ as error -> error
      | Ok conn -> with_conn_close conn (fun () -> f vault conn))

let require_api_key () =
  match Sys.getenv_opt "OPENROUTER_API_KEY" with
  | None | Some "" ->
      Error (Output.Exit.code Usage_error, "OPENROUTER_API_KEY is required for search embeddings")
  | Some key -> Ok key

let require_embeddings_enabled vault action =
  if vault.Vault.config.embedding_enabled then Ok ()
  else
    Error
      ( Output.Exit.code Usage_error,
        action ^ " requires embeddings; set embedding.enabled = true and rebuild with embeddings" )

let with_vault_and_key vault_path global_vault f =
  with_vault vault_path global_vault (fun vault ->
      match require_embeddings_enabled vault "this command" with
      | Error (code, message) -> Error (`Exit (code, message))
      | Ok () -> (
          match require_api_key () with
          | Error (code, message) -> Error (`Exit (code, message))
          | Ok key -> f vault key))

let run_effect pp_error eff =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt eff with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error -> Error (Format.asprintf "%a" (Eta.Cause.pp pp_error) error)

let run_effect_with_http pp_error f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let rt = Eta_eio.Runtime.create ~sw ~clock () in
  let client = Eta_http_eio.Client.make ~sw ~net:(Eio.Stdenv.net env) ~clock () in
  match Eta.Runtime.run rt (f client) with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error -> Error (Format.asprintf "%a" (Eta.Cause.pp pp_error) error)

let embedding_provider client vault api_key =
  Indexer.openrouter_embedding_provider client ~api_key
    ~model_id:vault.Vault.config.embedding_model
    ~dimensions:vault.config.embedding_dimensions

let embed_query vault key query =
  let api_key = Eta_ai.api_key key in
  let embed client = Query_embed.embed ~http:client ~api_key vault.Vault.config query in
  run_effect_with_http Query_embed.pp_error embed

let with_embedded_conn vault_path global_vault query f =
  with_vault_and_key vault_path global_vault (fun vault key ->
      match embed_query vault key query with
      | Error message -> Error (`Error message)
      | Ok query_vec -> (
          match open_vault_conn vault with
          | Error _ as error -> error
          | Ok conn ->
              with_conn_close conn (fun () ->
                  f vault conn query_vec)))

let run_embedding_phase conn vault key =
  let api_key = Eta_ai.api_key key in
  run_effect_with_http Indexer.pp_error (fun client ->
      Indexer.embed_pending conn ~workspace_root:vault.Vault.root (embedding_provider client vault api_key) ())

let validate_search_args query top =
  if String.trim query = "" then Error "search query must not be empty"
  else if top <= 0 then Error "--top must be positive"
  else Ok ()

let hydrate_hits conn ~backlinks_cap fused =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (section_id, score) :: rest -> (
        match Search.hydrate_hit conn ~backlinks_cap ~section_id with
        | Error error -> Error (Search.show_error error)
        | Ok None -> loop acc rest
        | Ok (Some hit) -> loop ((score, hit) :: acc) rest)
  in
  loop [] fused

let output_ranked_hits conn ~backlinks_cap ~json ~pretty ranked =
  match hydrate_hits conn ~backlinks_cap ranked with
  | Error message ->
      Output.Stderr.error message;
      Output.Exit.code Internal_error
  | Ok hits ->
      List.iter
        (fun (score, hit) ->
          Cli_render.print_json_record ~json ~pretty
            (Cli_render.search_hit_json score hit))
        hits;
      Output.Exit.code Ok

let read_json_argument = function
  | "-" -> Ok (In_channel.input_all stdin)
  | text -> Ok text

let parse_frontmatter_flags flags =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | flag :: rest -> (
        match Note.parse_frontmatter_flag flag with
        | Error error -> Error (Note.show_error error)
        | Ok field -> loop (field :: acc) rest)
  in
  loop [] flags
