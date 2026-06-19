type provider = {
  model_id : string;
  config_hash : string;
}

type section = {
  section_id : string;
  note_id : string;
  note_title : string;
  section_text : string;
  section_payload : string;
  content_hash : string;
  level : int;
  heading : string;
  byte_start : int;
  embedding_content_hash : Db.Value.t;
  embedding_model_id : Db.Value.t;
  embedding_config_hash : Db.Value.t;
}

val attach_payloads : section list -> section list
val needs_embedding : provider -> section -> bool
val truncate_payload : ?max_bytes:int -> section_id:string -> string -> string
val take : int -> 'a list -> 'a list * 'a list
val batches : int -> 'a list -> 'a list list
