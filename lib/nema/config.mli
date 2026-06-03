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
val load_file : string -> (t, error) result
val load : vault_root:string -> (t, error) result
