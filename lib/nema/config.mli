type note_field_type =
  | Field_string
  | Field_number
  | Field_bool
  | Field_enum of string list
  | Field_link
  | Field_link_list

type note_field = {
  field_type : note_field_type;
  relation : string option;
}

type note_kind = {
  name : string;
  folder : string;
  template : string option;
  required : string list;
  extra_fields : bool;
  fields : (string * note_field) list;
}

type vault_source = {
  name : string;
  path : string;
}

type index_file = {
  name : string;
  path : string;
  kind : string option;
}

type t = {
  workspace_root : string option;
  default_vault : string;
  vaults : vault_source list;
  index_files : index_file list;
  note_kinds : note_kind list;
  kindless_kind : string option;
  max_file_size_bytes : int;
  respect_gitignore : bool;
  embedding_enabled : bool;
  embedding_provider : string;
  embedding_model : string;
  embedding_dimensions : int;
  embedding_batch_size : int;
  embedding_concurrency : int;
  search_backlinks_cap : int;
}

val default : t

type error =
  | Parse_error of { source : string; line : int; column : int; message : string }
  | Type_error of { key : string; expected : string; actual : string }
  | Unknown_key of string
  | Unsupported_value of { key : string; expected : string; actual : string }
  | Invalid_value of { key : string; message : string }
  | Io_error of string

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val global_config_path : unit -> string
val global_template_dir : unit -> string
val default_config_toml : string
val index_rules_hash : t -> string
val find_note_kind : t -> string -> note_kind option
val find_vault : t -> string -> vault_source option
val declared_scalar_fields : t -> (string * note_field_type) list
val relation_names : t -> string list
val load_file : string -> (t, error) result
val load : workspace_root:string -> (t, error) result
val load_global : unit -> (t, error) result
