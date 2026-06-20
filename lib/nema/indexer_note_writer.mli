type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Duplicate_note_id of {
      id : string;
      existing_path : string;
      new_path : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

type note = {
  id : string;
  kind : string;
  title : string;
  path : string;
  filename : string;
  content_hash : string;
  mtime_ms : int64;
  aliases : string list;
  created : string option;
  frontmatter : string;
  inline_fields : string;
}

type note_scalar_value =
  | Scalar_string of string option
  | Scalar_number of float option
  | Scalar_bool of bool option

type note_scalar = {
  column : string;
  value : note_scalar_value;
}

type note_field = {
  id : string;
  key : string;
  path : string;
  ordinal : int64;
  value_type : string;
  string_value : string option;
  number_value : float option;
  bool_value : bool option;
  json_value : string;
}

type note_relation = {
  field : string;
  path : string;
  relation : string;
  field_id : string;
  ordinal : int64;
  target : string;
}

type t = {
  note : note;
  source : string;
  sections : Indexer_sections.indexed_section list;
  fields : note_field list;
  scalars : note_scalar list;
  relations : note_relation list;
  relation_names : string list;
  block_ids : (string * Position.t) list;
  inline_tags : string list;
  frontmatter_tags : string list;
  ghost_ids : string list;
  promotion_ghost_ids : string list;
  link_targets : string list;
  embed_targets : string list;
  links_with_target : (Ast.wikilink * string) list;
  embeds_with_target : (Ast.wikilink * string) list;
}

val persist : Db.Connection.t -> t -> (unit, error) result
val cleanup_deleted_files :
  Db.Connection.t -> relation_names:string list -> string list -> (int, error) result

val dependent_source_paths :
  Db.Connection.t ->
  relation_names:string list ->
  target_paths:string list ->
  (string list, error) result
