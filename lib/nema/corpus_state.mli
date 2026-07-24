type recovery_phase = Recover_starting | Recover_serving

type unavailability =
  | Vault_unavailable of {
      message : string;
      recover_to : recovery_phase;
    }
  | Rebuild_required of string
  | Corpus_unavailable of string

type availability =
  | Starting
  | Serving
  | Rebuilding
  | Unavailable of unavailability

type t

val create :
  ?rebuild_required:string ->
  resolve_index:(Resolve.index, string) result ->
  unit ->
  t

val availability : t -> availability
val set_availability : t -> availability -> unit
val ready : t -> bool
val rebuilding : t -> bool
val rebuild_required_reason : t -> string option
val vault_is_unavailable : t -> bool
val mark_vault_unavailable : t -> string -> unit
val clear_vault_unavailable : t -> unit
val mark_corpus_unavailable : t -> string -> unit

val rebuild_health : t -> Health.t option
val set_rebuild_health : t -> Health.t option -> unit
val health_snapshot : t -> Health.t option
val set_health_snapshot : t -> Health.t -> unit

val unindexed_count : t -> int
val reconciliation_errors : t -> (string * string) list
val last_error : t -> string option
val set_last_error : t -> string option -> unit
val clear_errors : t -> unit
val record_unindexed : t -> path:string -> message:string -> unit
val record_stale : t -> path:string -> message:string -> unit
val clear_path : t -> string -> unit
val has_path_problem : t -> string -> bool
val refresh_last_error : t -> unit

val tag_catalog_copy : t -> Tag_catalog.t
val set_tag_catalog : t -> Tag_catalog.t -> unit
val resolve_index : t -> (Resolve.index, string) result
val publish_projection : t -> tag_catalog:Tag_catalog.t -> resolve_index:Resolve.index -> unit
