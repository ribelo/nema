(** Deterministic opaque factual record ids. Encoding is not a public contract. *)

val content_hash : string -> string
val section : document_path:string -> ordinal:int -> string
val block : document_path:string -> block_id:string -> string
val property :
  document_path:string -> origin:string -> path:string -> ordinal:int -> string
type reference_origin = Wikilink | Markdown_link | Frontmatter
type reference_kind = Link | Embed | Property_reference
type job_kind = Sync | Rebuild
val reference_origin_to_string : reference_origin -> string
val reference_kind_to_string : reference_kind -> string
val reference :
  document_path:string ->
  byte_start:int ->
  byte_end:int ->
  origin:reference_origin ->
  property_path:string option ->
  property_ordinal:int option ->
  kind:reference_kind ->
  raw_target:string ->
  string
val opaque_content :
  document_path:string -> byte_start:int -> byte_end:int -> string
val search_chunk :
  section_id:string -> byte_start:int -> byte_end:int -> string
val embedding_key :
  embedding_config_hash:string ->
  payload_version:string ->
  search_text:string ->
  string
val job : kind:job_kind -> (string, string) Eta.Effect.t
val instance : unit -> (string, string) Eta.Effect.t
