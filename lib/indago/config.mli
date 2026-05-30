type t = {
  vault_root : string option;
  note_folder : string;
  max_file_size_bytes : int;
  embedding_provider : string;
  embedding_model : string;
  embedding_dimensions : int;
  search_backlinks_cap : int;
}

val default : t
val global_config_path : unit -> string
val global_template_dir : unit -> string
val load_file : string -> (t, string) result
val load : vault_root:string -> (t, string) result
