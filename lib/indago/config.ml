type t = {
  vault_root : string option;
  note_folder : string;
  max_file_size_bytes : int;
  embedding_provider : string;
  embedding_model : string;
  embedding_dimensions : int;
  search_backlinks_cap : int;
}

type partial = {
  vault_root : string option;
  note_folder : string option;
  max_file_size_bytes : int option;
  embedding_provider : string option;
  embedding_model : string option;
  embedding_dimensions : int option;
  search_backlinks_cap : int option;
}

type error =
  | Parse_error of { source : string; line : int; column : int; message : string }
  | Type_error of { key : string; expected : string; actual : string }
  | Unknown_key of string
  | Unsupported_value of { key : string; expected : string; actual : string }
  | Invalid_value of { key : string; message : string }
  | Io_error of string

let pp_error ppf = function
  | Parse_error { source; line; column; message } ->
      Format.fprintf ppf "%s:%d:%d: %s" source line column message
  | Type_error { key; expected; actual } ->
      Format.fprintf ppf "config key %s must be %s, got %s" key expected actual
  | Unknown_key key -> Format.fprintf ppf "unknown config key: %s" key
  | Unsupported_value { key; expected; actual } ->
      Format.fprintf ppf "%s must be %s, got %S" key expected actual
  | Invalid_value { key; message } ->
      Format.fprintf ppf "%s %s" key message
  | Io_error message -> Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let default : t =
  {
    vault_root = None;
    note_folder = "";
    max_file_size_bytes = 10 * 1024 * 1024;
    embedding_provider = "openrouter";
    embedding_model = "qwen/qwen3-embedding-4b";
    embedding_dimensions = 2560;
    search_backlinks_cap = 5;
  }

let empty_partial =
  {
    vault_root = None;
    note_folder = None;
    max_file_size_bytes = None;
    embedding_provider = None;
    embedding_model = None;
    embedding_dimensions = None;
    search_backlinks_cap = None;
  }

let home () =
  match Sys.getenv_opt "HOME" with
  | Some value -> value
  | None -> "."

let xdg_config_home () =
  match Sys.getenv_opt "XDG_CONFIG_HOME" with
  | Some value when value <> "" -> value
  | _ -> Filename.concat (home ()) ".config"

let global_config_path () =
  Filename.concat (Filename.concat (xdg_config_home ()) "indago") "config.toml"

let global_template_dir () =
  Filename.concat (Filename.concat (xdg_config_home ()) "indago") "templates"

let parse_error source message location =
  Parse_error
    {
      source;
      line = location.Toml.Parser.line;
      column = location.column;
      message;
    }

let type_name = function
  | Toml.Types.TBool _ -> "bool"
  | TInt _ -> "int"
  | TFloat _ -> "float"
  | TString _ -> "string"
  | TDate _ -> "date"
  | TArray _ -> "array"
  | TTable _ -> "table"

let rec flatten_table prefix table =
  Toml.Types.Table.bindings table
  |> List.concat_map (fun (key, value) ->
         let name = Toml.Types.Table.Key.to_string key in
         let path = if prefix = "" then name else prefix ^ "." ^ name in
         match value with
         | Toml.Types.TTable table -> flatten_table path table
         | _ -> [ (path, value) ])

let expect_string path = function
  | Toml.Types.TString value -> Ok value
  | value ->
      Error (Type_error { key = path; expected = "a string"; actual = type_name value })

let expect_int path = function
  | Toml.Types.TInt value -> Ok value
  | value ->
      Error
        (Type_error { key = path; expected = "an integer"; actual = type_name value })

let set partial path value =
  match path with
  | "vault_root" ->
      expect_string path value
      |> Result.map (fun value -> { partial with vault_root = Some value })
  | "note.default_folder" | "note.folder" ->
      expect_string path value
      |> Result.map (fun value -> { partial with note_folder = Some value })
  | "files.max_file_size_bytes" | "file.max_size_bytes" ->
      expect_int path value
      |> Result.map (fun value -> { partial with max_file_size_bytes = Some value })
  | "embedding.provider" ->
      (match expect_string path value with
      | Error _ as error -> error
      | Ok ("openrouter" as value) ->
          Ok { partial with embedding_provider = Some value }
      | Ok value ->
          Error
            (Unsupported_value
               {
                 key = "embedding.provider";
                 expected = "\"openrouter\"";
                 actual = value;
               }))
  | "embedding.model" ->
      expect_string path value
      |> Result.map (fun value -> { partial with embedding_model = Some value })
  | "embedding.dimensions" ->
      expect_int path value
      |> Result.map (fun value ->
             { partial with embedding_dimensions = Some value })
  | "search.backlinks_cap" ->
      (match expect_int path value with
      | Error _ as error -> error
      | Ok value ->
          if value < 0 then
            Error
              (Invalid_value
                 {
                   key = "search.backlinks_cap";
                   message = "must be non-negative";
                 })
          else Ok { partial with search_backlinks_cap = Some value })
  | _ -> Error (Unknown_key path)

let parse ?(source = "<string>") contents =
  match Toml.Parser.from_string contents with
  | `Error (message, location) -> Error (parse_error source message location)
  | `Ok table ->
      flatten_table "" table
      |> List.fold_left
           (fun result (path, value) ->
             match result with
             | Error _ as error -> error
             | Ok partial -> set partial path value)
           (Ok empty_partial)

let exists path = Sys.file_exists path

let load_partial path =
  if not (exists path) then Ok empty_partial
  else
    try In_channel.with_open_bin path In_channel.input_all |> parse ~source:path
    with Sys_error message -> Error (Io_error message)

let load_file path =
  load_partial path
  |> Result.map (fun partial : t ->
         {
           vault_root = partial.vault_root;
           note_folder = Option.value partial.note_folder ~default:default.note_folder;
           max_file_size_bytes =
             Option.value partial.max_file_size_bytes
               ~default:default.max_file_size_bytes;
           embedding_provider =
             Option.value partial.embedding_provider
               ~default:default.embedding_provider;
           embedding_model =
             Option.value partial.embedding_model ~default:default.embedding_model;
           embedding_dimensions =
             Option.value partial.embedding_dimensions
               ~default:default.embedding_dimensions;
           search_backlinks_cap =
             Option.value partial.search_backlinks_cap
               ~default:default.search_backlinks_cap;
         })

let first_some override base =
  match override with Some _ -> override | None -> base

let merge_partial base override =
  {
    vault_root = first_some override.vault_root base.vault_root;
    note_folder = first_some override.note_folder base.note_folder;
    max_file_size_bytes =
      first_some override.max_file_size_bytes base.max_file_size_bytes;
    embedding_provider =
      first_some override.embedding_provider base.embedding_provider;
    embedding_model = first_some override.embedding_model base.embedding_model;
    embedding_dimensions =
      first_some override.embedding_dimensions base.embedding_dimensions;
    search_backlinks_cap =
      first_some override.search_backlinks_cap base.search_backlinks_cap;
  }

let apply_partial partial : t =
  {
    vault_root = partial.vault_root;
    note_folder = Option.value partial.note_folder ~default:default.note_folder;
    max_file_size_bytes =
      Option.value partial.max_file_size_bytes ~default:default.max_file_size_bytes;
    embedding_provider =
      Option.value partial.embedding_provider ~default:default.embedding_provider;
    embedding_model =
      Option.value partial.embedding_model ~default:default.embedding_model;
    embedding_dimensions =
      Option.value partial.embedding_dimensions
        ~default:default.embedding_dimensions;
    search_backlinks_cap =
      Option.value partial.search_backlinks_cap
        ~default:default.search_backlinks_cap;
  }

let load ~vault_root =
  let vault_config_path =
    Filename.concat (Filename.concat vault_root ".indago") "config.toml"
  in
  match (load_partial (global_config_path ()), load_partial vault_config_path) with
  | Error message, _ | _, Error message -> Error message
  | Ok global, Ok local -> Ok (merge_partial global local |> apply_partial)
