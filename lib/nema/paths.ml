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
  let existing_directory path =
    match Unix.stat path with
    | { Unix.st_kind = Unix.S_DIR; _ } -> Ok ()
    | _ -> Error (Printf.sprintf "%s exists but is not a directory" path)
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error "missing"
    | exception Unix.Unix_error (error, operation, argument) ->
        Error (Os_error.message error ~operation ~argument)
  in
  if path = "" || path = Filename.dir_sep then Ok ()
  else if Sys.file_exists path then existing_directory path
  else
    match mkdir_p (Filename.dirname path) with
    | Error _ as error -> error
    | Ok () -> (
        try
          Unix.mkdir path 0o755;
          Ok ()
        with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> existing_directory path
        | Unix.Unix_error (error, operation, argument) ->
            Error (Os_error.message error ~operation ~argument)
        | Sys_error message -> Error message)

let ensure_state_dir () = mkdir_p (state_dir ())
let ensure_config_dir () = mkdir_p (config_dir ())

let prepare_daemon_log_path () =
  match ensure_state_dir () with
  | Error _ as error -> error
  | Ok () -> Ok (daemon_log_path ())

(** Acquire exclusive ownership of the derived database. The returned
    descriptor must stay open for the process lifetime; closing it releases
    the lock. *)
let try_acquire_db_lock () =
  match ensure_state_dir () with
  | Error message -> Error message
  | Ok () -> (
      let path = lock_path () in
      try
        let fd = Unix.openfile path [ Unix.O_CREAT; Unix.O_RDWR ] 0o644 in
        try
          Unix.lockf fd Unix.F_TLOCK 0;
          Ok fd
        with Unix.Unix_error ((Unix.EAGAIN | Unix.EACCES), _, _) ->
          Unix.close fd;
          Error "another Nema service already owns this database"
      with Unix.Unix_error (error, operation, argument) ->
        Error (Os_error.message error ~operation ~argument))

let release_db_lock fd =
  let unlock =
    try
      Unix.lockf fd Unix.F_ULOCK 0;
      Ok ()
    with Unix.Unix_error (error, operation, argument) ->
      Error (Os_error.message error ~operation ~argument)
  in
  let close =
    try
      Unix.close fd;
      Ok ()
    with Unix.Unix_error (error, operation, argument) ->
      Error (Os_error.message error ~operation ~argument)
  in
  match (unlock, close) with
  | Ok (), Ok () -> Ok ()
  | Error message, Ok () | Ok (), Error message -> Error message
  | Error unlock, Error close ->
      Error (unlock ^ "; closing database lock also failed: " ^ close)
