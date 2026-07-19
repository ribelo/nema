(** Minimal Linux inotify binding for Vault watching. *)

type fd = Unix.file_descr

val init : nonblock:bool -> fd
val add_watch : fd -> string -> mask:int32 -> int
val rm_watch : fd -> int -> unit
val mask_watch : int32
val mask_overflow : int32
val mask_isdir : int32
val mask_create : int32
val mask_delete : int32
val mask_move : int32
val mask_ignored : int32

val read_events : fd -> (int * int32 * int32 * string) list
(** Blocking/nonblocking read of available events as
    [(wd, mask, cookie, name)]. Returns [[]] on [EAGAIN]/[EWOULDBLOCK]. *)
