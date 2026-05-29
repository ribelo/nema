type t = {
  root : string;
  config : Config.t;
}

type selection =
  | Auto of string
  | Explicit of string
  | Global

val global_root : unit -> string
val discover_root : cwd:string -> (string, string) result
val resolve : selection -> (t, string) result
val marker_dir : string -> string
val walk_files : t -> string list
