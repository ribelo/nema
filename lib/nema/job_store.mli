type t
type 'a mutation = Unchanged of 'a | Replace of Service_state.t * 'a

val create : unit -> t

val read : t -> (Service_state.t, Error.t) result

val transact :
  t ->
  (Service_state.t -> ('a mutation, Error.t) result) ->
  ('a, Error.t) result
(** Serialize one load, validated mutation, durable replacement, and result
    publication under the store mutex. The callback must not perform I/O. *)
