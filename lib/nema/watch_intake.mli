type t

val create : unit -> t

val status : t -> Health.watcher_status
val last_event_at : t -> string option
val last_error : t -> string option
val mark_healthy : t -> unit
val mark_degraded : t -> string -> unit

val replace_mtime : t -> path:string -> mtime:int64 -> unit
val remove_mtime : t -> string -> unit

val start : t -> vault_root:string -> (unit, string) result
val close : t -> unit
val fd : t -> Unix.file_descr option
val is_started : t -> bool

val observe : t -> now_unix:float -> now_mono:float -> Watcher.event -> unit
val drain : t -> now_unix:float -> now_mono:float -> Watcher.event list

val buffering : t -> bool
val set_buffering : t -> bool -> unit
val overflow : t -> bool
val set_overflow : t -> bool -> unit
val pending_count : t -> int
val clear_pending : t -> unit
val take_pending : t -> (string * bool) list

val last_event_mono : t -> float option
val clear_last_event_mono : t -> unit
val retry_at_mono : t -> float option
val schedule_retry : t -> now_mono:float -> unit
val clear_retry : t -> unit
