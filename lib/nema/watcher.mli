(** Recursive Vault filesystem watcher (Linux inotify). *)

type event_kind = Modified | Created | Deleted | Moved | Overflow

type event = {
  vault_path : string option;
  (** Vault-relative path when known; [None] for overflow. *)
  kind : event_kind;
}

type t

val start : vault_root:string -> t
(** Establish watches on the Vault root and every directory beneath it
    (including supported disjoint symlink targets discovered by walk). *)

val fd : t -> Unix.file_descr
val poll : t -> event list
(** Non-blocking drain of pending kernel events. *)

val note_directory : t -> absolute_dir:string -> vault_prefix:string -> unit
(** Add a watch for a newly created directory. *)

val close : t -> unit
