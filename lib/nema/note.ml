let pad2 value = if value < 10 then "0" ^ string_of_int value else string_of_int value

let timestamp tm =
  Printf.sprintf "%04d%s%s%s%s" (tm.Unix.tm_year + 1900) (pad2 (tm.tm_mon + 1))
    (pad2 tm.tm_mday) (pad2 tm.tm_hour) (pad2 tm.tm_min)

let iso8601 tm =
  Printf.sprintf "%04d-%s-%sT%s:%s:%s" (tm.Unix.tm_year + 1900)
    (pad2 (tm.tm_mon + 1)) (pad2 tm.tm_mday) (pad2 tm.tm_hour)
    (pad2 tm.tm_min) (pad2 tm.tm_sec)

let format_token tm token =
  match token with
  | 'Y' -> Printf.sprintf "%04d" (tm.Unix.tm_year + 1900)
  | 'm' -> pad2 (tm.tm_mon + 1)
  | 'd' -> pad2 tm.tm_mday
  | 'H' -> pad2 tm.tm_hour
  | 'M' -> pad2 tm.tm_min
  | 'S' -> pad2 tm.tm_sec
  | token -> "%" ^ String.make 1 token

let format_time tm fmt =
  let buffer = Buffer.create (String.length fmt) in
  let rec loop index =
    if index >= String.length fmt then Buffer.contents buffer
    else if fmt.[index] = '%' && index + 1 < String.length fmt then (
      Buffer.add_string buffer (format_token tm fmt.[index + 1]);
      loop (index + 2))
    else (
      Buffer.add_char buffer fmt.[index];
      loop (index + 1))
  in
  loop 0

let slug = Slug.filename

type error =
  | Invalid_value of string
  | Json_error of string
  | Io_error of string
  | Parse_error of Parse_error.t
  | Vault_marker_missing of string
  | Note_ref_not_found of string
  | Ambiguous_note_ref of string
  | Note_ref_outside_vault of string
  | Editor_failed of int

let pp_error ppf = function
  | Invalid_value message | Json_error message | Io_error message ->
      Format.pp_print_string ppf message
  | Parse_error error -> Parse_error.pp ppf error
  | Vault_marker_missing path ->
      Format.fprintf ppf "vault marker not found: %s" path
  | Note_ref_not_found ref -> Format.fprintf ppf "note ref not found: %s" ref
  | Ambiguous_note_ref ref -> Format.fprintf ppf "note ref is ambiguous: %s" ref
  | Note_ref_outside_vault ref ->
      Format.fprintf ppf
        "note ref resolves outside the vault and was refused: %s" ref
  | Editor_failed status ->
      Format.fprintf ppf "editor exited with status %d" status

let show_error error = Format.asprintf "%a" pp_error error

let yaml_string text =
  let buffer = Buffer.create (String.length text + 2) in
  Buffer.add_char buffer '"';
  String.iter
    (function
      | '\\' -> Buffer.add_string buffer "\\\\"
      | '"' -> Buffer.add_string buffer "\\\""
      | '\n' -> Buffer.add_string buffer "\\n"
      | '\r' -> Buffer.add_string buffer "\\r"
      | '\t' -> Buffer.add_string buffer "\\t"
      | ch when Char.code ch < 0x20 ->
          Buffer.add_string buffer (Printf.sprintf "\\u%04x" (Char.code ch))
      | ch -> Buffer.add_char buffer ch)
    text;
  Buffer.add_char buffer '"';
  Buffer.contents buffer

type frontmatter_value =
  | Null
  | Bool of bool
  | Number of string
  | Bare of string
  | String of string
  | List of frontmatter_value list
  | Object of (string * frontmatter_value) list

type show = {
  path : string;
  frontmatter : (string * frontmatter_value) list;
  body : string;
}

let rec frontmatter_value_of_yaml = function
  | Ast.Yaml_null -> Null
  | Yaml_bool value -> Bool value
  | Yaml_number value -> Number value
  | Yaml_date value -> String value
  | Yaml_string value -> String value
  | Yaml_list values -> List (List.map frontmatter_value_of_yaml values)
  | Yaml_object fields ->
      Object
        (List.map
           (fun (key, value) -> (key, frontmatter_value_of_yaml value))
           fields)

let rec to_json = function
  | Null -> Output.Json.Null
  | Bool value -> Output.Json.Bool value
  | Number value -> (
      match int_of_string_opt value with
      | Some number -> Output.Json.Int number
      | None -> (
          match float_of_string_opt value with
          | Some number -> Output.Json.Float number
          | None -> Output.Json.String value))
  | Bare value | String value -> Output.Json.String value
  | List values -> Output.Json.List (List.map to_json values)
  | Object fields ->
      Output.Json.Object
        (List.map (fun (key, value) -> (key, to_json value)) fields)

let rec to_db_value = function
  | Null -> Db.Value.Null
  | Bool value -> Db.Value.Bool value
  | Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Value.Int value
      | None -> (
          match float_of_string_opt value with
          | Some value -> Db.Value.Float value
          | None -> Db.Value.String value))
  | Bare value | String value -> Db.Value.String value
  | List values -> Db.Value.List (List.map to_db_value values)
  | Object fields ->
      Db.Value.Struct
        (List.map (fun (key, value) -> (key, to_db_value value)) fields)

let safe_bare_yaml text =
  text <> ""
  && String.trim text = text
  && not
       (String.exists
          (function
            | '[' | ']' | '{' | '}' | ':' | '#' | '&' | '*' | '!' | '|' | '>'
            | '\'' | '"' | '\n' | '\r' | '\t' ->
                true
            | _ -> false)
          text)
  (* A bare scalar that the frontmatter parser would read back as a non-string
     (a reserved word, number, or date) must stay quoted to preserve its type. *)
  && (match String.lowercase_ascii text with
     | "true" | "false" | "null" | "~" -> false
     | _ -> true)
  && (not (Frontmatter.is_number text))
  && not (Frontmatter.looks_like_number text)
  && not (Frontmatter.is_iso_date text)

let record_to_json (record : show) =
  Output.Json.Object
    [
      ("path", Output.Json.String record.path);
      ( "frontmatter",
        Output.Json.Object
          (List.map (fun (key, value) -> (key, to_json value)) record.frontmatter) );
      ("body", Output.Json.String record.body);
    ]

let record_to_pretty (record : show) =
  let frontmatter =
    record.frontmatter
    |> List.map (fun (key, value) ->
           key ^ ": " ^ Output.Json.to_string (to_json value))
    |> String.concat "\n"
  in
  if frontmatter = "" then record.body
  else "frontmatter:\n" ^ frontmatter ^ "\n---\n" ^ record.body

let rec of_json = function
  | Output.Json.Null -> Null
  | Output.Json.Bool value -> Bool value
  | Output.Json.Int value -> Number (Int.to_string value)
  | Output.Json.Float value -> Number (Printf.sprintf "%.14g" value)
  | Output.Json.String value -> String value
  | Output.Json.List values -> List (List.map of_json values)
  | Output.Json.Object fields ->
      Object (List.map (fun (key, value) -> (key, of_json value)) fields)

let rec yaml_at indent = function
  | Null -> "null"
  | Bool true -> "true"
  | Bool false -> "false"
  | Number v | Bare v -> v
  | String v -> yaml_string v
  | List [] -> "[]"
  | List values
    when List.for_all
           (function Null | Bool _ | Number _ | Bare _ | String _ -> true | _ -> false)
           values ->
      let scalar_yaml = function
        | Null | Bool _ | Number _ | Bare _ | String _ as value -> yaml_at 0 value
        | List _ | Object _ -> invalid_arg "scalar_yaml"
      in
      "["
      ^ (values |> List.map scalar_yaml |> String.concat ", ")
      ^ "]"
  | List values ->
      let pad = String.make indent ' ' in
      String.concat "\n"
        (List.map (fun v ->
             match v with
             | Null | Bool _ | Number _ | Bare _ | String _ ->
                 pad ^ "- " ^ yaml_at 0 v
             | _ ->
                 pad ^ "-\n" ^ yaml_at (indent + 2) v)
           values)
  | Object [] -> "{}"
  | Object fields ->
      let pad = String.make indent ' ' in
      String.concat "\n"
        (List.map (fun (k, v) ->
             let k = yaml_key k in
             match v with
             | Null | Bool _ | Number _ | Bare _ | String _ ->
                 pad ^ k ^ ": " ^ yaml_at 0 v
             | _ ->
                 pad ^ k ^ ":\n" ^ yaml_at (indent + 2) v)
           fields)

and yaml_key key =
  (* A key that is not safe as a bare YAML scalar (e.g. it contains ':') must be
     quoted so the round trip through the frontmatter parser preserves it. *)
  if safe_bare_yaml key then key else yaml_string key

let yaml_field (key, value) =
  let key = yaml_key key in
  let rendered = yaml_at 2 value in
  if String.contains rendered '\n' then key ^ ":\n" ^ rendered
  else
    match value with
    | Object (_ :: _) -> key ^ ":\n" ^ rendered
    | _ -> key ^ ": " ^ yaml_at 0 value

let render_frontmatter fields =
  "---\n" ^ String.concat "\n" (List.map yaml_field fields) ^ "\n---\n"

let merge_fields base updates =
  List.fold_left
    (fun acc (key, value) ->
      let filtered =
        List.filter (fun (existing, _) -> existing <> key) acc
      in
      filtered @ [ (key, value) ])
    base updates

let bare_safe_updates fields =
  List.map
    (fun (key, value) ->
      match value with
      | String text when safe_bare_yaml text -> (key, Bare text)
      | _ -> (key, value))
    fields

let rec bare_safe_value = function
  | String text when safe_bare_yaml text -> Bare text
  | List values -> List (List.map bare_safe_value values)
  | Object fields ->
      Object (List.map (fun (key, value) -> (key, bare_safe_value value)) fields)
  | value -> value

let bare_safe_existing fields =
  List.map
    (fun (key, value) ->
      (key, frontmatter_value_of_yaml value |> bare_safe_value))
    fields

let cli_string_value text = if safe_bare_yaml text then Bare text else String text

let parse_frontmatter_flag text =
  match String.index_opt text '=' with
  | None -> Error (Invalid_value "frontmatter must have KEY=VALUE shape")
  | Some 0 -> Error (Invalid_value "frontmatter key must not be empty")
  | Some index ->
      let key = String.sub text 0 index |> String.trim in
      let value =
        String.sub text (index + 1) (String.length text - index - 1)
        |> String.trim
      in
      if key = "" then Error (Invalid_value "frontmatter key must not be empty")
      else
        let value =
          if String.length value >= 4 && String.starts_with ~prefix:"[[" value
             && String.ends_with ~suffix:"]]" value
          then String value
          else if String.contains value ',' then
            List
              (value |> String.split_on_char ',' |> List.map String.trim
             |> List.filter (fun item -> item <> "")
             |> List.map cli_string_value)
          else
            match String.lowercase_ascii value with
            | "true" -> Bool true
            | "false" -> Bool false
            | "null" | "~" | "" -> Null
            | _ ->
                if Frontmatter.is_number value then Number value
                else cli_string_value value
        in
        Ok (key, value)

let parse_new_json text =
  match Output.Json.parse text with
  | Error message -> Error (Json_error message)
  | Ok (Output.Json.Object fields) -> (
      let find_string key =
        match List.assoc_opt key fields with
        | Some (Output.Json.String s) -> Some s
        | Some _ -> None
        | None -> None
      in
      match find_string "title" with
      | None ->
          if List.mem_assoc "title" fields then Error (Invalid_value "title must be a string")
          else Error (Invalid_value "title is required")
      | Some title -> (
          let kind =
            match List.assoc_opt "kind" fields with
            | None -> Error (Invalid_value "kind is required")
            | Some (Output.Json.String kind) -> Ok kind
            | Some _ -> Error (Invalid_value "kind must be a string")
          in
          let frontmatter =
            match List.assoc_opt "frontmatter" fields with
            | None -> Ok []
            | Some (Output.Json.Object fs) ->
                Ok (List.map (fun (k, v) -> (k, of_json v)) fs)
            | Some _ -> Error (Invalid_value "frontmatter must be a JSON object")
          in
          let body =
            match List.assoc_opt "body" fields with
            | None -> Ok None
            | Some (Output.Json.String b) -> Ok (Some b)
            | Some _ -> Error (Invalid_value "body must be a string")
          in
          match (kind, frontmatter, body) with
          | Ok kind, Ok frontmatter, Ok body -> Ok (kind, title, frontmatter, body)
          | Error _ as error, _, _ | _, (Error _ as error), _ | _, _, (Error _ as error) ->
              error))
  | Ok _ -> Error (Invalid_value "JSON input must be an object")

let parse_update_json text =
  match Output.Json.parse text with
  | Error message -> Error (Json_error message)
  | Ok (Output.Json.Object fields) ->
      if List.mem_assoc "title" fields then
        Error (Invalid_value "title is not accepted by note update")
      else begin
        let frontmatter =
          match List.assoc_opt "frontmatter" fields with
          | None -> Ok []
          | Some (Output.Json.Object fs) ->
              Ok (List.map (fun (k, v) -> (k, of_json v)) fs)
          | Some _ -> Error (Invalid_value "frontmatter must be a JSON object")
        in
        let body =
          match List.assoc_opt "body" fields with
          | None -> Ok None
          | Some (Output.Json.String b) -> Ok (Some b)
          | Some _ -> Error (Invalid_value "body must be a string")
        in
        match (frontmatter, body) with
        | Ok [], Ok None -> Error (Invalid_value "note update requires frontmatter or body")
        | Ok frontmatter, Ok body -> Ok (frontmatter, body)
        | Error _ as error, _ | _, (Error _ as error) -> error
      end
  | Ok _ -> Error (Invalid_value "JSON input must be an object")

let random_uuid_bytes () =
  let path = "/dev/urandom" in
  try
    let fd = Unix.openfile path [ Unix.O_RDONLY ] 0 in
    let channel = Unix.in_channel_of_descr fd in
    let bytes = Bytes.create 16 in
    (try
       really_input channel bytes 0 16;
       close_in channel;
       Ok bytes
     with exn ->
       close_in_noerr channel;
       Error (Io_error (Printexc.to_string exn)))
  with Unix.Unix_error (_, _, message) -> Error (Io_error message)

let uuid4 () =
  let hex = "0123456789abcdef" in
  random_uuid_bytes ()
  |> Result.map (fun bytes ->
         Bytes.set bytes 6 (Char.chr ((Char.code (Bytes.get bytes 6) land 0x0f) lor 0x40));
         Bytes.set bytes 8 (Char.chr ((Char.code (Bytes.get bytes 8) land 0x3f) lor 0x80));
         let buffer = Buffer.create 36 in
         for index = 0 to 15 do
           if index = 4 || index = 6 || index = 8 || index = 10 then
             Buffer.add_char buffer '-';
           let byte = Char.code (Bytes.get bytes index) in
           Buffer.add_char buffer hex.[byte lsr 4];
           Buffer.add_char buffer hex.[byte land 0x0f]
         done;
         Buffer.contents buffer)

let replace_placeholders ~tm ~title ~uuid template =
  let rec loop index acc =
    match String.index_from_opt template index '{' with
    | None ->
        Buffer.add_substring acc template index (String.length template - index);
        Buffer.contents acc
    | Some start
      when start + 1 < String.length template && template.[start + 1] = '{' -> (
        Buffer.add_substring acc template index (start - index);
        match String.index_from_opt template (start + 2) '}' with
        | Some close
          when close + 1 < String.length template && template.[close + 1] = '}' ->
            let name = String.sub template (start + 2) (close - start - 2) |> String.trim in
            let replacement =
              if name = "title" then title
              else if name = "uuid" then uuid
              else if String.starts_with ~prefix:"date:" name then
                String.sub name 5 (String.length name - 5) |> format_time tm
              else if String.starts_with ~prefix:"time:" name then
                String.sub name 5 (String.length name - 5) |> format_time tm
              else "{{" ^ name ^ "}}"
            in
            Buffer.add_string acc replacement;
            loop (close + 2) acc
        | _ ->
            Buffer.add_string acc "{{";
            loop (start + 2) acc)
    | Some start ->
        Buffer.add_substring acc template index (start - index + 1);
        loop (start + 1) acc
  in
  loop 0 (Buffer.create (String.length template))

let marker_exists vault = Sys.file_exists (Vault.marker_dir vault.Vault.root)

let mkdir_p path =
  let rec loop path =
    if path = "" || Sys.file_exists path then ()
    else (
      loop (Filename.dirname path);
      Unix.mkdir path 0o755)
  in
  loop path

let read_template vault name =
  let file = name ^ ".md" in
  let local =
    Filename.concat (Filename.concat (Vault.marker_dir vault.Vault.root) "templates") file
  in
  let global = Filename.concat (Config.global_template_dir ()) file in
  let path = if Sys.file_exists local then local else global in
  if Sys.file_exists path then
    try Ok (In_channel.with_open_bin path In_channel.input_all)
    with Sys_error message -> Error (Io_error message)
  else Error (Invalid_value ("template not found: " ^ name))

let note_kind vault kind =
  match Config.find_note_kind vault.Vault.config kind with
  | Some kind -> Ok kind
  | None -> Error (Invalid_value ("unknown note kind: " ^ kind))

let universal_frontmatter_keys =
  [ "kind"; "id"; "title"; "created"; "aliases"; "tags"; "tag" ]

let is_string_value = function
  | String _ | Bare _ | Number _ -> true
  | _ -> false

let validate_list_of_strings name values =
  List.fold_left
    (fun result item ->
      match result with
      | Error _ as error -> error
      | Ok () ->
          if is_string_value item then Ok ()
          else Error (name ^ " must be a list of strings"))
    (Ok ()) values

let validate_universal_key name value =
  match name with
  | "id" | "kind" | "title" ->
      if is_string_value value then Ok ()
      else Error (name ^ " must be a string")
  | "created" -> (
      match value with
      | String text | Bare text | Number text ->
          let n = String.length text in
          let is_digit = function '0' .. '9' -> true | _ -> false in
          if
            n >= 10
            && is_digit text.[0]
            && is_digit text.[1]
            && is_digit text.[2]
            && is_digit text.[3]
            && text.[4] = '-'
            && is_digit text.[5]
            && is_digit text.[6]
            && text.[7] = '-'
            && is_digit text.[8]
            && is_digit text.[9]
            && (n = 10 || text.[10] = 'T' || text.[10] = ' ')
          then Ok ()
          else Error (name ^ " must be a valid ISO 8601 date or datetime")
      | _ -> Error (name ^ " must be a string"))
  | "aliases" | "tags" | "tag" -> (
      match value with
      | String _ | Bare _ | Number _ -> Ok ()
      | List values -> validate_list_of_strings name values
      | _ -> Error (name ^ " must be a string or list of strings"))
  | _ -> Ok ()

let frontmatter_scalar_text = function
  | String value | Bare value | Number value -> Some value
  | Bool true -> Some "true"
  | Bool false -> Some "false"
  | Null | List _ | Object _ -> None

let contains_parent_segment path =
  path
  |> String.map (function '\\' -> '/' | char -> char)
  |> String.split_on_char '/'
  |> List.exists (String.equal "..")

let windows_absolute_target target =
  let target = String.map (function '\\' -> '/' | char -> char) target in
  String.starts_with ~prefix:"//" target
  || (String.length target >= 3
     && (match target.[0] with 'A' .. 'Z' | 'a' .. 'z' -> true | _ -> false)
     && target.[1] = ':'
     && target.[2] = '/')

let unsafe_wikilink_target target =
  (not (Filename.is_relative target))
  || contains_parent_segment target
  || windows_absolute_target target

let exact_wikilink text =
  match Parser.parse (text ^ "\n") with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Wikilink link; _ } ]; _ } ]; _ } ->
      Ok link
  | Ok _ | Error _ -> Error "must be an exact wikilink string"

let validate_relation_link field value =
  match frontmatter_scalar_text value with
  | None -> Error (field ^ " must be a wikilink string")
  | Some text -> (
      match exact_wikilink text with
      | Error message -> Error (field ^ " " ^ message)
      | Ok link when link.Ast.heading <> None || link.block <> None ->
          Error (field ^ " must target a note, not a section or block")
      | Ok link when unsafe_wikilink_target link.target ->
          Error (field ^ " must stay inside the vault")
      | Ok _ -> Ok ())

let validate_field_value field_name (rule : Config.note_field) value =
  match rule.field_type with
  | Config.Field_string -> (
      match value with
      | String _ | Bare _ -> Ok ()
      | _ -> Error (field_name ^ " must be a string"))
  | Config.Field_number -> (
      match value with
      | Number _ -> Ok ()
      | _ -> Error (field_name ^ " must be a number"))
  | Config.Field_bool -> (
      match value with
      | Bool _ -> Ok ()
      | _ -> Error (field_name ^ " must be a bool"))
  | Config.Field_enum values -> (
      match frontmatter_scalar_text value with
      | Some value when List.exists (String.equal value) values -> Ok ()
      | Some value ->
          Error
            (Printf.sprintf "%s must be one of [%s], got %S" field_name
               (String.concat ", " values) value)
      | None -> Error (field_name ^ " must be a scalar enum value"))
  | Config.Field_link -> validate_relation_link field_name value
  | Config.Field_link_list -> (
      match value with
      | List values ->
          values
          |> List.mapi (fun index value ->
                 validate_relation_link
                   (Printf.sprintf "%s[%d]" field_name index)
                   value)
          |> List.fold_left
               (fun result item ->
                 match (result, item) with
                 | Error _ as error, _ | _, (Error _ as error) -> error
                 | Ok (), Ok () -> Ok ())
               (Ok ())
      | _ -> Error (field_name ^ " must be a list of wikilink strings"))

let validate_frontmatter_for_kind (kind_config : Config.note_kind) frontmatter =
  let field_rule name = List.assoc_opt name kind_config.fields in
  let rec require_fields = function
    | [] -> Ok ()
    | field :: rest ->
        if String.equal field "kind" || List.mem_assoc field frontmatter then
          require_fields rest
        else
          Error
            (Invalid_value
               (Printf.sprintf "required field %S is missing for kind %S" field
                  kind_config.name))
  in
  let validate_one (name, value) =
    if List.exists (String.equal name) universal_frontmatter_keys then
      match validate_universal_key name value with
      | Ok () -> Ok ()
      | Error message -> Error (Invalid_value message)
    else
      match field_rule name with
      | None when kind_config.extra_fields -> Ok ()
      | None ->
          Error
            (Invalid_value
               (Printf.sprintf "field %S is not declared for kind %S" name
                  kind_config.name))
      | Some rule -> (
          match validate_field_value name rule value with
          | Ok () -> Ok ()
          | Error message -> Error (Invalid_value message))
  in
  let rec validate_fields = function
    | [] -> Ok ()
    | field :: rest -> (
        match validate_one field with
        | Error _ as error -> error
        | Ok () -> validate_fields rest)
  in
  match require_fields kind_config.required with
  | Error _ as error -> error
  | Ok () -> validate_fields frontmatter

let source_path workspace_root relative =
  if String.equal relative "." then workspace_root
  else Filename.concat workspace_root relative

let default_vault_source vault =
  match Config.find_vault vault.Vault.config vault.config.default_vault with
  | Some source -> Ok source
  | None ->
      Error
        (Invalid_value
           ("default vault is not configured: " ^ vault.config.default_vault))

let note_dir vault (kind : Config.note_kind) =
  match default_vault_source vault with
  | Error _ as error -> error
  | Ok source ->
      let source_root = source_path vault.Vault.root source.path in
      (match Vault.resolve_within vault source_root with
      | Error message -> Error (Invalid_value message)
      | Ok _ ->
          let dir = Filename.concat source_root kind.folder in
          Result.map_error
            (fun message -> Invalid_value message)
            (Vault.resolve_within vault dir)
          |> Result.map (fun _ -> dir))

let open_available_path dir base =
  let rec loop suffix =
    let name =
      if suffix = 1 then base ^ ".md" else Printf.sprintf "%s-%d.md" base suffix
    in
    let path = Filename.concat dir name in
    try
      let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL ] 0o644 in
      Ok (path, fd)
    with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> loop (suffix + 1)
    | Unix.Unix_error (_, _, message) -> Error (Io_error message)
  in
  loop 1

let render ~tm ~id ~uuid ~kind ~title ?body ?(frontmatter = []) template =
  let fields =
    merge_fields
      [
        ("id", Bare id);
        ("kind", Bare kind);
        ("created", Bare (iso8601 tm));
        ("aliases", List [ String title ]);
      ]
      frontmatter
  in
  let default_body =
    match template with
    | None -> "# " ^ title ^ "\n"
    | Some template ->
        let body = replace_placeholders ~tm ~title ~uuid template |> String.trim in
        if body = "" then "# " ^ title ^ "\n" else "# " ^ title ^ "\n\n" ^ body ^ "\n"
  in
  render_frontmatter fields ^ Option.value body ~default:default_body

let create_sync ?now ?uuid ?editor ?(frontmatter = []) ?body ~vault ~kind
    ~title ~edit () =
  if String.trim title = "" then Error (Invalid_value "note title must not be empty")
  else if String.exists (function '\n' | '\r' -> true | _ -> false) title then
    Error (Invalid_value "note title must not contain newlines")
  else if List.mem_assoc "kind" frontmatter then
    Error (Invalid_value "frontmatter.kind is set from --kind and cannot be supplied")
  else if List.mem_assoc "id" frontmatter then
    Error (Invalid_value "frontmatter.id is derived from the filename and cannot be supplied")
  else if not (marker_exists vault) then
    Error (Vault_marker_missing (Vault.marker_dir vault.root))
  else
    let now = Option.value now ~default:(Unix.gettimeofday ()) in
    let tm = Unix.localtime now in
    let uuid =
      match uuid with
      | Some uuid -> Ok uuid
      | None -> uuid4 ()
    in
    match (uuid, note_kind vault kind) with
    | Error _ as error, _ | _, (Error _ as error) -> error
    | Ok uuid, Ok kind_config -> (
        match validate_frontmatter_for_kind kind_config frontmatter with
        | Error _ as error -> error
        | Ok () -> (
        let dir = note_dir vault kind_config in
        match dir with
        | Error _ as error -> error
        | Ok dir -> (
        let template_result =
          match kind_config.template with
          | None -> Ok None
          | Some name -> read_template vault name |> Result.map Option.some
        in
        match template_result with
        | Error _ as error -> error
        | Ok template -> (
            try
              mkdir_p dir;
              let path, fd =
                match open_available_path dir (timestamp tm ^ "-" ^ slug title) with
                | Ok value -> value
                | Error error -> raise (Sys_error (show_error error))
              in
              (* The note id is the unique filename stem chosen above (which
                 carries a -N suffix on collision), not the bare minute-
                 precision timestamp. This keeps ids unique for notes created in
                 the same minute and matches the path-derived id in inv-g0ad. *)
              let id = Filename.remove_extension (Filename.basename path) in
              let contents =
                render ~tm ~id ~uuid ~kind:kind_config.name ~title ?body
                  ~frontmatter template
              in
              let channel = Unix.out_channel_of_descr fd in
              (try
                 output_string channel contents;
                 close_out channel
               with exn ->
                 close_out_noerr channel;
                 (try Unix.unlink path with _ -> ());
                 raise exn);
              if edit then
                let editor =
                  match editor with
                  | Some value -> value
                  | None -> Option.value (Sys.getenv_opt "EDITOR") ~default:"vi"
                in
                let status = Sys.command (editor ^ " " ^ Filename.quote path) in
                if status <> 0 then Error (Editor_failed status)
                else Ok path
              else Ok path
            with Sys_error message -> Error (Io_error message)))))

let create ?now ?uuid ?editor ?frontmatter ?body ~vault ~kind ~title ~edit () =
  Eta.Effect.sync (fun () ->
      create_sync ?now ?uuid ?editor ?frontmatter ?body ~vault ~kind ~title
        ~edit ())
  |> Eta.Effect.bind Eta.Effect.from_result

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error message -> Error (Io_error message)

let write_file_atomic path contents =
  let tmp =
    Filename.concat (Filename.dirname path)
      (Filename.basename path ^ ".tmp." ^ string_of_int (Unix.getpid ()))
  in
  try
    Out_channel.with_open_bin tmp (fun channel -> output_string channel contents);
    Unix.rename tmp path;
    Ok ()
  with
  | Sys_error message ->
      (try if Sys.file_exists tmp then Unix.unlink tmp with _ -> ());
      Error (Io_error message)
  | Unix.Unix_error (_, _, message) ->
      (try if Sys.file_exists tmp then Unix.unlink tmp with _ -> ());
      Error (Io_error message)

let markdown_extensions = [ ".md"; ".markdown" ]
let has_md_suffix path = List.exists (Filename.check_suffix path) markdown_extensions

let chop_md_suffix name =
  match List.find_opt (Filename.check_suffix name) markdown_extensions with
  | Some ext -> Filename.chop_suffix name ext
  | None -> name

let path_candidates path =
  if has_md_suffix path then [ path ]
  else path :: List.map (fun ext -> path ^ ext) markdown_extensions

let resolve_existing_path ~vault ~files ref =
  let path =
    if Filename.is_relative ref then Filename.concat vault.Vault.root ref else ref
  in
  path_candidates path
  |> List.filter (fun path -> Sys.file_exists path && not (Sys.is_directory path))
  |> List.find_map (fun path ->
         match Unix.realpath path with
         | path -> Some (path, List.exists (String.equal path) files)
         | exception Unix.Unix_error _ -> Some (path, false))
  |> function
  | None -> Ok None
  | Some (path, configured) ->
      (* A ref that names an existing path must still resolve inside the workspace;
         reading or writing outside it is a boundary violation (inv-f6fx). *)
      if Result.is_error (Vault.resolve_within vault path) then
        Error (Note_ref_outside_vault ref)
      else if configured then Ok (Some path)
      else Ok None

let collect_markdown_files root =
  let rec loop acc dir =
    match Sys.readdir dir with
    | exception Sys_error message -> Error (Io_error message)
    | names ->
        Array.fold_left
          (fun result name ->
            Result.bind result (fun acc ->
                let path = Filename.concat dir name in
                if name = ".nema" then Ok acc
                else
                  match Unix.lstat path with
                  | exception Unix.Unix_error (_, _, message) ->
                      Error (Io_error message)
                  | { Unix.st_kind = Unix.S_DIR; _ } -> loop acc path
                  | { st_kind = S_REG; _ } when has_md_suffix path ->
                      Ok (path :: acc)
                  | _ -> Ok acc))
          (Ok acc) names
  in
  loop [] root

let resolve_ref ~vault ~ref =
  let files =
    Vault.walk_files vault |> Result.map_error (fun error -> Io_error (Vault.show_error error))
  in
  match files with
  | Error _ as error -> error
  | Ok files -> (
  match resolve_existing_path ~vault ~files ref with
  | Error _ as error -> error
  | Ok (Some path) -> Ok path
  | Ok None ->
      let stem = if has_md_suffix ref then chop_md_suffix ref else ref in
      let matches =
        files
        |> List.filter (fun path ->
             let name = Filename.basename path in
             let candidate =
               if has_md_suffix name then chop_md_suffix name else name
             in
             candidate = stem)
      in
      match matches with
      | [ path ] -> Ok path
      | [] -> Error (Note_ref_not_found ref)
      | _ -> Error (Ambiguous_note_ref ref))

let split_frontmatter source =
  let strip_cr line =
    let len = String.length line in
    if len > 0 && line.[len - 1] = '\r' then String.sub line 0 (len - 1) else line
  in
  let lines = String.split_on_char '\n' source in
  match lines with
  | first :: rest when strip_cr first = "---" ->
      let rec loop raw = function
        | [] ->
            if raw = [] || raw = [""] then Ok (None, source)
            else Error (Invalid_value "unterminated frontmatter")
        | line :: tail when strip_cr line = "---" ->
            let raw_text = String.concat "\n" (List.rev raw) in
            let body = String.concat "\n" tail in
            Ok (Some raw_text, body)
        | line :: tail -> loop (line :: raw) tail
      in
      loop [] rest
  | _ -> Ok (None, source)

let with_notes_lock ~vault f =
  let lock_path = Filename.concat (Vault.marker_dir vault.Vault.root) "notes-lock" in
  try
    let fd = Unix.openfile lock_path [ Unix.O_RDWR; Unix.O_CREAT ] 0o644 in
    let close () = try Unix.close fd with _ -> () in
    try
      Unix.lockf fd Unix.F_LOCK 0;
      let result = f () in
      (try Unix.lockf fd Unix.F_ULOCK 0 with _ -> ());
      close ();
      result
    with exn ->
      (try Unix.lockf fd Unix.F_ULOCK 0 with _ -> ());
      close ();
      raise exn
  with Unix.Unix_error (code, name, arg) ->
    Error
      (Io_error
         (Printf.sprintf "notes lock failed for %s: %s(%s, %s)" lock_path
            name (Unix.error_message code) arg))

let show ~vault ~ref =
  match resolve_ref ~vault ~ref with
  | Error _ as error -> error
  | Ok path -> (
      match read_file path with
      | Error _ as error -> error
      | Ok source -> (
          match split_frontmatter source with
          | Error _ as error -> error
          | Ok (None, body) -> Ok { path; frontmatter = []; body }
          | Ok (Some raw, body) -> (
              match Frontmatter.parse ~source:raw ~start_offset:0 ~raw with
              | Error error -> Error (Parse_error error)
              | Ok frontmatter ->
                  let fields =
                    List.map
                      (fun (key, value) ->
                        (key, frontmatter_value_of_yaml value))
                      frontmatter.Ast.fields
                  in
                  Ok { path; frontmatter = fields; body })))

let kind_from_frontmatter frontmatter =
  match List.assoc_opt "kind" frontmatter with
  | Some (String k | Bare k | Number k) -> Some k
  | _ -> None

let validate_merged_frontmatter vault merged =
  match kind_from_frontmatter merged with
  | None -> Ok ()
  | Some kind_name -> (
      match note_kind vault kind_name with
      | Error _ as error -> error
      | Ok kind_config -> validate_frontmatter_for_kind kind_config merged)

let update ~vault ~ref ~frontmatter ~body =
  if frontmatter = [] && body = None then
    Error (Invalid_value "note update requires frontmatter or body")
  else
    with_notes_lock ~vault (fun () ->
        match resolve_ref ~vault ~ref with
        | Error _ as error -> error
        | Ok path -> (
            match read_file path with
            | Error _ as error -> error
            | Ok source -> (
                match split_frontmatter source with
                | Error _ as error -> error
                | Ok (raw, old_body) -> (
                    let body = Option.value body ~default:old_body in
                    let frontmatter_result =
                      match raw with
                      | None ->
                          (* The note has no frontmatter. Only synthesize a
                             block when the caller actually supplies fields; a
                             body-only update must not inject an empty one. *)
                          if frontmatter = [] then Ok ""
                          else
                            validate_merged_frontmatter vault frontmatter
                            |> Result.map (fun () -> render_frontmatter frontmatter)
                      | Some raw -> (
                          match Frontmatter.parse ~source:raw ~start_offset:0 ~raw with
                          | Error error -> Error (Parse_error error)
                          | Ok parsed ->
                              let existing = bare_safe_existing parsed.Ast.fields in
                              let merged = merge_fields existing (bare_safe_updates frontmatter) in
                              validate_merged_frontmatter vault merged
                              |> Result.map (fun () -> render_frontmatter merged))
                    in
                    match frontmatter_result with
                    | Error _ as error -> error
                    | Ok text ->
                        let contents = text ^ body in
                        match write_file_atomic path contents with
                        | Error _ as error -> error
                        | Ok () -> Ok path))))
