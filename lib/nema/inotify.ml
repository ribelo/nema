type fd = Unix.file_descr

external init1 : bool -> int = "nema_inotify_init1"
external add_watch_raw : int -> string -> int32 -> int = "nema_inotify_add_watch"
external rm_watch_raw : int -> int -> unit = "nema_inotify_rm_watch"
external mask_watch : unit -> int32 = "nema_inotify_mask_modify"
external mask_overflow : unit -> int32 = "nema_inotify_q_overflow"
external mask_isdir : unit -> int32 = "nema_inotify_isdir"
external mask_create : unit -> int32 = "nema_inotify_create"
external mask_delete : unit -> int32 = "nema_inotify_delete"
external mask_move : unit -> int32 = "nema_inotify_move"
external mask_ignored : unit -> int32 = "nema_inotify_ignored"
external parse_event : bytes -> int -> int -> int * int32 * int32 * string * int
  = "nema_inotify_parse_event"

let init ~nonblock = (Obj.magic (init1 nonblock) : Unix.file_descr)

let fd_int (fd : Unix.file_descr) = (Obj.magic fd : int)

let add_watch fd path ~mask = add_watch_raw (fd_int fd) path mask
let rm_watch fd wd = rm_watch_raw (fd_int fd) wd
let mask_watch = mask_watch ()
let mask_overflow = mask_overflow ()
let mask_isdir = mask_isdir ()
let mask_create = mask_create ()
let mask_delete = mask_delete ()
let mask_move = mask_move ()
let mask_ignored = mask_ignored ()

let read_events fd =
  let buf = Bytes.create 65536 in
  match Unix.read fd buf 0 (Bytes.length buf) with
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> []
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> []
  | 0 -> []
  | n ->
      let rec loop off acc =
        if off >= n then List.rev acc
        else
          match parse_event buf off n with
          | exception End_of_file -> List.rev acc
          | wd, mask, cookie, name, next ->
              loop next ((wd, mask, cookie, name) :: acc)
      in
      loop 0 []
