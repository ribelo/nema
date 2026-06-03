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

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val global_root : unit -> string
val discover_root : cwd:string -> (string, error) result
val resolve : selection -> (t, error) result
val marker_dir : string -> string
val walk_files : t -> string list
