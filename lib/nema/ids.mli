(** Deterministic opaque factual record ids. Encoding is not a public contract. *)

val content_hash : string -> string
val section : document_path:string -> ordinal:int -> string
val block : document_path:string -> block_id:string -> string
val property :
  document_path:string -> origin:string -> path:string -> ordinal:int -> string
val reference :
  document_path:string ->
  byte_start:int ->
  byte_end:int ->
  origin:string ->
  property_path:string option ->
  property_ordinal:int option ->
  kind:string ->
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
val job : kind:string -> unit -> string
val instance : unit -> string
