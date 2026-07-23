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

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val make : string -> t
val walk_with_directories :
  ?absolute_path:string ->
  ?vault_path:string ->
  t ->
  on_directory:
    (vault_path:string -> absolute_path:string -> real_path:string -> bool) ->
  (file list * error list, error) result
val walk : t -> (file list * error list, error) result
val read_file : t -> vault_path:string -> (string, error) result
val content_hash_file : absolute_path:string -> (string, error) result
val normalize_vault_path : string -> (string, string) result
