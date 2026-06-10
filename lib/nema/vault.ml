type t = {
  root : string;
  config : Config.t;
}

type selection =
  | Auto of string
  | Explicit of string
  | Global

type error =
  | Config_error of Config.error
  | No_local_vault_marker
  | Global_vault_not_configured
  | Scan_failed of string

let pp_error ppf = function
  | Config_error error -> Config.pp_error ppf error
  | No_local_vault_marker ->
      Format.pp_print_string ppf "no local vault marker found"
  | Global_vault_not_configured ->
      Format.fprintf ppf
        "global vault is not configured; set vault_root in %s"
        (Config.global_config_path ())
  | Scan_failed message ->
      Format.fprintf ppf
        "vault scan could not enumerate a directory (%s); refusing to derive \
         the vault state from an incomplete listing"
        message

let show_error error = Format.asprintf "%a" pp_error error

let marker_dir root = Filename.concat root ".nema"

let is_dir path =
  try (Unix.stat path).st_kind = Unix.S_DIR with Unix.Unix_error _ -> false

let parent path =
  let parent = Filename.dirname path in
  if parent = path then None else Some parent

let normalize path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

let resolve_config_vault_root ~context_root config =
  match config.Config.vault_root with
  | None -> Ok context_root
  | Some relative when Filename.is_relative relative ->
      Ok (Filename.concat context_root relative)
  | Some absolute -> Ok absolute

let context_config root =
  Filename.concat (marker_dir root) "config.toml"

let rec find_context dir =
  if is_dir (marker_dir dir) then Ok dir
  else
    match parent dir with
    | None -> Error No_local_vault_marker
    | Some dir -> find_context dir

let config_vault_root context_root =
  match Config.load_file (context_config context_root) with
  | Error error -> Error (Config_error error)
  | Ok config -> resolve_config_vault_root ~context_root config

let resolve_global () =
  match Config.load_global () with
  | Error error -> Error (Config_error error)
  | Ok config -> (
      match config.vault_root with
      | None -> Error Global_vault_not_configured
      | Some relative when Filename.is_relative relative ->
          Ok
            {
              root =
                Filename.concat
                  (Filename.dirname (Config.global_config_path ()))
                  relative;
              config;
            }
      | Some absolute -> Ok { root = absolute; config })

let resolve_global_root () =
  match resolve_global () with
  | Ok vault -> Ok vault.root
  | Error _ as error -> error

let rec walk_up dir =
  match find_context dir with
  | Error No_local_vault_marker -> resolve_global_root ()
  | Error _ as error -> error
  | Ok context_root -> config_vault_root context_root

let discover_root ~cwd =
  walk_up (normalize cwd)

let resolve_auto cwd =
  match find_context (normalize cwd) with
  | Error No_local_vault_marker -> resolve_global ()
  | Error _ as error -> error
  | Ok context_root -> (
      match Config.load_file (context_config context_root) with
      | Error error -> Error (Config_error error)
      | Ok config -> (
          match resolve_config_vault_root ~context_root config with
          | Error _ as error -> error
          | Ok root -> Ok { root; config }))

let resolve_root = function
  | Auto cwd -> discover_root ~cwd
  | Explicit path -> Ok (normalize path)
  | Global -> resolve_global_root ()

let config_path = function
  | Auto cwd -> (
      match find_context (normalize cwd) with
      | Error No_local_vault_marker -> Ok (Config.global_config_path ())
      | Error _ as error -> error
      | Ok context_root -> Ok (context_config context_root))
  | Explicit path -> Ok (context_config (normalize path))
  | Global -> Ok (Config.global_config_path ())

let resolve selection =
  match selection with
  | Auto cwd -> resolve_auto cwd
  | Explicit path ->
      let root = normalize path in
      (match Config.load ~vault_root:root with
      | Error error -> Error (Config_error error)
      | Ok config -> Ok { root; config })
  | Global -> resolve_global ()

let excluded_dir name =
  name = "node_modules"
  || (String.length name > 0 && name.[0] = '.')

let markdown_file name =
  Filename.check_suffix name ".md" || Filename.check_suffix name ".markdown"

let validate_utf8 text =
  let len = String.length text in
  let byte index = Char.code text.[index] in
  let continuation index = index < len && byte index land 0xC0 = 0x80 in
  let rec loop index =
    if index = len then true
    else
      let first = byte index in
      if first land 0x80 = 0 then loop (index + 1)
      else if first land 0xE0 = 0xC0 then
        first >= 0xC2 && continuation (index + 1) && loop (index + 2)
      else if first land 0xF0 = 0xE0 then
        index + 2 < len
        && continuation (index + 1)
        && continuation (index + 2)
        && (first <> 0xE0 || byte (index + 1) >= 0xA0)
        && (first <> 0xED || byte (index + 1) < 0xA0)
        && loop (index + 3)
      else if first land 0xF8 = 0xF0 then
        index + 3 < len
        && first <= 0xF4
        && continuation (index + 1)
        && continuation (index + 2)
        && continuation (index + 3)
        && (first <> 0xF0 || byte (index + 1) >= 0x90)
        && (first <> 0xF4 || byte (index + 1) < 0x90)
        && loop (index + 4)
      else false
  in
  loop 0

let stat_kind path =
  try Some (Unix.lstat path).st_kind with Unix.Unix_error _ -> None

let file_size path =
  try Some (Unix.stat path).st_size with Unix.Unix_error _ -> None

let read_valid_utf8 path =
  try
    let contents = In_channel.with_open_bin path In_channel.input_all in
    if validate_utf8 contents then true
    else (
      Output.Stderr.warn ("skipping non-UTF-8 markdown file: " ^ path);
      false)
  with Sys_error message ->
    Output.Stderr.warn ("skipping unreadable markdown file: " ^ message);
    false

let walk_files vault =
  let rec loop dir acc =
    match Sys.readdir dir with
    | exception Sys_error message ->
        (* A directory we cannot enumerate makes the listing incomplete. We must
           not return a partial result: callers use it to reconcile the index,
           and a missing entry would be mistaken for a deleted note. Fail loudly
           instead so the operator can fix permissions/mounts and retry. *)
        Error (Scan_failed message)
    | entries ->
        Array.to_list entries
        |> List.sort String.compare
        |> List.fold_left
             (fun acc name ->
               match acc with
               | Error _ -> acc
               | Ok acc ->
                   let path = Filename.concat dir name in
                   match stat_kind path with
                   | Some Unix.S_LNK ->
                       Output.Stderr.warn
                         ("skipping symlink in vault walk: " ^ path);
                       Ok acc
                   | Some Unix.S_DIR when excluded_dir name -> Ok acc
                   | Some Unix.S_DIR -> loop path acc
                   | Some Unix.S_REG
                     when markdown_file name
                          && not (String.length name > 0 && name.[0] = '.') -> (
                       match file_size path with
                       | Some size when size > vault.config.max_file_size_bytes ->
                           Output.Stderr.warn
                             (Printf.sprintf
                                "skipping markdown file larger than %d bytes: %s (%d bytes)"
                                vault.config.max_file_size_bytes path size);
                           Ok acc
                       | _ when read_valid_utf8 path -> Ok (path :: acc)
                       | _ -> Ok acc)
                   | _ -> Ok acc)
             (Ok acc)
  in
  loop vault.root [] |> Result.map List.rev

(* Canonicalise [path] and confirm it lies within the vault. Resolves symlinks
   and '..' via realpath so neither can escape the boundary (inv-f6fx). When the
   leaf does not exist its parent is canonicalised instead, so a missing file
   that is genuinely inside the vault is placed correctly rather than mistaken
   for an escape. Returns the canonical absolute path, or an error message when
   the path cannot be resolved or escapes the vault. *)
let resolve_within vault path =
  let canonical =
    match Unix.realpath path with
    | resolved -> Ok resolved
    | exception Unix.Unix_error _ -> (
        match Unix.realpath (Filename.dirname path) with
        | dir -> Ok (Filename.concat dir (Filename.basename path))
        | exception Unix.Unix_error _ ->
            Error (Printf.sprintf "cannot resolve path: %s" path))
  in
  match canonical with
  | Error _ as error -> error
  | Ok canonical -> (
      match Unix.realpath vault.root with
      | exception Unix.Unix_error _ ->
          Error (Printf.sprintf "cannot resolve vault root: %s" vault.root)
      | root ->
          if
            String.equal canonical root
            || String.starts_with ~prefix:(root ^ Filename.dir_sep) canonical
          then Ok canonical
          else
            Error
              (Printf.sprintf "path is outside vault root: vault_root=%s path=%s"
                 root path))
