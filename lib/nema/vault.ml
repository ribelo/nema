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
  | Workspace_not_initialized of { cwd : string; cause : error }
  | Global_workspace_not_configured
  | Scan_failed of string

let rec pp_error ppf = function
  | Config_error error -> Config.pp_error ppf error
  | No_local_vault_marker ->
      Format.pp_print_string ppf "no local vault marker found"
  | Workspace_not_initialized { cwd; cause } ->
      Format.fprintf ppf
        "workspace is not initialized: no .nema directory found from %s upward; run `nema init PATH`, pass `--workspace PATH`, or configure `--global`; global workspace fallback failed: %a"
        cwd pp_error cause
  | Global_workspace_not_configured ->
      Format.fprintf ppf
        "global workspace is not configured; set workspace_root in %s"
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

let load_workspace root =
  match Config.load ~workspace_root:root with
  | Error error -> Error (Config_error error)
  | Ok config -> Ok { root; config }

let context_config root =
  Filename.concat (marker_dir root) "config.toml"

let rec find_context dir =
  if is_dir (marker_dir dir) then Ok dir
  else
    match parent dir with
    | None -> Error No_local_vault_marker
    | Some dir -> find_context dir

let resolve_global () =
  match Config.load_global () with
  | Error error -> Error (Config_error error)
  | Ok config -> (
      match config.workspace_root with
      | None -> Error Global_workspace_not_configured
      | Some relative when Filename.is_relative relative ->
          Filename.concat (Filename.dirname (Config.global_config_path ())) relative
          |> load_workspace
      | Some absolute -> load_workspace absolute)

let resolve_global_root () =
  match resolve_global () with
  | Ok vault -> Ok vault.root
  | Error _ as error -> error

let workspace_not_initialized cwd cause =
  Error (Workspace_not_initialized { cwd; cause })

let rec walk_up dir =
  match find_context dir with
  | Error No_local_vault_marker -> (
      match resolve_global_root () with
      | Ok _ as ok -> ok
      | Error cause -> workspace_not_initialized dir cause)
  | Error _ as error -> error
  | Ok context_root -> Ok context_root

let discover_root ~cwd =
  walk_up (normalize cwd)

let resolve_auto cwd =
  let cwd = normalize cwd in
  match find_context cwd with
  | Error No_local_vault_marker -> (
      match resolve_global () with
      | Ok _ as ok -> ok
      | Error cause -> workspace_not_initialized cwd cause)
  | Error _ as error -> error
  | Ok context_root -> load_workspace context_root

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
      load_workspace root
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

let realpath path =
  match Unix.realpath path with
  | path -> Ok path
  | exception Unix.Unix_error (_, _, _) ->
      Error (Scan_failed ("cannot resolve path: " ^ path))

let path_inside ~root path =
  String.equal path root || String.starts_with ~prefix:(root ^ Filename.dir_sep) path

let source_path workspace_root relative =
  if String.equal relative "." then workspace_root
  else Filename.concat workspace_root relative

type ignore_rule = {
  pattern : string;
  directory_only : bool;
  anchored : bool;
  ignored : bool;
}

let trim_gitignore_pattern line =
  let line = String.trim line in
  if String.length line > 0 && line.[String.length line - 1] = '/' then
    (String.sub line 0 (String.length line - 1), true)
  else (line, false)

let load_gitignore root enabled =
  if not enabled then []
  else
    let path = Filename.concat root ".gitignore" in
    if not (Sys.file_exists path) then []
    else
      try
        In_channel.with_open_bin path In_channel.input_all
        |> String.split_on_char '\n'
        |> List.filter_map (fun line ->
               let line = String.trim line in
               if line = "" || line.[0] = '#' then None
               else
                 let ignored, line =
                   if line.[0] = '!' then
                     (false, String.sub line 1 (String.length line - 1))
                   else (true, line)
                 in
                 let pattern, directory_only = trim_gitignore_pattern line in
                 if pattern = "" then None
                 else
                   let anchored = pattern.[0] = '/' in
                   let pattern =
                     if anchored then String.sub pattern 1 (String.length pattern - 1)
                     else pattern
                   in
                   Some { pattern; directory_only; anchored; ignored })
      with Sys_error message ->
        Output.Stderr.warn ("could not read .gitignore: " ^ message);
        []

let rec glob_match pattern text =
  let plen = String.length pattern and tlen = String.length text in
  let rec loop pi ti =
    if pi = plen then ti = tlen
    else
      match pattern.[pi] with
      | '*' ->
          loop (pi + 1) ti || (ti < tlen && loop pi (ti + 1))
      | '?' -> ti < tlen && loop (pi + 1) (ti + 1)
      | char -> ti < tlen && Char.equal char text.[ti] && loop (pi + 1) (ti + 1)
  in
  loop 0 0

let path_segments path =
  path |> String.split_on_char Filename.dir_sep.[0] |> List.filter (( <> ) "")

let rule_matches rule ~is_dir relative =
  let relative = String.map (function '\\' -> '/' | char -> char) relative in
  let pattern = String.map (function '\\' -> '/' | char -> char) rule.pattern in
  let candidate_matches candidate =
    if rule.directory_only then
      is_dir && glob_match pattern candidate
      || String.starts_with ~prefix:(pattern ^ "/") candidate
    else glob_match pattern candidate
  in
  if String.contains pattern '/' || rule.anchored then candidate_matches relative
  else
    relative |> path_segments
    |> List.exists (fun segment -> glob_match pattern segment)

let ignored_by_rules rules ~is_dir relative =
  List.fold_left
    (fun ignored rule ->
      if rule_matches rule ~is_dir relative then rule.ignored else ignored)
    false rules

let sort_unique paths =
  let rec loop acc = function
    | [] -> List.rev acc
    | path :: rest ->
        if List.exists (String.equal path) acc then loop acc rest
        else loop (path :: acc) rest
  in
  paths |> List.sort String.compare |> loop []

let walk_files vault =
  let workspace_root =
    match realpath vault.root with
    | Ok root -> Ok root
    | Error _ as error -> error
  in
  let ensure_inside_workspace path =
    match workspace_root with
    | Error _ as error -> error
    | Ok root -> (
        match realpath path with
        | Error _ as error -> error
        | Ok path when path_inside ~root path -> Ok path
        | Ok path ->
            Error
              (Scan_failed
                 (Printf.sprintf
                    "configured source escapes workspace: workspace=%s source=%s"
                    root path)))
  in
  let ignore_rules =
    match workspace_root with
    | Error _ -> []
    | Ok root -> load_gitignore root vault.config.respect_gitignore
  in
  let relative_to_workspace path =
    match workspace_root with
    | Error _ -> path
    | Ok root ->
        if String.equal path root then "."
        else if String.starts_with ~prefix:(root ^ Filename.dir_sep) path then
          String.sub path
            (String.length root + String.length Filename.dir_sep)
            (String.length path - String.length root - String.length Filename.dir_sep)
        else path
  in
  let ignored_path ~is_dir path =
    ignored_by_rules ignore_rules ~is_dir (relative_to_workspace path)
  in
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
                         ("skipping symlink in workspace walk: " ^ path);
                       Ok acc
                   | Some Unix.S_DIR when ignored_path ~is_dir:true path -> Ok acc
                   | Some Unix.S_DIR when excluded_dir name -> Ok acc
                   | Some Unix.S_DIR -> loop path acc
                   | Some Unix.S_REG
                     when markdown_file name
                          && not (String.length name > 0 && name.[0] = '.') -> (
                       if ignored_path ~is_dir:false path then Ok acc
                       else match file_size path with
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
  let scan_vault_source acc (source : Config.vault_source) =
    match acc with
    | Error _ as error -> error
    | Ok acc -> (
        let path = source_path vault.root source.path in
        match ensure_inside_workspace path with
        | Error _ as error -> error
        | Ok path -> (
            match Unix.stat path with
            | { Unix.st_kind = Unix.S_DIR; _ } -> loop path acc
            | _ ->
                Error
                  (Scan_failed
                     (Printf.sprintf "configured vault is not a directory: %s" path))
            | exception Unix.Unix_error (_, _, _) ->
                Error
                  (Scan_failed
                     (Printf.sprintf "cannot stat configured vault: %s" path))))
  in
  let scan_index_file acc (source : Config.index_file) =
    match acc with
    | Error _ as error -> error
    | Ok acc -> (
        let path = source_path vault.root source.path in
        match ensure_inside_workspace path with
        | Error _ as error -> error
        | Ok path -> (
            match Unix.stat path with
            | { Unix.st_kind = Unix.S_REG; _ } -> (
                if ignored_path ~is_dir:false path then Ok acc
                else match file_size path with
                | Some size when size > vault.config.max_file_size_bytes ->
                    Output.Stderr.warn
                      (Printf.sprintf
                         "skipping markdown file larger than %d bytes: %s (%d bytes)"
                         vault.config.max_file_size_bytes path size);
                    Ok acc
                | _ when read_valid_utf8 path -> Ok (path :: acc)
                | _ -> Ok acc)
            | _ ->
                Error
                  (Scan_failed
                     (Printf.sprintf
                        "configured indexed file is not a regular file: %s"
                        path))
            | exception Unix.Unix_error (_, _, _) ->
                Error
                  (Scan_failed
                     (Printf.sprintf
                        "cannot stat configured indexed file: %s"
                        path))))
  in
  Result.bind
    (List.fold_left scan_vault_source (Ok []) vault.config.vaults)
    (fun files -> List.fold_left scan_index_file (Ok files) vault.config.index_files)
  |> Result.map sort_unique

(* Canonicalise [path] and confirm it lies within the workspace. Resolves symlinks
   and '..' via realpath so neither can escape the boundary (inv-f6fx). When the
   leaf does not exist its parent is canonicalised instead, so a missing file
   that is genuinely inside the workspace is placed correctly rather than
   mistaken for an escape. Returns the canonical absolute path, or an error
   message when the path cannot be resolved or escapes the workspace. *)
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
          Error (Printf.sprintf "cannot resolve workspace root: %s" vault.root)
      | root ->
          if
            String.equal canonical root
            || String.starts_with ~prefix:(root ^ Filename.dir_sep) canonical
          then Ok canonical
          else
            Error
              (Printf.sprintf "path is outside workspace root: workspace_root=%s path=%s"
                 root path))
