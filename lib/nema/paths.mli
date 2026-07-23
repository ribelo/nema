(** XDG path helpers for Nema configuration and state. *)

val config_home : unit -> string
val state_home : unit -> string
val config_dir : unit -> string
val config_path : unit -> string
val state_dir : unit -> string
val database_path : unit -> string
val service_state_path : unit -> string
val daemon_log_path : unit -> string
val lock_path : unit -> string
val ensure_state_dir : unit -> (unit, string) result
val ensure_config_dir : unit -> (unit, string) result
val prepare_daemon_log_path : unit -> (string, string) result
(** Ensure the state directory exists and return the daemon log path. *)

(** Non-blocking exclusive lock for single-instance Service ownership. *)
val try_acquire_db_lock : unit -> (Unix.file_descr, string) result
val release_db_lock : Unix.file_descr -> (unit, string) result
