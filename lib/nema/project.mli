type section = {
  id : string;
  level : int;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  text : string;
  content_hash : string;
  parent_id : string option;
}

type block = {
  id : string;
  block_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
}

type reference = {
  id : string;
  byte_start : int;
  byte_end : int;
  origin : string;
  property_path : string option;
  raw_target : string;
  display_text : string option;
  kind : string;
  fragment_kind : string;
  fragment : string option;
  resolve_target : string;
  resolve_heading : string option;
  resolve_block : string option;
}

type opaque = {
  id : string;
  byte_start : int;
  byte_end : int;
  syntax_hint : string;
  raw_source : string;
}

type search_chunk = {
  id : string;
  section_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  search_text : string;
  embedding_key : string;
}

type tag = {
  key : string;
  display : string;
  origin : string;
}

type t = {
  path : string;
  title : string;
  source : string;
  content_hash : string;
  frontmatter_json : Output.Json.t;
  sections : section list;
  blocks : block list;
  properties : Property.t list;
  references : reference list;
  opaque : opaque list;
  tags : tag list;
  search_chunks : search_chunk list;
}

val of_source :
  path:string ->
  source:string ->
  embedding_config:Embedding_config.t ->
  (t, Parse_error.t) result

val tags_of_source : string -> (tag list, Parse_error.t) result
(** Tags in source order, including nested-tag ancestors. *)

val title_of : path:string -> frontmatter:Ast.frontmatter option -> blocks:Ast.block list -> string
