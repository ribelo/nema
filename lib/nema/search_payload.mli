val max_payload_bytes : int
val max_title_bytes : int
val max_breadcrumb_bytes : int

val clip_utf8 : max_bytes:int -> string -> string
val make_search_text : title:string -> breadcrumb:string -> text:string -> string
val chunk_section :
  ?block_boundaries:int list ->
  section_id:string ->
  title:string ->
  breadcrumb:string ->
  text:string ->
  byte_start:int ->
  unit ->
  (string * int * int * string * string) list
(** Returns [(id, byte_start, byte_end, text, search_text)] for each chunk. *)
