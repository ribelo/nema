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

type field_partial = {
  name : string;
  field_type : string option;
  values : string list option;
  relation : string option;
}

type kind_partial = {
  name : string;
  folder : string option;
  template : string option;
  required : string list option;
  extra_fields : bool option;
  fields : field_partial list;
}

type vault_partial = {
  name : string;
  path : string option;
}

type index_file_partial = {
  name : string;
  path : string option;
  kind : string option;
}

type partial = {
  workspace_root : string option;
  default_vault : string option;
  vaults : vault_partial list option;
  index_files : index_file_partial list option;
  note_kinds : kind_partial list option;
  kindless_kind : string option;
  max_file_size_bytes : int option;
  respect_gitignore : bool option;
  embedding_enabled : bool option;
  embedding_provider : string option;
  embedding_model : string option;
  embedding_dimensions : int option;
  embedding_batch_size : int option;
  embedding_concurrency : int option;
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
  | Invalid_value { key; message } -> Format.fprintf ppf "%s %s" key message
  | Io_error message -> Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let default_vault_source : vault_source = { name = "root"; path = "." }

let default : t =
  {
    workspace_root = None;
    default_vault = default_vault_source.name;
    vaults = [ default_vault_source ];
    index_files = [];
    note_kinds = [];
    kindless_kind = None;
    max_file_size_bytes = 10 * 1024 * 1024;
    respect_gitignore = true;
    embedding_enabled = false;
    embedding_provider = "openrouter";
    embedding_model = "qwen/qwen3-embedding-4b";
    embedding_dimensions = 2560;
    embedding_batch_size = 16;
    embedding_concurrency = 4;
    search_backlinks_cap = 5;
  }

let empty_partial =
  {
    workspace_root = None;
    default_vault = None;
    vaults = None;
    index_files = None;
    note_kinds = None;
    kindless_kind = None;
    max_file_size_bytes = None;
    respect_gitignore = None;
    embedding_enabled = None;
    embedding_provider = None;
    embedding_model = None;
    embedding_dimensions = None;
    embedding_batch_size = None;
    embedding_concurrency = None;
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
  Filename.concat (Filename.concat (xdg_config_home ()) "nema") "config.toml"

let global_template_dir () =
  Filename.concat (Filename.concat (xdg_config_home ()) "nema") "templates"

let default_config_toml =
  String.concat "\n"
    [
      "default_vault = \"root\"";
      "";
      "[files]";
      "respect_gitignore = true";
      "";
      "[embedding]";
      "enabled = false";
      "batch_size = 16";
      "concurrency = 4";
      "";
      "[vaults.root]";
      "path = \".\"";
      "";
      "# Declare note kinds before indexing notes.";
      "# See the nema skill for kind, field, and relation examples.";
      "";
    ]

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

let expect_bool path = function
  | Toml.Types.TBool value -> Ok value
  | value ->
      Error (Type_error { key = path; expected = "a bool"; actual = type_name value })

let expect_int path = function
  | Toml.Types.TInt value -> Ok value
  | value ->
      Error
        (Type_error { key = path; expected = "an integer"; actual = type_name value })

let expect_string_list path = function
  | Toml.Types.TArray (Toml.Types.NodeString values) -> Ok values
  | Toml.Types.TArray Toml.Types.NodeEmpty -> Ok []
  | value ->
      Error
        (Type_error
           { key = path; expected = "an array of strings"; actual = type_name value })

let contains_parent_segment path =
  path
  |> String.map (function '\\' -> '/' | char -> char)
  |> String.split_on_char '/'
  |> List.exists (String.equal "..")

let valid_relative_path path =
  path <> "" && Filename.is_relative path
  && not (String.contains path '\000' || contains_parent_segment path)

let valid_relative_folder = valid_relative_path

let markdown_file path =
  Filename.check_suffix path ".md" || Filename.check_suffix path ".markdown"

let valid_template_name name =
  name <> "" && not (String.contains name '\000')
  && not (String.contains name '/' || String.contains name '\\')
  && not (String.equal name "." || String.equal name "..")

let update_kind partial name f =
  let kinds : kind_partial list = Option.value partial.note_kinds ~default:[] in
  let existing =
    match
      List.find_opt
        (fun (kind : kind_partial) -> String.equal kind.name name)
        kinds
    with
    | Some kind -> kind
    | None ->
        {
          name;
          folder = None;
          template = None;
          required = None;
          extra_fields = None;
          fields = [];
        }
  in
  let updated = f existing in
  let kinds =
    List.filter
      (fun (kind : kind_partial) -> not (String.equal kind.name name))
      kinds
  in
  { partial with note_kinds = Some (kinds @ [ updated ]) }

let update_vault partial name f =
  let vaults = Option.value partial.vaults ~default:[] in
  let existing =
    match
      List.find_opt
        (fun (vault : vault_partial) -> String.equal vault.name name)
        vaults
    with
    | Some vault -> vault
    | None -> { name; path = None }
  in
  let updated = f existing in
  let vaults =
    List.filter
      (fun (vault : vault_partial) -> not (String.equal vault.name name))
      vaults
  in
  { partial with vaults = Some (vaults @ [ updated ]) }

let update_index_file partial name f =
  let files = Option.value partial.index_files ~default:[] in
  let existing =
    match
      List.find_opt
        (fun (file : index_file_partial) -> String.equal file.name name)
        files
    with
    | Some file -> file
    | None -> { name; path = None; kind = None }
  in
  let updated = f existing in
  let files =
    List.filter
      (fun (file : index_file_partial) -> not (String.equal file.name name))
      files
  in
  { partial with index_files = Some (files @ [ updated ]) }

let update_field partial kind_name field_name f =
  update_kind partial kind_name (fun (kind : kind_partial) ->
      let existing =
        match
          List.find_opt
            (fun (field : field_partial) -> String.equal field.name field_name)
            kind.fields
        with
        | Some field -> field
        | None ->
            {
              name = field_name;
              field_type = None;
              values = None;
              relation = None;
            }
      in
      let updated = f existing in
      let fields =
        kind.fields
        |> List.filter (fun (field : field_partial) ->
               not (String.equal field.name field_name))
      in
      { kind with fields = fields @ [ updated ] })

let parse_note_kind_path partial path value =
  match String.split_on_char '.' path with
  | [ "note"; "kinds"; kind; "folder" ] ->
      expect_string path value
      |> Result.map (fun folder ->
             update_kind partial kind (fun kind -> { kind with folder = Some folder }))
  | [ "note"; "kinds"; kind; "template" ] ->
      expect_string path value
      |> Result.map (fun template ->
             update_kind partial kind (fun kind -> { kind with template = Some template }))
  | [ "note"; "kinds"; kind; "required" ] ->
      expect_string_list path value
      |> Result.map (fun required ->
             update_kind partial kind (fun kind -> { kind with required = Some required }))
  | [ "note"; "kinds"; kind; "extra_fields" ] ->
      expect_bool path value
      |> Result.map (fun extra_fields ->
             update_kind partial kind (fun kind ->
                 { kind with extra_fields = Some extra_fields }))
  | [ "note"; "kinds"; kind; "fields"; field; "type" ] ->
      expect_string path value
      |> Result.map (fun field_type ->
             update_field partial kind field (fun field ->
                 { field with field_type = Some field_type }))
  | [ "note"; "kinds"; kind; "fields"; field; "values" ] ->
      expect_string_list path value
      |> Result.map (fun values ->
             update_field partial kind field (fun field ->
                 { field with values = Some values }))
  | [ "note"; "kinds"; kind; "fields"; field; "relation" ] ->
      expect_string path value
      |> Result.map (fun relation ->
             update_field partial kind field (fun field ->
                 { field with relation = Some relation }))
  | _ -> Error (Unknown_key path)

let parse_vault_path partial path value =
  match String.split_on_char '.' path with
  | [ "vaults"; name; "path" ] ->
      expect_string path value
      |> Result.map (fun source_path ->
             update_vault partial name (fun vault ->
                 { vault with path = Some source_path }))
  | _ -> Error (Unknown_key path)

let parse_index_file_path partial path value =
  match String.split_on_char '.' path with
  | [ "index"; "files"; name; "path" ] ->
      expect_string path value
      |> Result.map (fun source_path ->
             update_index_file partial name (fun file ->
                 { file with path = Some source_path }))
  | [ "index"; "files"; name; "kind" ] ->
      expect_string path value
      |> Result.map (fun kind ->
             update_index_file partial name (fun file -> { file with kind = Some kind }))
  | _ -> Error (Unknown_key path)

let set partial path value =
  match path with
  | "workspace_root" ->
      expect_string path value
      |> Result.map (fun value -> { partial with workspace_root = Some value })
  | "default_vault" ->
      expect_string path value
      |> Result.map (fun value -> { partial with default_vault = Some value })
  | "files.max_file_size_bytes" | "file.max_size_bytes" ->
      expect_int path value
      |> Result.map (fun value -> { partial with max_file_size_bytes = Some value })
  | "files.respect_gitignore" ->
      expect_bool path value
      |> Result.map (fun value -> { partial with respect_gitignore = Some value })
  | "embedding.enabled" ->
      expect_bool path value
      |> Result.map (fun value -> { partial with embedding_enabled = Some value })
  | "embedding.provider" -> (
      match expect_string path value with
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
      |> Result.map (fun value -> { partial with embedding_dimensions = Some value })
  | "embedding.batch_size" ->
      expect_int path value
      |> Result.map (fun value -> { partial with embedding_batch_size = Some value })
  | "embedding.concurrency" ->
      expect_int path value
      |> Result.map (fun value -> { partial with embedding_concurrency = Some value })
  | "search.backlinks_cap" -> (
      match expect_int path value with
      | Error _ as error -> error
      | Ok value ->
          if value < 0 then
            Error
              (Invalid_value
                 { key = "search.backlinks_cap"; message = "must be non-negative" })
          else Ok { partial with search_backlinks_cap = Some value })
  | "note.kindless_kind" ->
      expect_string path value
      |> Result.map (fun value -> { partial with kindless_kind = Some value })
  | _ when String.starts_with ~prefix:"note.kinds." path ->
      parse_note_kind_path partial path value
  | _ when String.starts_with ~prefix:"vaults." path ->
      parse_vault_path partial path value
  | _ when String.starts_with ~prefix:"index.files." path ->
      parse_index_file_path partial path value
  | _ -> Error (Unknown_key path)

let field_type_of_string path values relation = function
  | "string" -> (
      match values with
      | None -> Ok (Field_string, relation)
      | Some _ ->
          Error
            (Invalid_value
               { key = path ^ ".values"; message = "is only valid for enum fields" }))
  | "number" -> (
      match values with
      | None -> Ok (Field_number, relation)
      | Some _ ->
          Error
            (Invalid_value
               { key = path ^ ".values"; message = "is only valid for enum fields" }))
  | "bool" -> (
      match values with
      | None -> Ok (Field_bool, relation)
      | Some _ ->
          Error
            (Invalid_value
               { key = path ^ ".values"; message = "is only valid for enum fields" }))
  | "enum" -> (
      match values with
      | Some values -> Ok (Field_enum values, relation)
      | None ->
          Error
            (Invalid_value
               { key = path ^ ".values"; message = "is required for enum fields" }))
  | "link" -> (
      match values with
      | None ->
          (match relation with
           | Some relation when relation <> "" -> Ok (Field_link, Some relation)
           | _ ->
               Error
                 (Invalid_value
                    { key = path ^ ".relation"; message = "is required for link fields" }))
      | Some _ ->
          Error
            (Invalid_value
               { key = path ^ ".values"; message = "is only valid for enum fields" }))
  | "link_list" -> (
      match values with
      | None ->
          (match relation with
           | Some relation when relation <> "" -> Ok (Field_link_list, Some relation)
           | _ ->
               Error
                 (Invalid_value
                    { key = path ^ ".relation"; message = "is required for link fields" }))
      | Some _ ->
          Error
            (Invalid_value
               { key = path ^ ".values"; message = "is only valid for enum fields" }))
  | actual ->
      Error
        (Unsupported_value
           {
             key = path ^ ".type";
             expected = "\"string\", \"number\", \"bool\", \"enum\", \"link\", or \"link_list\"";
             actual;
           })

let final_field kind_name (field : field_partial) =
  let path = "note.kinds." ^ kind_name ^ ".fields." ^ field.name in
  match field.field_type with
  | None -> Error (Invalid_value { key = path ^ ".type"; message = "is required" })
  | Some text -> (
      match field_type_of_string path field.values field.relation text with
      | Error _ as error -> error
      | Ok ((Field_link | Field_link_list as field_type), relation) ->
          Ok (field.name, { field_type; relation })
      | Ok
          ((Field_string | Field_number | Field_bool | Field_enum _ as field_type), None)
        ->
          Ok (field.name, { field_type; relation = None })
      | Ok ((Field_string | Field_number | Field_bool | Field_enum _), Some _) ->
          Error
            (Invalid_value
               {
                 key = path ^ ".relation";
                 message = "is only valid for link and link_list fields";
               }))

let final_kind (kind : kind_partial) =
  let path = "note.kinds." ^ kind.name in
  if kind.name = "" then
    Error (Invalid_value { key = "note.kinds"; message = "kind name must not be empty" })
  else
    match kind.folder with
    | None -> Error (Invalid_value { key = path ^ ".folder"; message = "is required" })
    | Some folder when not (valid_relative_folder folder) ->
        Error
          (Invalid_value
             { key = path ^ ".folder"; message = "must be a vault-relative folder" })
    | Some folder -> (
        match kind.template with
        | Some template when not (valid_template_name template) ->
            Error
              (Invalid_value
                 { key = path ^ ".template"; message = "must be a template name" })
        | _ ->
            let rec loop acc = function
              | [] ->
                  Ok
                    ({
                      name = kind.name;
                      folder;
                      template = kind.template;
                      required = Option.value kind.required ~default:[];
                      extra_fields = Option.value kind.extra_fields ~default:false;
                      fields = List.rev acc;
                    } : note_kind)
              | field :: rest -> (
                  match final_field kind.name field with
                  | Error _ as error -> error
                  | Ok field -> loop (field :: acc) rest)
            in
            loop [] kind.fields)

let structural_note_columns =
  [
    "id";
    "kind";
    "path";
    "filename";
    "zk_id";
    "content_hash";
    "state";
    "mtime_ms";
    "frontmatter";
    "inline_fields";
  ]

let universal_note_columns = [ "title"; "created"; "modified"; "aliases" ]

let field_type_name = function
  | Field_string -> "string"
  | Field_number -> "number"
  | Field_bool -> "bool"
  | Field_enum _ -> "enum"
  | Field_link -> "link"
  | Field_link_list -> "link_list"

let same_declared_field_type left right =
  String.equal (field_type_name left) (field_type_name right)

let is_scalar_field_type = function
  | Field_string | Field_number | Field_bool | Field_enum _ -> true
  | Field_link | Field_link_list -> false

let universal_column_compatible name field_type =
  match (name, field_type) with
  | "title", (Field_string | Field_enum _) -> true
  | ("created" | "modified"), Field_string -> true
  | _ -> false

let validate_global_note_names note_kinds =
  let field_declarations = ref [] in
  let relation_declarations = ref [] in
  let validate_field kind_name (field_name, (field : note_field)) =
    let key = "note.kinds." ^ kind_name ^ ".fields." ^ field_name in
    if List.exists (String.equal field_name) structural_note_columns then
      Error
        (Invalid_value
           {
             key;
             message = "collides with a structural Note column";
           })
    else if
      List.exists (String.equal field_name) universal_note_columns
      && not (universal_column_compatible field_name field.field_type)
    then
      Error
        (Invalid_value
           {
             key;
             message = "must be compatible with the existing Note column";
           })
    else
      match List.assoc_opt field_name !field_declarations with
      | Some previous
        when not (same_declared_field_type previous field.field_type) ->
          Error
            (Invalid_value
               {
                 key;
                 message =
                   "conflicts with another declaration of the same workspace-global field name";
               })
      | _ ->
          field_declarations :=
            (field_name, field.field_type)
            :: List.remove_assoc field_name !field_declarations;
          Ok ()
  in
  let validate_relation kind_name field_name (field : note_field) =
    match (field.field_type, field.relation) with
    | (Field_link | Field_link_list), Some relation ->
        let shape = field_type_name field.field_type in
        let key =
          "note.kinds." ^ kind_name ^ ".fields." ^ field_name ^ ".relation"
        in
        (match List.assoc_opt relation !relation_declarations with
        | Some previous when not (String.equal previous shape) ->
            Error
              (Invalid_value
                 {
                   key;
                   message =
                     "conflicts with another declaration of the same workspace-global relation name";
                 })
        | _ ->
            relation_declarations :=
              (relation, shape)
              :: List.remove_assoc relation !relation_declarations;
            Ok ())
    | _ -> Ok ()
  in
  let rec validate_kinds (kinds : note_kind list) =
    match kinds with
    | [] -> Ok ()
    | (kind : note_kind) :: rest ->
        let rec validate_fields = function
          | [] -> Ok ()
          | (field_name, field) :: fields -> (
              match validate_field kind.name (field_name, field) with
              | Error _ as error -> error
              | Ok () -> (
                  match validate_relation kind.name field_name field with
                  | Error _ as error -> error
                  | Ok () -> validate_fields fields))
        in
        (match validate_fields kind.fields with
        | Error _ as error -> error
        | Ok () -> validate_kinds rest)
  in
  validate_kinds note_kinds

let final_note_kinds = function
  | None -> Ok default.note_kinds
  | Some [] ->
      Error
        (Invalid_value
           { key = "note.kinds"; message = "must define at least one kind" })
  | Some kinds ->
      let rec loop (acc : note_kind list) = function
        | [] ->
            let kinds = List.rev acc in
            Result.bind (validate_global_note_names kinds) (fun () -> Ok kinds)
        | kind :: rest -> (
            match final_kind kind with
            | Error _ as error -> error
            | Ok kind ->
                if
                  List.exists
                    (fun (existing : note_kind) ->
                      String.equal existing.name kind.name)
                    acc
                then
                  Error
                    (Invalid_value
                       {
                         key = "note.kinds." ^ kind.name;
                         message = "is defined more than once";
                       })
                else loop (kind :: acc) rest)
      in
      loop [] kinds

let final_vault (vault : vault_partial) =
  let path = "vaults." ^ vault.name in
  if vault.name = "" then
    Error (Invalid_value { key = "vaults"; message = "vault name must not be empty" })
  else
    match vault.path with
    | None -> Error (Invalid_value { key = path ^ ".path"; message = "is required" })
    | Some source_path when not (valid_relative_path source_path) ->
        Error
          (Invalid_value
             { key = path ^ ".path"; message = "must be a workspace-relative path" })
    | Some source_path -> Ok ({ name = vault.name; path = source_path } : vault_source)

let final_vaults = function
  | None -> Ok default.vaults
  | Some [] ->
      Error (Invalid_value { key = "vaults"; message = "must define at least one vault" })
  | Some vaults ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | vault :: rest -> (
            match final_vault vault with
            | Error _ as error -> error
            | Ok vault ->
                if
                  List.exists
                    (fun (existing : vault_source) ->
                      String.equal existing.name vault.name)
                    acc
                then
                  Error
                    (Invalid_value
                       {
                         key = "vaults." ^ vault.name;
                         message = "is defined more than once";
                       })
                else loop (vault :: acc) rest)
      in
      loop [] vaults

let final_index_file note_kinds (file : index_file_partial) =
  let path = "index.files." ^ file.name in
  if file.name = "" then
    Error
      (Invalid_value { key = "index.files"; message = "file source name must not be empty" })
  else
    match file.path with
    | None -> Error (Invalid_value { key = path ^ ".path"; message = "is required" })
    | Some source_path when not (valid_relative_path source_path) ->
        Error
          (Invalid_value
             { key = path ^ ".path"; message = "must be a workspace-relative file" })
    | Some source_path when not (markdown_file source_path) ->
        Error
          (Invalid_value
             { key = path ^ ".path"; message = "must name a markdown file" })
    | Some source_path -> (
        match file.kind with
        | Some "" ->
            Error
              (Invalid_value { key = path ^ ".kind"; message = "must not be empty" })
        | Some kind
          when not
                 (List.exists
                    (fun (note_kind : note_kind) -> String.equal note_kind.name kind)
                    note_kinds) ->
            Error
              (Invalid_value
                 { key = path ^ ".kind"; message = "must name a configured note kind" })
        | kind -> Ok ({ name = file.name; path = source_path; kind } : index_file))

let final_index_files note_kinds = function
  | None -> Ok default.index_files
  | Some files ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | file :: rest -> (
            match final_index_file note_kinds file with
            | Error _ as error -> error
            | Ok file ->
                if
                  List.exists
                    (fun (existing : index_file) -> String.equal existing.name file.name)
                    acc
                then
                  Error
                    (Invalid_value
                       {
                         key = "index.files." ^ file.name;
                         message = "is defined more than once";
                       })
                else loop (file :: acc) rest)
      in
      loop [] files

let final_default_vault vaults = function
  | Some "" ->
      Error (Invalid_value { key = "default_vault"; message = "must not be empty" })
  | default_vault ->
      let default_vault =
        match default_vault with
        | Some name -> name
        | None -> default.default_vault
      in
      if
        List.exists
          (fun (vault : vault_source) -> String.equal vault.name default_vault)
          vaults
      then Ok default_vault
      else
        Error
          (Invalid_value
             { key = "default_vault"; message = "must name a configured vault" })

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

let valid_workspace_root root =
  root <> ""
  && not (String.contains root '\000')
  && (not (Filename.is_relative root) || not (contains_parent_segment root))

let apply_partial partial =
  match final_note_kinds partial.note_kinds with
  | Error _ as error -> error
  | Ok note_kinds -> (
      match final_vaults partial.vaults with
      | Error _ as error -> error
      | Ok vaults -> (
          match final_default_vault vaults partial.default_vault with
          | Error _ as error -> error
          | Ok default_vault -> (
              match final_index_files note_kinds partial.index_files with
              | Error _ as error -> error
              | Ok index_files -> (
                  match partial.kindless_kind with
      | Some "" ->
          Error
            (Invalid_value
               { key = "note.kindless_kind"; message = "must not be empty" })
      | Some kind
        when not
               (List.exists
                  (fun (note_kind : note_kind) -> String.equal note_kind.name kind)
                  note_kinds) ->
          Error
            (Invalid_value
               {
                 key = "note.kindless_kind";
                 message = "must name a configured note kind";
               })
      | kindless_kind ->
          let max_file_size_bytes =
            Option.value partial.max_file_size_bytes
              ~default:default.max_file_size_bytes
          in
          let respect_gitignore =
            Option.value partial.respect_gitignore
              ~default:default.respect_gitignore
          in
          let embedding_enabled =
            Option.value partial.embedding_enabled
              ~default:default.embedding_enabled
          in
          let embedding_dimensions =
            Option.value partial.embedding_dimensions
              ~default:default.embedding_dimensions
          in
          let embedding_model =
            Option.value partial.embedding_model ~default:default.embedding_model
          in
          let embedding_batch_size =
            Option.value partial.embedding_batch_size
              ~default:default.embedding_batch_size
          in
          let embedding_concurrency =
            Option.value partial.embedding_concurrency
              ~default:default.embedding_concurrency
          in
          if max_file_size_bytes < 0 then
            Error
              (Invalid_value
                 {
                   key = "files.max_file_size_bytes";
                   message = "must be non-negative";
                 })
          else if embedding_dimensions <= 0 then
            Error
              (Invalid_value
                 { key = "embedding.dimensions"; message = "must be positive" })
          else if embedding_batch_size <= 0 then
            Error
              (Invalid_value
                 { key = "embedding.batch_size"; message = "must be positive" })
          else if embedding_concurrency <= 0 then
            Error
              (Invalid_value
                 { key = "embedding.concurrency"; message = "must be positive" })
          else if String.equal embedding_model "" then
            Error
              (Invalid_value
                 { key = "embedding.model"; message = "must not be empty" })
          else if
            match partial.workspace_root with
            | Some root -> not (valid_workspace_root root)
            | None -> false
          then
            Error
              (Invalid_value
                 {
                   key = "workspace_root";
                   message =
                     "must be an absolute path or a relative path without '..'";
                 })
          else
            Ok
              ({
                workspace_root = partial.workspace_root;
                default_vault;
                vaults;
                index_files;
                note_kinds;
                kindless_kind;
                max_file_size_bytes;
                respect_gitignore;
                embedding_enabled;
                embedding_provider =
                  Option.value partial.embedding_provider
                    ~default:default.embedding_provider;
                embedding_model;
                embedding_dimensions;
                embedding_batch_size;
                embedding_concurrency;
                search_backlinks_cap =
                  Option.value partial.search_backlinks_cap
                    ~default:default.search_backlinks_cap;
              } : t)))))

let load_file path = Result.bind (load_partial path) apply_partial

let find_note_kind (config : t) name =
  List.find_opt
    (fun (kind : note_kind) -> String.equal kind.name name)
    config.note_kinds

let find_vault (config : t) name =
  List.find_opt
    (fun (vault : vault_source) -> String.equal vault.name name)
    config.vaults

let declared_scalar_fields (config : t) =
  config.note_kinds
  |> List.concat_map (fun (kind : note_kind) ->
         kind.fields
         |> List.filter_map (fun (name, (field : note_field)) ->
                if
                  is_scalar_field_type field.field_type
                  && not (List.exists (String.equal name) universal_note_columns)
                then Some (name, field.field_type)
                else None))
  |> List.sort_uniq (fun (left_name, _) (right_name, _) ->
         String.compare left_name right_name)

let relation_names (config : t) =
  config.note_kinds
  |> List.concat_map (fun (kind : note_kind) ->
         kind.fields
         |> List.filter_map (fun (_name, (field : note_field)) ->
                match (field.field_type, field.relation) with
                | (Field_link | Field_link_list), Some relation -> Some relation
                | _ -> None))
  |> List.sort_uniq String.compare

let field_type_tag = function
  | Field_string -> "string"
  | Field_number -> "number"
  | Field_bool -> "bool"
  | Field_enum values -> "enum:" ^ String.concat "," values
  | Field_link -> "link"
  | Field_link_list -> "link_list"

let canonical_field (name, (field : note_field)) =
  String.concat ":"
    [
      name;
      field_type_tag field.field_type;
      Option.value field.relation ~default:"";
    ]

let canonical_kind (kind : note_kind) =
  let fields =
    kind.fields
    |> List.sort (fun (left, _) (right, _) -> String.compare left right)
    |> List.map canonical_field
    |> String.concat ";"
  in
  String.concat "|"
    [
      kind.name;
      kind.folder;
      Option.value kind.template ~default:"";
      String.concat "," (List.sort String.compare kind.required);
      string_of_bool kind.extra_fields;
      fields;
    ]

let canonical_vault (vault : vault_source) =
  String.concat "|" [ vault.name; vault.path ]

let canonical_index_file (file : index_file) =
  String.concat "|"
    [ file.name; file.path; Option.value file.kind ~default:"" ]

let index_rules_hash (config : t) =
  let kinds =
    config.note_kinds
    |> List.sort (fun (left : note_kind) (right : note_kind) ->
           String.compare left.name right.name)
    |> List.map canonical_kind
  in
  let vaults =
    config.vaults
    |> List.sort (fun (left : vault_source) (right : vault_source) ->
           String.compare left.name right.name)
    |> List.map canonical_vault
  in
  let files =
    config.index_files
    |> List.sort (fun (left : index_file) (right : index_file) ->
           String.compare left.name right.name)
    |> List.map canonical_index_file
  in
  [
    "default_vault=" ^ config.default_vault;
    "kindless_kind=" ^ Option.value config.kindless_kind ~default:"";
    "respect_gitignore=" ^ string_of_bool config.respect_gitignore;
    "vaults=" ^ String.concat ";" vaults;
    "index_files=" ^ String.concat ";" files;
  ]
  @ kinds
  |> String.concat "\n"
  |> Digest.string |> Digest.to_hex

let load ~workspace_root =
  let vault_config_path =
    Filename.concat (Filename.concat workspace_root ".nema") "config.toml"
  in
  load_file vault_config_path

let load_global () = load_file (global_config_path ())
