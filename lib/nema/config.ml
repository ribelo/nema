type bind = {
  host : string;
  port : int;
}

type embedding = {
  model : string;
  dimensions : int;
  quiet_period_seconds : int;
}

type t = {
  vault : string;
  bind : bind;
  embedding : embedding;
}

type error =
  | Parse_error of { source : string; line : int; column : int; message : string }
  | Type_error of { key : string; expected : string; actual : string }
  | Unknown_key of string
  | Duplicate_key of { key : string; expected : string }
  | Invalid_value of { key : string; message : string }
  | Io_error of string
  | Already_initialized of string
  | Missing_config of string

let pp_error ppf = function
  | Parse_error { source; line; column; message } ->
      Format.fprintf ppf "%s:%d:%d: %s" source line column message
  | Type_error { key; expected; actual } ->
      Format.fprintf ppf "config key %s: expected %s, got %s" key expected actual
  | Unknown_key key -> Format.fprintf ppf "unknown configuration key: %s" key
  | Duplicate_key { key; expected } ->
      Format.fprintf ppf "config key %s: duplicate definition; expected %s" key
        expected
  | Invalid_value { key; message } ->
      Format.fprintf ppf "config key %s: %s" key message
  | Io_error message | Already_initialized message | Missing_config message ->
      Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let default_bind = { host = "127.0.0.1"; port = 6362 }

let default_embedding =
  {
    model = "qwen/qwen3-embedding-4b";
    dimensions = 2560;
    quiet_period_seconds = 300;
  }

let default_config_toml ~vault =
  Printf.sprintf
    {|# Nema user configuration
vault = %S

# Optional HTTP bind. Defaults to 127.0.0.1:6362.
# bind = "127.0.0.1:6362"

# Optional embedding settings. Provider is always OpenRouter.
# [embedding]
# model = "qwen/qwen3-embedding-4b"
# dimensions = 2560
# quiet_period_seconds = 300
|}
    vault

let type_error key expected actual = Error (Type_error { key; expected; actual })
let invalid key message = Error (Invalid_value { key; message })

let toml_type_name = function
  | Toml.Types.TBool _ -> "bool"
  | TInt _ -> "integer"
  | TFloat _ -> "float"
  | TString _ -> "string"
  | TDate _ -> "date"
  | TArray _ -> "array"
  | TTable _ -> "table"

let find_key table key =
  try Some (Toml.Types.Table.find (Toml.Min.key key) table)
  with Not_found -> None

let require_string table key =
  match find_key table key with
  | None -> invalid key "is required"
  | Some (Toml.Types.TString value) -> Ok value
  | Some value -> type_error key "string" (toml_type_name value)

let optional_string table key =
  match find_key table key with
  | None -> Ok None
  | Some (Toml.Types.TString value) -> Ok (Some value)
  | Some value -> type_error key "string" (toml_type_name value)

let optional_int table key =
  match find_key table key with
  | None -> Ok None
  | Some (Toml.Types.TInt value) -> Ok (Some value)
  | Some value -> type_error key "integer" (toml_type_name value)

let optional_table table key =
  match find_key table key with
  | None -> Ok None
  | Some (Toml.Types.TTable value) -> Ok (Some value)
  | Some value -> type_error key "table" (toml_type_name value)

let known_root_keys = [ "vault"; "bind"; "embedding" ]
let known_embedding_keys = [ "model"; "dimensions"; "quiet_period_seconds" ]

let reject_unknown ~prefix known table =
  Toml.Types.Table.fold
    (fun key _ acc ->
      match acc with
      | Error _ as error -> error
      | Ok () ->
          let name = Toml.Types.Table.Key.to_string key in
          if List.mem name known then Ok ()
          else
            let full = if prefix = "" then name else prefix ^ "." ^ name in
            Error (Unknown_key full))
    table (Ok ())

let is_loopback_host host =
  let host = String.lowercase_ascii host in
  let is_octet value =
    value <> ""
    && String.for_all (function '0' .. '9' -> true | _ -> false) value
    &&
    match int_of_string_opt value with
    | Some value -> value >= 0 && value <= 255
    | None -> false
  in
  host = "localhost" || host = "::1"
  ||
  match String.split_on_char '.' host with
  | "127" :: rest -> List.length rest = 3 && List.for_all is_octet rest
  | _ -> false

let make_bind ~host ~port =
  if port <= 0 || port > 65535 then
    invalid "bind" "port must be between 1 and 65535"
  else if not (is_loopback_host host) then
    invalid "bind" "must be a loopback address"
  else Ok { host; port }

let make_embedding ~model ~dimensions ~quiet_period_seconds =
  if model = "" then invalid "embedding.model" "must not be empty"
  else if dimensions <= 0 then
    invalid "embedding.dimensions" "must be positive"
  else if quiet_period_seconds < 0 then
    invalid "embedding.quiet_period_seconds" "must not be negative"
  else Ok { model; dimensions; quiet_period_seconds }

let parse_bind text =
  let host_and_port =
    if String.starts_with ~prefix:"[" text then
      match String.index_opt text ']' with
      | Some close
        when close + 1 < String.length text && text.[close + 1] = ':' ->
          Some
            ( String.sub text 1 (close - 1),
              String.sub text (close + 2) (String.length text - close - 2) )
      | _ -> None
    else
      match String.split_on_char ':' text with
      | [ host; port ] -> Some (host, port)
      | _ -> None
  in
  match host_and_port with
  | Some (host, port) when host <> "" && port <> "" -> (
      match
        if String.for_all (function '0' .. '9' -> true | _ -> false) port then
          int_of_string_opt port
        else None
      with
      | None -> invalid "bind" "port must be a decimal integer"
      | Some port -> make_bind ~host ~port)
  | _ -> invalid "bind" {|expected "HOST:PORT", e.g. "127.0.0.1:6362"|}

let absolute_existing_dir path =
  if Filename.is_relative path then invalid "vault" "path must be absolute"
  else if not (Sys.file_exists path && Sys.is_directory path) then
    invalid "vault" "path must name an existing directory"
  else Ok path

let make ~vault ~bind ~embedding =
  let ( let* ) = Result.bind in
  let* vault = absolute_existing_dir vault in
  let* bind = make_bind ~host:bind.host ~port:bind.port in
  let* embedding =
    make_embedding ~model:embedding.model ~dimensions:embedding.dimensions
      ~quiet_period_seconds:embedding.quiet_period_seconds
  in
  Ok { vault; bind; embedding }

let parse_embedding table =
  match reject_unknown ~prefix:"embedding" known_embedding_keys table with
  | Error _ as error -> error
  | Ok () ->
      let ( let* ) = Result.bind in
      let* model =
        match optional_string table "model" with
        | Error _ as error -> error
        | Ok None -> Ok default_embedding.model
        | Ok (Some model) -> Ok model
      in
      let* dimensions =
        match optional_int table "dimensions" with
        | Error _ as error -> error
        | Ok None -> Ok default_embedding.dimensions
        | Ok (Some n) -> Ok n
      in
      let* quiet_period_seconds =
        match optional_int table "quiet_period_seconds" with
        | Error _ as error -> error
        | Ok None -> Ok default_embedding.quiet_period_seconds
        | Ok (Some n) -> Ok n
      in
      make_embedding ~model ~dimensions ~quiet_period_seconds

let of_table table =
  let ( let* ) = Result.bind in
  let* () = reject_unknown ~prefix:"" known_root_keys table in
  let* vault = require_string table "vault" in
  let* vault = absolute_existing_dir vault in
  let* bind =
    match optional_string table "bind" with
    | Error _ as error -> error
    | Ok None -> Ok default_bind
    | Ok (Some text) -> parse_bind text
  in
  let* embedding =
    match optional_table table "embedding" with
    | Error _ as error -> error
    | Ok None -> Ok default_embedding
    | Ok (Some embedding_table) -> parse_embedding embedding_table
  in
  make ~vault ~bind ~embedding

let trim_comment line =
  let rec loop i quote escaped =
    if i = String.length line then line
    else
      match (quote, line.[i]) with
      | None, '#' -> String.sub line 0 i
      | None, ('"' | '\'' as q) -> loop (i + 1) (Some q) false
      | Some '"', '\\' when not escaped -> loop (i + 1) quote true
      | Some q, c when c = q && not escaped -> loop (i + 1) None false
      | _ -> loop (i + 1) quote false
  in
  loop 0 None false

let assignment_key line =
  let rec loop i quote escaped =
    if i = String.length line then None
    else
      match (quote, line.[i]) with
      | None, '=' -> Some (String.sub line 0 i |> String.trim)
      | None, ('"' | '\'' as q) -> loop (i + 1) (Some q) false
      | Some '"', '\\' when not escaped -> loop (i + 1) quote true
      | Some q, c when c = q && not escaped -> loop (i + 1) None false
      | _ -> loop (i + 1) quote false
  in
  loop 0 None false

type multiline_string = Basic | Literal

let multiline_state state line =
  let len = String.length line in
  let triple_at index quote =
    index + 2 < len && line.[index] = quote && line.[index + 1] = quote
    && line.[index + 2] = quote
  in
  let rec normal index quote escaped =
    if index >= len then None
    else
      match quote with
      | Some '"' when line.[index] = '\\' && not escaped ->
          normal (index + 1) quote true
      | Some q when line.[index] = q && not escaped ->
          normal (index + 1) None false
      | Some _ -> normal (index + 1) quote false
      | None when line.[index] = '#' -> None
      | None when triple_at index '"' -> Some Basic
      | None when triple_at index '\'' -> Some Literal
      | None when line.[index] = '"' || line.[index] = '\'' ->
          normal (index + 1) (Some line.[index]) false
      | None -> normal (index + 1) None false
  in
  let rec closing index kind =
    if index >= len then Some kind
    else
      let quote = match kind with Basic -> '"' | Literal -> '\'' in
      if triple_at index quote
         && (kind = Literal || index = 0 || line.[index - 1] <> '\\')
      then normal (index + 3) None false
      else closing (index + 1) kind
  in
  match state with None -> normal 0 None false | Some kind -> closing 0 kind

let normalized_table_header line =
  let probe = "__nema_duplicate_probe" in
  let rec find path table =
    Toml.Types.Table.fold
      (fun key value found ->
        match found with
        | Some _ -> found
        | None ->
            let key = Toml.Types.Table.Key.to_string key in
            if key = probe then Some (List.rev path)
            else
              match value with
              | Toml.Types.TTable child -> find (key :: path) child
              | _ -> None)
      table None
  in
  match Toml.Parser.from_string (line ^ "\n" ^ probe ^ " = 0\n") with
  | `Error _ -> None
  | `Ok table -> find [] table

let reject_duplicate_definitions text =
  let duplicate key =
    Error
      (Duplicate_key
         {
           key;
           expected = "one key assignment or table header, not both";
         })
  in
  let rec lines state section defined = function
    | [] -> Ok ()
    | raw :: rest ->
        let next_state = multiline_state state raw in
        let line =
          match state with
          | Some _ -> ""
          | None -> trim_comment raw |> String.trim
        in
        if line = "" then lines next_state section defined rest
        else if
          String.length line >= 2 && line.[0] = '['
          && line.[String.length line - 1] = ']'
          && (String.length line < 4 || line.[1] <> '[')
        then
          let key_path = normalized_table_header line in
          let key = Option.map (String.concat ".") key_path in
          match key with
          | None -> lines next_state section defined rest
          | Some key ->
          if List.mem key defined then duplicate key
          else lines next_state key (key :: defined) rest
        else
          match assignment_key line with
          | None -> lines next_state section defined rest
          | Some key ->
              let full = if section = "" then key else section ^ "." ^ key in
              if List.mem full defined then duplicate full
              else lines next_state section (full :: defined) rest
  in
  lines None "" [] (String.split_on_char '\n' text)

let parse_toml ~source text =
  match reject_duplicate_definitions text with
  | Error _ as error -> error
  | Ok () -> (
      match Toml.Parser.from_string text with
      | `Error (message, { Toml.Parser.source = _; line; column; position = _ }) ->
          Error (Parse_error { source; line; column; message })
      | `Ok table -> of_table table)

let load_file_now path =
  match In_channel.with_open_bin path In_channel.input_all with
  | exception Sys_error message -> Error (Io_error message)
  | text -> parse_toml ~source:path text

let load_file path =
  Eta.Effect.sync_result (fun () -> load_file_now path)
  |> Eta.Effect.named "nema.config.load_file"

let load_now () =
  let path = Paths.config_path () in
  if not (Sys.file_exists path) then
    Error
      (Missing_config
         (Printf.sprintf
            "missing config at %s; run `nema init /absolute/vault/path`" path))
  else load_file_now path

let load () =
  Eta.Effect.sync_result load_now |> Eta.Effect.named "nema.config.load"

let init_now ~absolute_vault_path =
  let path = Paths.config_path () in
  let already_initialized () =
    Error
      (Already_initialized
         (Printf.sprintf "nema is already initialized at %s" path))
  in
  if Sys.file_exists path then already_initialized ()
  else if Filename.is_relative absolute_vault_path then
    invalid "vault" "path must be absolute"
  else if
    not
      (Sys.file_exists absolute_vault_path
      && Sys.is_directory absolute_vault_path)
  then invalid "vault" "path must name an existing directory"
  else
    match Paths.ensure_config_dir () with
    | Error message -> Error (Io_error message)
    | Ok () -> (
        let directory = Filename.dirname path in
        match
          Filename.open_temp_file ~temp_dir:directory "config.toml.tmp." ""
        with
        | exception Sys_error message -> Error (Io_error message)
        | temp, oc ->
          (try
           Fun.protect
             ~finally:(fun () -> close_out_noerr oc)
             (fun () ->
               output_string oc (default_config_toml ~vault:absolute_vault_path);
               flush oc;
               Unix.fsync (Unix.descr_of_out_channel oc));
           Unix.link temp path;
           Unix.unlink temp;
           let dir_fd = Unix.openfile directory [ Unix.O_RDONLY ] 0 in
           Fun.protect
             ~finally:(fun () -> Unix.close dir_fd)
             (fun () -> Unix.fsync dir_fd);
           Ok path
         with
        | Unix.Unix_error (Unix.EEXIST, _, _) ->
            (try Unix.unlink temp
             with exn ->
               Output.Stderr.error
                 ("removing unpublished config failed: " ^ Printexc.to_string exn));
            already_initialized ()
        | Sys_error message ->
            (try Unix.unlink temp
             with exn ->
               Output.Stderr.error
                 ("removing failed config temp file failed: "
                ^ Printexc.to_string exn));
            Error (Io_error message)
        | Unix.Unix_error (error, operation, argument) ->
            (try Unix.unlink temp
             with exn ->
               Output.Stderr.error
                 ("removing failed config temp file failed: "
                ^ Printexc.to_string exn));
            Error (Io_error (Os_error.message error ~operation ~argument))))

let init ~absolute_vault_path =
  Eta.Effect.sync_result (fun () -> init_now ~absolute_vault_path)
  |> Eta.Effect.named "nema.config.init"

let base_url config =
  let host =
    if String.contains config.bind.host ':' then "[" ^ config.bind.host ^ "]"
    else config.bind.host
  in
  Printf.sprintf "http://%s:%d" host config.bind.port
