let home () =
  match Sys.getenv_opt "HOME" with
  | Some home when home <> "" -> home
  | _ -> (
      match Unix.getpwuid (Unix.getuid ()) with
      | { Unix.pw_dir; _ } when pw_dir <> "" -> pw_dir
      | _ -> failwith "HOME is unset"
      | exception Not_found -> failwith "HOME is unset")

let xdg ~env ~fallback () =
  match Sys.getenv_opt env with
  | Some path when path <> "" -> path
  | _ -> Filename.concat (home ()) fallback

let config_home () = xdg ~env:"XDG_CONFIG_HOME" ~fallback:".config" ()
let state_home () = xdg ~env:"XDG_STATE_HOME" ~fallback:".local/state" ()
let config_dir () = Filename.concat (config_home ()) "nema"
let config_path () = Filename.concat (config_dir ()) "config.toml"
let state_dir () = Filename.concat (state_home ()) "nema"
let database_path () = Filename.concat (state_dir ()) "db"
let service_state_path () = Filename.concat (state_dir ()) "service-state.json"
let daemon_log_path () = Filename.concat (state_dir ()) "daemon.log"
let lock_path () = Filename.concat (state_dir ()) "db.lock"

let rec mkdir_p path =
  if path = "" || path = Filename.dir_sep || Sys.file_exists path then Ok ()
  else
    match mkdir_p (Filename.dirname path) with
    | Error _ as error -> error
    | Ok () -> (
        try
          Unix.mkdir path 0o755;
          Ok ()
        with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ()
        | Unix.Unix_error (_, _, message) -> Error message
        | Sys_error message -> Error message)

let ensure_state_dir () = mkdir_p (state_dir ())
let ensure_config_dir () = mkdir_p (config_dir ())
