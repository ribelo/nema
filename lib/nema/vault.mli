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

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val config_path : selection -> (string, error) result
val discover_root : cwd:string -> (string, error) result
val resolve : selection -> (t, error) result
val marker_dir : string -> string
val walk_files : t -> (string list, error) result
(** Enumerate every markdown file from configured directory and file sources.
    Returns [Error
    (Scan_failed _)] if any directory cannot be read, so callers never derive
    workspace state from an incomplete listing. *)

val resolve_within : t -> string -> (string, string) result
(** [resolve_within vault path] canonicalises [path] with realpath (resolving
    symlinks and [..]) and returns the canonical absolute path when it lies
    within the workspace root, or [Error message] when it cannot be resolved or
    escapes the workspace (inv-f6fx). A missing leaf is canonicalised via its
    parent so a genuinely-inside missing file is not mistaken for an escape. *)
