type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Duplicate_note_id of {
      id : string;
      existing_relative : string;
      new_relative : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

type note = {
  id : string;
  title : string;
  relative_path : string;
  filename : string;
  content_hash : string;
  mtime_ms : int64;
  aliases : string list;
  created : string option;
  frontmatter : string;
  inline_fields : string;
}

type t = {
  note : note;
  source : string;
  sections : Indexer_sections.indexed_section list;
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
val create_planned_note_stubs :
  Db.Connection.t -> Indexer_link_resolver.note_candidate list -> (unit, error) result
val cleanup_deleted_files : Db.Connection.t -> string list -> (bool, error) result
