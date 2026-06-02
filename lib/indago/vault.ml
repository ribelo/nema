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

let pp_error ppf = function
  | Config_error error -> Config.pp_error ppf error
  | No_local_vault_marker ->
      Format.pp_print_string ppf "no local vault marker found"

let show_error error = Format.asprintf "%a" pp_error error

let marker_dir root = Filename.concat root ".indago"

let home () =
  match Sys.getenv_opt "HOME" with
  | Some value -> value
  | None -> "."

let xdg_data_home () =
  match Sys.getenv_opt "XDG_DATA_HOME" with
  | Some value when value <> "" -> value
  | _ -> Filename.concat (home ()) ".local/share"

let global_root () = Filename.concat (xdg_data_home ()) "indago"

let is_dir path =
  try (Unix.stat path).st_kind = Unix.S_DIR with Unix.Unix_error _ -> false

let parent path =
  let parent = Filename.dirname path in
  if parent = path then None else Some parent

let normalize path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

let config_vault_root root =
  let path = Filename.concat (marker_dir root) "config.toml" in
  match Config.load_file path with
  | Error error -> Error (Config_error error)
  | Ok config -> (
      match config.vault_root with
      | None -> Ok root
      | Some relative when Filename.is_relative relative ->
          Ok (Filename.concat root relative)
      | Some absolute -> Ok absolute)

let rec walk_up dir =
  if is_dir (marker_dir dir) then config_vault_root dir
  else match parent dir with None -> Error No_local_vault_marker | Some dir -> walk_up dir

let discover_root ~cwd =
  match walk_up (normalize cwd) with
  | Ok root -> Ok root
  | Error _ -> Ok (global_root ())

let resolve_root = function
  | Auto cwd -> discover_root ~cwd
  | Explicit path -> Ok (normalize path)
  | Global -> Ok (global_root ())

let resolve selection =
  match resolve_root selection with
  | Error _ as error -> error
  | Ok root -> (
      match Config.load ~vault_root:root with
      | Error error -> Error (Config_error error)
      | Ok config -> Ok { root; config })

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
        Output.Stderr.warn ("skipping unreadable directory: " ^ message);
        acc
    | entries ->
        Array.to_list entries
        |> List.sort String.compare
        |> List.fold_left
             (fun acc name ->
               let path = Filename.concat dir name in
               match stat_kind path with
               | Some Unix.S_LNK ->
                   Output.Stderr.warn ("skipping symlink in vault walk: " ^ path);
                   acc
               | Some Unix.S_DIR when excluded_dir name -> acc
               | Some Unix.S_DIR -> loop path acc
               | Some Unix.S_REG when markdown_file name -> (
                   match file_size path with
                   | Some size when size > vault.config.max_file_size_bytes ->
                       Output.Stderr.warn
                         (Printf.sprintf
                            "skipping markdown file larger than %d bytes: %s (%d bytes)"
                            vault.config.max_file_size_bytes path size);
                       acc
                   | _ when read_valid_utf8 path -> path :: acc
                   | _ -> acc)
               | _ -> acc)
             acc
  in
  loop vault.root [] |> List.rev
