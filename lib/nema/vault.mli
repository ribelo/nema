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

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val config_path : selection -> (string, error) result
val discover_root : cwd:string -> (string, error) result
val resolve : selection -> (t, error) result
val marker_dir : string -> string
val walk_files : t -> (string list, error) result
(** Enumerate every markdown file under the vault root. Returns [Error
    (Scan_failed _)] if any directory cannot be read, so callers never derive
    vault state from an incomplete listing. *)
