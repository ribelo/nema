open Indago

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
          "# Indago\n\nThis directory contains Indago's local database and lock file.\n")

let vault_selection vault_path global_vault =
  if global_vault then Vault.Global
  else match vault_path with Some path -> Explicit path | None -> Auto (Sys.getcwd ())

let resolve_init_root vault_path global_vault positional =
  match (global_vault, vault_path, positional) with
  | true, None, None -> Ok (Vault.global_root ())
  | true, _, _ -> Error "--global cannot be combined with --vault or PATH"
  | false, Some _, Some _ -> Error "--vault cannot be combined with PATH"
  | false, Some path, None | false, None, Some path -> Ok (normalize_path path)
  | false, None, None -> Ok (Sys.getcwd ())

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

let with_conn_close conn f =
  Fun.protect ~finally:(fun () -> ignore (Db.Connection.close conn)) f

let with_vault ?lock vault_path global_vault f =
  try
    match Vault.resolve (vault_selection vault_path global_vault) with
    | Error message ->
        Output.Stderr.error message;
        Output.Exit.code Internal_error
    | Ok vault ->
        let run () =
          match f vault with
          | Error (`Exit (code, message)) ->
              Output.Stderr.error message;
              code
          | Error (`Error message) ->
              Output.Stderr.error message;
              Output.Exit.code Internal_error
          | Ok code -> code
        in
        (match lock with
        | Some lock_path ->
            with_lock_file lock_path (fun () ->
                match run () with
                | code when code = Output.Exit.code Usage_error && is_lock_error
                                                              (string_of_int code) ->
                    code
                | code -> Ok code)
            |> (function
            | Error message when is_lock_error message ->
                Output.Stderr.error message;
                Output.Exit.code Usage_error
            | Error message ->
                Output.Stderr.error message;
                Output.Exit.code Internal_error
            | Ok code -> code)
        | None -> run ())
  with exn ->
    Output.Stderr.error ("internal error: " ^ Printexc.to_string exn);
    Output.Exit.code Internal_error

let with_vault_conn ?lock vault_path global_vault f =
  with_vault ?lock vault_path global_vault (fun vault ->
      match open_vault_conn vault with
      | Error _ as error -> error
      | Ok conn -> Ok (with_conn_close conn (fun () -> f vault conn)))

let run_effect pp_error eff =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt eff with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error -> Error (Format.asprintf "%a" (Eta.Cause.pp pp_error) error)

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

let embed_query vault key query =
  let api_key = Eta_ai.api_key key in
  let embed client = Query_embed.embed ~http:client ~api_key vault.Vault.config query in
  run_effect_with_http Query_embed.pp_error embed

let run_embedding_phase conn vault key =
  let api_key = Eta_ai.api_key key in
  run_effect_with_http Indexer.pp_error (fun client ->
      Indexer.embed_pending conn (embedding_provider client vault api_key) ())

let validate_search_args query top =
  if String.trim query = "" then Error "search query must not be empty"
  else if top <= 0 then Error "--top must be positive"
  else Ok ()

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
      ( "backlinks",
        List
          (List.map
             (fun (note_id, note_title) ->
               Output.Json.Object
                 [ ("note_id", String note_id); ("note_title", String note_title) ])
             hit.backlinks) );
    ]

let render_json ~json ~pretty value =
  let mode =
    Output.Mode.resolve
      ~json:(if json then Some true else None)
      ~pretty:(if pretty then Some true else None)
      ()
  in
  Output.Json.to_string ~pretty:(mode = Output.Mode.Pretty) value

let print_json_record ~json ~pretty record =
  print_endline (render_json ~json ~pretty record)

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
        (fun (score, hit) -> print_json_record ~json ~pretty (search_hit_json score hit))
        hits;
      Output.Exit.code Ok

let row_json row =
  Output.Json.Object (List.map (fun (key, value) -> (key, Db.value_to_json value)) row)

let rec note_value_json = function
  | Note.Null -> Output.Json.Null
  | Note.Bool value -> Output.Json.Bool value
  | Note.Number value -> (
      match int_of_string_opt value with
      | Some number -> Int number
      | None -> (
          match float_of_string_opt value with
          | Some number -> Float number
          | None -> String value))
  | Note.Bare value | Note.String value -> String value
  | Note.List values -> List (List.map note_value_json values)
  | Note.Object fields ->
      Object (List.map (fun (key, value) -> (key, note_value_json value)) fields)

let note_record_json (record : Note.show) =
  Output.Json.Object
    [
      ("path", String record.path);
      ( "frontmatter",
        Object
          (List.map (fun (key, value) -> (key, note_value_json value)) record.frontmatter) );
      ("body", String record.body);
    ]

let note_pretty (record : Note.show) =
  let frontmatter =
    record.frontmatter
    |> List.map (fun (key, value) ->
           key ^ ": " ^ Output.Json.to_string (note_value_json value))
    |> String.concat "\n"
  in
  if frontmatter = "" then record.body
  else "frontmatter:\n" ^ frontmatter ^ "\n---\n" ^ record.body

let rec note_value_db_value = function
  | Note.Null -> Db.Value.Null
  | Note.Bool value -> Db.Value.Bool value
  | Note.Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Value.Int value
      | None -> (
          match float_of_string_opt value with
          | Some value -> Db.Value.Float value
          | None -> Db.Value.String value))
  | Note.Bare value | Note.String value -> Db.Value.String value
  | Note.List values -> Db.Value.List (List.map note_value_db_value values)
  | Note.Object fields ->
      Db.Value.Struct (List.map (fun (key, value) -> (key, note_value_db_value value)) fields)

let cypher_param_of_field (name, value) =
  match note_value_db_value value with
  | Db.Value.Null -> Db.Param.null name
  | Db.Value.Bool value -> Db.Param.bool name value
  | Db.Value.Int value -> Db.Param.int name value
  | Db.Value.Float value -> Db.Param.float name value
  | Db.Value.String value -> Db.Param.string name value
  | Db.Value.List values -> Db.Param.list name values
  | Db.Value.Map fields -> Db.Param.map name fields
  | Db.Value.Struct fields -> Db.Param.struct_ name fields
  | Db.Value.Node _ | Db.Value.Rel _ | Db.Value.Path _ ->
      invalid_arg "cypher params cannot contain graph values"

let parse_cypher_params flags =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | flag :: rest -> (
        match Note.parse_frontmatter_flag flag with
        | Error _ as error -> error
        | Ok field -> loop (cypher_param_of_field field :: acc) rest)
  in
  loop [] flags

let string_of_db_value value =
  Output.Json.to_string (Db.value_to_json value)

let print_cypher_table columns rows =
  let table_rows =
    rows
    |> List.map (fun row ->
           columns
           |> List.map (fun column ->
                  match List.assoc_opt column row with
                  | None -> ""
                  | Some value -> string_of_db_value value))
  in
  let widths =
    columns
    |> List.mapi (fun index column ->
           List.fold_left
             (fun width row ->
               match List.nth_opt row index with
               | None -> width
               | Some value -> max width (String.length value))
             (String.length column) table_rows)
  in
  let render_row row =
    row
    |> List.mapi (fun index value ->
           value ^ String.make (List.nth widths index - String.length value) ' ')
    |> String.concat "  "
  in
  print_endline (render_row columns);
  print_endline
    (widths |> List.map (fun width -> String.make width '-') |> String.concat "  ");
  List.iter (fun row -> print_endline (render_row row)) table_rows

let graph_record kind fields =
  Output.Json.Object (("kind", Output.Json.String kind) :: fields)

let read_json_argument = function
  | "-" -> Ok (In_channel.input_all stdin)
  | text -> Ok text

let parse_frontmatter_flags flags =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | flag :: rest -> (
        match Note.parse_frontmatter_flag flag with
        | Error _ as error -> error
        | Ok field -> loop (field :: acc) rest)
  in
  loop [] flags

let doctor_status_string = function
  | `Healthy -> "healthy"
  | `Unhealthy -> "unhealthy"
  | `Skipped -> "skipped"

let doctor_severity_string = function
  | `Info -> "info"
  | `Warning -> "warning"
  | `Critical -> "critical"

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
