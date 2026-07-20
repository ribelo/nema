type t

val empty : unit -> t
val copy : t -> t
val replace : t -> path:string -> Project.tag list -> string list
(** Replace one Document's occurrences and return affected tag keys. *)

val remove : t -> path:string -> string list
(** Remove one Document's occurrences and return affected tag keys. *)

val displays : t -> string list -> (string * string option) list
(** Select each key's display from the first occurrence ordered by normalized
    Vault path and source order. *)
