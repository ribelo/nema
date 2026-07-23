type t = { root : string }

type file = {
  vault_path : string;
  absolute_path : string;
  mtime_ms : int64;
}

type error =
  | Io_error of string
  | Invalid_path of string
  | Symlink_excluded of { path : string; reason : string }

let pp_error ppf = function
  | Io_error message | Invalid_path message -> Format.pp_print_string ppf message
  | Symlink_excluded { path; reason } ->
      Format.fprintf ppf "excluded symlink %s: %s" path reason

let show_error error = Format.asprintf "%a" pp_error error
let make root = { root = if Filename.is_relative root then Filename.concat (Sys.getcwd ()) root else root }

let normalize_vault_path = Filter.normalize_vault_path

let is_markdown name = Filename.check_suffix name ".md"

let mtime_ms path =
  let stats = Unix.stat path in
  Int64.of_float (stats.Unix.st_mtime *. 1000.)

let realpath path =
  try Ok (Unix.realpath path)
  with Unix.Unix_error (error, operation, argument) ->
    Error (Os_error.message error ~operation ~argument)

let starts_with ~prefix value =
  let plen = String.length prefix in
  String.length value >= plen && String.sub value 0 plen = prefix

let under_root ~root candidate =
  let root =
    if String.ends_with ~suffix:Filename.dir_sep root then root
    else root ^ Filename.dir_sep
  in
  String.equal candidate (String.sub root 0 (String.length root - 1))
  || starts_with ~prefix:root candidate

let join_vault parent name =
  if parent = "" then name else parent ^ "/" ^ name

external open_readonly_nofollow : string -> Unix.file_descr
  = "nema_open_readonly_nofollow"

let walk_with_directories ?absolute_path ?(vault_path = "") vault ~on_directory =
  match realpath vault.root with
  | Error message -> Error (Io_error message)
  | Ok root_real ->
      let files = ref [] in
      let diagnostics = ref [] in
      let visited = Hashtbl.create 64 in
      let rec walk_dir ~vault_prefix ~absolute ~logical_root_real
          ~directory_real =
        if
          not
            (on_directory ~vault_path:vault_prefix ~absolute_path:absolute
               ~real_path:directory_real)
        then Ok ()
        else
        match Unix.opendir absolute with
        | exception Unix.Unix_error (error, operation, argument) ->
            Error (Io_error (Os_error.message error ~operation ~argument))
        | dir ->
            Fun.protect
              ~finally:(fun () -> Unix.closedir dir)
              (fun () ->
                let rec loop () =
                  match Unix.readdir dir with
                  | exception End_of_file -> Ok ()
                  | "." | ".." -> loop ()
                  | name when name = ".obsidian" -> loop ()
                  | name -> (
                      let child_abs = Filename.concat absolute name in
                      let child_vault = join_vault vault_prefix name in
                      match Unix.lstat child_abs with
                      | exception Unix.Unix_error (error, operation, argument) ->
                          Error
                            (Io_error
                               (Os_error.message error ~operation ~argument))
                      | { Unix.st_kind = S_LNK; _ } -> (
                          match Unix.stat child_abs with
                          | exception
                              Unix.Unix_error (error, operation, argument) ->
                              diagnostics :=
                                Symlink_excluded
                                  {
                                    path = child_vault;
                                    reason =
                                      "unresolvable symlink: "
                                      ^ Os_error.message error ~operation
                                          ~argument;
                                  }
                                :: !diagnostics;
                              loop ()
                          | { Unix.st_kind = S_REG; _ } ->
                              diagnostics :=
                                Symlink_excluded
                                  {
                                    path = child_vault;
                                    reason = "file symlinks are not indexed";
                                  }
                                :: !diagnostics;
                              loop ()
                          | { Unix.st_kind = S_DIR; _ } -> (
                              match realpath child_abs with
                              | Error message ->
                                  diagnostics :=
                                    Symlink_excluded
                                      {
                                        path = child_vault;
                                        reason = message;
                                      }
                                    :: !diagnostics;
                                  loop ()
                              | Ok target_real ->
                                  if under_root ~root:root_real target_real then (
                                    diagnostics :=
                                      Symlink_excluded
                                        {
                                          path = child_vault;
                                          reason =
                                            "symlink target is already reachable inside the Vault";
                                        }
                                      :: !diagnostics;
                                    loop ())
                                  else if
                                    under_root ~root:target_real root_real
                                    || under_root ~root:target_real logical_root_real
                                  then (
                                    diagnostics :=
                                      Symlink_excluded
                                        {
                                          path = child_vault;
                                          reason =
                                            "symlink points to a parent of the Vault";
                                        }
                                      :: !diagnostics;
                                    loop ())
                                  else if Hashtbl.mem visited target_real then (
                                    diagnostics :=
                                      Symlink_excluded
                                        {
                                          path = child_vault;
                                          reason = "symlink loop";
                                        }
                                      :: !diagnostics;
                                    loop ())
                                  else (
                                    Hashtbl.add visited target_real ();
                                    match
                                      walk_dir ~vault_prefix:child_vault
                                        ~absolute:child_abs
                                        ~logical_root_real:target_real
                                        ~directory_real:target_real
                                    with
                                    | Error _ as error -> error
                                    | Ok () -> loop ()))
                          | _ -> loop ())
                      | { Unix.st_kind = S_DIR; _ } -> (
                          match realpath child_abs with
                          | Error message -> Error (Io_error message)
                          | Ok child_real ->
                              if Hashtbl.mem visited child_real then loop ()
                              else (
                                Hashtbl.add visited child_real ();
                                match
                                  walk_dir ~vault_prefix:child_vault
                                    ~absolute:child_abs ~logical_root_real
                                    ~directory_real:child_real
                                with
                                | Error _ as error -> error
                                | Ok () -> loop ()))
                      | { Unix.st_kind = S_REG; _ } when is_markdown name -> (
                          match mtime_ms child_abs with
                          | exception
                              Unix.Unix_error (error, operation, argument) ->
                              Error
                                (Io_error
                                   (Os_error.message error ~operation ~argument))
                          | mtime_ms ->
                              files :=
                                {
                                  vault_path = child_vault;
                                  absolute_path = child_abs;
                                  mtime_ms;
                                }
                                :: !files;
                              loop ())
                      | _ -> loop ())
                in
                loop ())
      in
      let absolute = Option.value absolute_path ~default:vault.root in
      let start =
        if String.equal absolute vault.root then
          Some (root_real, root_real)
        else
          match Unix.lstat absolute with
          | exception Unix.Unix_error (error, operation, argument) ->
              diagnostics :=
                Symlink_excluded
                  {
                    path = vault_path;
                    reason =
                      "unresolvable path: "
                      ^ Os_error.message error ~operation ~argument;
                  }
                :: !diagnostics;
              None
          | { Unix.st_kind = S_LNK; _ } -> (
              match Unix.stat absolute with
              | exception Unix.Unix_error (error, operation, argument) ->
                  diagnostics :=
                    Symlink_excluded
                      {
                        path = vault_path;
                        reason =
                          "unresolvable symlink: "
                          ^ Os_error.message error ~operation ~argument;
                      }
                    :: !diagnostics;
                  None
              | { Unix.st_kind = S_DIR; _ } -> (
                  match realpath absolute with
                  | Error message ->
                      diagnostics :=
                        Symlink_excluded { path = vault_path; reason = message }
                        :: !diagnostics;
                      None
                  | Ok target_real ->
                      if under_root ~root:root_real target_real then (
                        diagnostics :=
                          Symlink_excluded
                            {
                              path = vault_path;
                              reason =
                                "symlink target is already reachable inside the Vault";
                            }
                          :: !diagnostics;
                        None)
                      else if under_root ~root:target_real root_real then (
                        diagnostics :=
                          Symlink_excluded
                            {
                              path = vault_path;
                              reason = "symlink points to a parent of the Vault";
                            }
                          :: !diagnostics;
                        None)
                      else Some (target_real, target_real))
              | _ ->
                  diagnostics :=
                    Symlink_excluded
                      {
                        path = vault_path;
                        reason = "file symlinks are not indexed";
                      }
                    :: !diagnostics;
                  None)
          | { Unix.st_kind = S_DIR; _ } -> (
              match realpath absolute with
              | Error message ->
                  diagnostics :=
                    Symlink_excluded { path = vault_path; reason = message }
                    :: !diagnostics;
                  None
              | Ok directory_real -> Some (root_real, directory_real))
          | _ -> None
      in
      Hashtbl.add visited root_real ();
      let walked =
        match start with
        | None -> Ok ()
        | Some (logical_root_real, directory_real) ->
            Hashtbl.replace visited directory_real ();
            walk_dir ~vault_prefix:vault_path ~absolute ~logical_root_real
              ~directory_real
      in
      match walked with
      | Error _ as error -> error
      | Ok () ->
          let files =
            !files
            |> List.sort (fun a b -> String.compare a.vault_path b.vault_path)
          in
          Ok (files, List.rev !diagnostics)

let walk_now vault =
  walk_with_directories vault
    ~on_directory:(fun ~vault_path:_ ~absolute_path:_ ~real_path:_ -> true)

let walk vault =
  Eta.Effect.sync_result (fun () -> walk_now vault)
  |> Eta.Effect.named "nema.vault.walk"

let read_file_now vault ~vault_path =
  match normalize_vault_path vault_path with
  | Error message -> Error (Invalid_path message)
  | Ok vault_path ->
      let absolute = Filename.concat vault.root vault_path in
      (try
         let fd = open_readonly_nofollow absolute in
         let source =
           let channel = Unix.in_channel_of_descr fd in
           Fun.protect
             ~finally:(fun () -> close_in_noerr channel)
             (fun () ->
               match Unix.fstat fd with
               | { Unix.st_kind = Unix.S_REG; _ } -> In_channel.input_all channel
               | _ -> raise (Sys_error (absolute ^ ": not a regular file")))
         in
         let valid = ref true in
         Uutf.String.fold_utf_8
           (fun () _ -> function
             | `Uchar _ -> ()
             | `Malformed _ -> valid := false)
           () source;
         if not !valid then
           Error
             (Io_error (vault_path ^ ": file is not valid UTF-8"))
         else Ok source
       with
      | Unix.Unix_error (Unix.ELOOP, _, _) ->
          Error
            (Symlink_excluded
               { path = vault_path; reason = "file symlinks are not indexed" })
      | Unix.Unix_error (error, operation, argument) ->
          Error (Io_error (Os_error.message error ~operation ~argument))
      | Sys_error message -> Error (Io_error message))

let read_file vault ~vault_path =
  Eta.Effect.sync_result (fun () -> read_file_now vault ~vault_path)
  |> Eta.Effect.named "nema.vault.read_file"

let read_files vault files =
  Eta.Effect.sync (fun () ->
      List.map
        (fun file ->
          (file, read_file_now vault ~vault_path:file.vault_path))
        files)
  |> Eta.Effect.named "nema.vault.read_files"
