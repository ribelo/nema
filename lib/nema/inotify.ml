type fd = Unix.file_descr

external init1 : bool -> int = "nema_inotify_init1"
external add_watch_raw : int -> string -> int32 -> int = "nema_inotify_add_watch"
external rm_watch_raw : int -> int -> unit = "nema_inotify_rm_watch"
external mask_watch_raw : unit -> int32 = "nema_inotify_mask_modify"
external mask_overflow_raw : unit -> int32 = "nema_inotify_q_overflow"
external mask_isdir_raw : unit -> int32 = "nema_inotify_isdir"
external mask_create_raw : unit -> int32 = "nema_inotify_create"
external mask_delete_raw : unit -> int32 = "nema_inotify_delete"
external mask_move_raw : unit -> int32 = "nema_inotify_move"
external mask_ignored_raw : unit -> int32 = "nema_inotify_ignored"
external parse_event : bytes -> int -> int -> int * int32 * int32 * string * int
  = "nema_inotify_parse_event"

external file_descr_of_int : int -> Unix.file_descr = "%identity"
external int_of_file_descr : Unix.file_descr -> int = "%identity"

let init ~nonblock = file_descr_of_int (init1 nonblock)
let add_watch fd path ~mask = add_watch_raw (int_of_file_descr fd) path mask
let rm_watch fd wd = rm_watch_raw (int_of_file_descr fd) wd
let mask_watch = mask_watch_raw ()
let mask_overflow = mask_overflow_raw ()
let mask_isdir = mask_isdir_raw ()
let mask_create = mask_create_raw ()
let mask_delete = mask_delete_raw ()
let mask_move = mask_move_raw ()
let mask_ignored = mask_ignored_raw ()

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
