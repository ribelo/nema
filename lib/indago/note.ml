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

let slug title =
  let buffer = Buffer.create (String.length title) in
  let add_dash () =
    if Buffer.length buffer > 0 then
      let last = Buffer.nth buffer (Buffer.length buffer - 1) in
      if last <> '-' then Buffer.add_char buffer '-'
  in
  String.iter
    (function
      | 'A' .. 'Z' as ch -> Buffer.add_char buffer (Char.lowercase_ascii ch)
      | 'a' .. 'z' | '0' .. '9' as ch -> Buffer.add_char buffer ch
      | _ -> add_dash ())
    title;
  let text = Buffer.contents buffer in
  let len = String.length text in
  if len = 0 then "note"
  else if text.[len - 1] = '-' then String.sub text 0 (len - 1)
  else text

let yaml_string text =
  let buffer = Buffer.create (String.length text + 2) in
  Buffer.add_char buffer '"';
  String.iter
    (function
      | '\\' -> Buffer.add_string buffer "\\\\"
      | '"' -> Buffer.add_string buffer "\\\""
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

let rec render_value = function
  | Null -> "null"
  | Bool true -> "true"
  | Bool false -> "false"
  | Number value -> value
  | Bare value -> value
  | String value -> yaml_string value
  | List values -> "[" ^ (values |> List.map render_value |> String.concat ", ") ^ "]"
  | Object fields ->
      let field (key, value) = yaml_string key ^ ": " ^ render_value value in
      "{" ^ (fields |> List.map field |> String.concat ", ") ^ "}"

let render_field (key, value) = key ^ ": " ^ render_value value

let rec merge_fields base updates =
  let remove key fields = List.filter (fun (existing, _) -> existing <> key) fields in
  match updates with
  | [] -> base
  | (key, value) :: rest -> merge_fields (remove key base @ [ (key, value) ]) rest

let parse_frontmatter_flag text =
  match String.index_opt text '=' with
  | None -> Error "frontmatter must have KEY=VALUE shape"
  | Some 0 -> Error "frontmatter key must not be empty"
  | Some index ->
      let key = String.sub text 0 index |> String.trim in
      let value =
        String.sub text (index + 1) (String.length text - index - 1)
        |> String.trim
      in
      if key = "" then Error "frontmatter key must not be empty"
      else
        let value =
          if String.length value >= 4 && String.starts_with ~prefix:"[[" value
             && String.ends_with ~suffix:"]]" value
          then String value
          else if String.contains value ',' then
            List
              (value |> String.split_on_char ',' |> List.map String.trim
             |> List.filter (fun item -> item <> "")
             |> List.map (fun item -> Bare item))
          else
            match String.lowercase_ascii value with
            | "true" -> Bool true
            | "false" -> Bool false
            | "null" | "~" | "" -> Null
            | _ -> (
                match int_of_string_opt value with
                | Some _ -> Number value
                | None -> (
                    match float_of_string_opt value with
                    | Some _ when String.contains value '.' -> Number value
                    | _ -> Bare value))
        in
        Ok (key, value)

module Json_parser = struct
  type token =
    | Lbrace
    | Rbrace
    | Lbracket
    | Rbracket
    | Colon
    | Comma
    | T_string of string
    | T_number of string
    | True
    | False
    | T_null

  exception Error of string

  let is_space = function ' ' | '\n' | '\r' | '\t' -> true | _ -> false
  let is_digit = function '0' .. '9' -> true | _ -> false

  let decode_escape = function
    | '"' -> '"'
    | '\\' -> '\\'
    | '/' -> '/'
    | 'b' -> '\b'
    | 'f' -> '\012'
    | 'n' -> '\n'
    | 'r' -> '\r'
    | 't' -> '\t'
    | ch -> raise (Error ("unsupported JSON escape: \\" ^ String.make 1 ch))

  let string_at text index =
    let buffer = Buffer.create 16 in
    let rec loop index =
      if index >= String.length text then raise (Error "unterminated JSON string")
      else
        match text.[index] with
        | '"' -> (Buffer.contents buffer, index + 1)
        | '\\' when index + 1 < String.length text ->
            Buffer.add_char buffer (decode_escape text.[index + 1]);
            loop (index + 2)
        | '\\' -> raise (Error "unterminated JSON escape")
        | ch ->
            Buffer.add_char buffer ch;
            loop (index + 1)
    in
    loop index

  let number_at text index =
    let rec loop index =
      if index < String.length text then
        match text.[index] with
        | '0' .. '9' | '-' | '+' | '.' | 'e' | 'E' -> loop (index + 1)
        | _ -> index
      else index
    in
    let stop = loop index in
    if stop = index then raise (Error "expected JSON number")
    else (String.sub text index (stop - index), stop)

  let literal text index literal token =
    let len = String.length literal in
    if index + len <= String.length text && String.sub text index len = literal
    then (token, index + len)
    else raise (Error ("expected " ^ literal))

  let tokenize text =
    let rec loop index acc =
      if index >= String.length text then List.rev acc
      else if is_space text.[index] then loop (index + 1) acc
      else
        match text.[index] with
        | '{' -> loop (index + 1) (Lbrace :: acc)
        | '}' -> loop (index + 1) (Rbrace :: acc)
        | '[' -> loop (index + 1) (Lbracket :: acc)
        | ']' -> loop (index + 1) (Rbracket :: acc)
        | ':' -> loop (index + 1) (Colon :: acc)
        | ',' -> loop (index + 1) (Comma :: acc)
        | '"' ->
            let value, index = string_at text (index + 1) in
            loop index (T_string value :: acc)
        | '-' | '0' .. '9' ->
            let value, index = number_at text index in
            loop index (T_number value :: acc)
        | 't' ->
            let token, index = literal text index "true" True in
            loop index (token :: acc)
        | 'f' ->
            let token, index = literal text index "false" False in
            loop index (token :: acc)
        | 'n' ->
            let token, index = literal text index "null" T_null in
            loop index (token :: acc)
        | ch -> raise (Error ("unexpected JSON character: " ^ String.make 1 ch))
    in
    loop 0 []

  let rec value = function
    | T_string value :: rest -> (String value, rest)
    | T_number value :: rest -> (Number value, rest)
    | True :: rest -> (Bool true, rest)
    | False :: rest -> (Bool false, rest)
    | T_null :: rest -> (Null, rest)
    | Lbracket :: rest -> array [] rest
    | Lbrace :: rest -> object_ [] rest
    | _ -> raise (Error "expected JSON value")

  and array acc = function
    | Rbracket :: rest -> (List (List.rev acc), rest)
    | tokens ->
        let item, rest = value tokens in
        (match rest with
        | Comma :: rest -> array (item :: acc) rest
        | Rbracket :: rest -> (List (List.rev (item :: acc)), rest)
        | _ -> raise (Error "expected ',' or ']'"))

  and object_ acc = function
    | Rbrace :: rest -> (Object (List.rev acc), rest)
    | T_string key :: Colon :: rest ->
        let item, rest = value rest in
        (match rest with
        | Comma :: rest -> object_ ((key, item) :: acc) rest
        | Rbrace :: rest -> (Object (List.rev ((key, item) :: acc)), rest)
        | _ -> raise (Error "expected ',' or '}'"))
    | _ -> raise (Error "expected JSON object field")

  let parse text =
    try
      match value (tokenize text) with
      | value, [] -> Ok value
      | _ -> Error "trailing JSON input"
    with Error message -> Error message
end

let object_field key fields = List.assoc_opt key fields

let object_fields = function
  | Object fields -> Ok fields
  | _ -> Error "JSON input must be an object"

let parse_new_json text =
  match Json_parser.parse text with
  | Error _ as error -> error
  | Ok value -> (
      match object_fields value with
      | Error _ as error -> error
      | Ok fields -> (
          match object_field "title" fields with
          | Some (String title) ->
              let frontmatter =
                match object_field "frontmatter" fields with
                | None -> Ok []
                | Some (Object fields) -> Ok fields
                | Some _ -> Error "frontmatter must be a JSON object"
              in
              let body =
                match object_field "body" fields with
                | None -> Ok None
                | Some (String body) -> Ok (Some body)
                | Some _ -> Error "body must be a string"
              in
              (match (frontmatter, body) with
              | Ok frontmatter, Ok body -> Ok (title, frontmatter, body)
              | Error _ as error, _ | _, (Error _ as error) -> error)
          | Some _ -> Error "title must be a string"
          | None -> Error "title is required"))

let parse_update_json text =
  match Json_parser.parse text with
  | Error _ as error -> error
  | Ok value -> (
      match object_fields value with
      | Error _ as error -> error
      | Ok fields ->
          if object_field "title" fields <> None then Error "title is not accepted by note update"
          else
            let frontmatter =
              match object_field "frontmatter" fields with
              | None -> Ok []
              | Some (Object fields) -> Ok fields
              | Some _ -> Error "frontmatter must be a JSON object"
            in
            let body =
              match object_field "body" fields with
              | None -> Ok None
              | Some (String body) -> Ok (Some body)
              | Some _ -> Error "body must be a string"
            in
            match (frontmatter, body) with
            | Ok [], Ok None -> Error "note update requires frontmatter or body"
            | Ok frontmatter, Ok body -> Ok (frontmatter, body)
            | Error _ as error, _ | _, (Error _ as error) -> error)

let uuid4 () =
  let hex = "0123456789abcdef" in
  let nibble () = hex.[Random.int 16] in
  let buffer = Buffer.create 36 in
  for index = 0 to 35 do
    match index with
    | 8 | 13 | 18 | 23 -> Buffer.add_char buffer '-'
    | 14 -> Buffer.add_char buffer '4'
    | 19 ->
        let value = 8 + Random.int 4 in
        Buffer.add_char buffer hex.[value]
    | _ -> Buffer.add_char buffer (nibble ())
  done;
  Buffer.contents buffer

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
    with Sys_error message -> Error message
  else Error ("template not found: " ^ name)

let note_dir vault =
  let folder = vault.Vault.config.note_folder in
  if folder = "" then Ok vault.root
  else if Filename.is_relative folder && not (String.contains folder '\000') then
    Ok (Filename.concat vault.root folder)
  else Error "note.default_folder must be relative to the vault root"

let available_path dir base =
  let rec loop suffix =
    let name =
      if suffix = 1 then base ^ ".md" else Printf.sprintf "%s-%d.md" base suffix
    in
    let path = Filename.concat dir name in
    if Sys.file_exists path then loop (suffix + 1) else path
  in
  loop 1

let render_frontmatter fields =
  "---\n" ^ (fields |> List.map render_field |> String.concat "\n") ^ "\n---\n"

let render ~tm ~uuid ~title ?body ?(frontmatter = []) template =
  let id = timestamp tm in
  let fields =
    merge_fields
      [
        ("id", Bare id);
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

let create ?now ?uuid ?editor ?(frontmatter = []) ?body ~vault ~title ~template ~edit () =
  if String.trim title = "" then Error "note title must not be empty"
  else if not (marker_exists vault) then
    Error ("vault marker not found: " ^ Vault.marker_dir vault.root)
  else
    let now = Option.value now ~default:(Unix.gettimeofday ()) in
    let tm = Unix.localtime now in
    let uuid = Option.value uuid ~default:(uuid4 ()) in
    match note_dir vault with
    | Error _ as error -> error
    | Ok dir -> (
        let template_result =
          match template with None -> Ok None | Some name -> read_template vault name |> Result.map Option.some
        in
        match template_result with
        | Error _ as error -> error
        | Ok template -> (
            try
              mkdir_p dir;
              let path = available_path dir (timestamp tm ^ "-" ^ slug title) in
              let contents = render ~tm ~uuid ~title ?body ~frontmatter template in
              Out_channel.with_open_bin path (fun channel -> output_string channel contents);
              if edit then
                let editor =
                  match editor with
                  | Some value -> value
                  | None -> Option.value (Sys.getenv_opt "EDITOR") ~default:"vi"
                in
                let status = Sys.command (editor ^ " " ^ Filename.quote path) in
                if status <> 0 then Error (Printf.sprintf "editor exited with status %d" status)
                else Ok path
              else Ok path
            with Sys_error message -> Error message))

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error message -> Error message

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
      Error message
  | Unix.Unix_error (_, _, message) ->
      (try if Sys.file_exists tmp then Unix.unlink tmp with _ -> ());
      Error message

let has_md_suffix path = Filename.check_suffix path ".md"

let resolve_existing_path ref =
  let path = if Filename.is_relative ref then Filename.concat (Sys.getcwd ()) ref else ref in
  if Sys.file_exists path && not (Sys.is_directory path) then Some path else None

let collect_markdown_files root =
  let rec loop acc dir =
    Sys.readdir dir
    |> Array.fold_left
         (fun acc name ->
           let path = Filename.concat dir name in
           if name = ".indago" then acc
           else if Sys.is_directory path then loop acc path
           else if has_md_suffix path then path :: acc
           else acc)
         acc
  in
  loop [] root

let resolve_ref ~vault ~ref =
  match resolve_existing_path ref with
  | Some path -> Ok path
  | None ->
      let stem = if has_md_suffix ref then Filename.chop_suffix ref ".md" else ref in
      let matches =
        collect_markdown_files vault.Vault.root
        |> List.filter (fun path ->
               let name = Filename.basename path in
               let candidate =
                 if has_md_suffix name then Filename.chop_suffix name ".md" else name
               in
               candidate = stem)
      in
      match matches with
      | [ path ] -> Ok path
      | [] -> Error ("note ref not found: " ^ ref)
      | _ -> Error ("note ref is ambiguous: " ^ ref)

let split_frontmatter source =
  let lines = String.split_on_char '\n' source in
  match lines with
  | first :: rest when String.trim first = "---" ->
      let rec loop raw = function
        | [] -> Error "unterminated frontmatter"
        | line :: tail when String.trim line = "---" ->
            let raw_text = String.concat "\n" (List.rev raw) in
            let body = String.concat "\n" tail in
            Ok (Some raw_text, body)
        | line :: tail -> loop (line :: raw) tail
      in
      loop [] rest
  | _ -> Ok (None, source)

let parse_fields raw =
  match Frontmatter.parse ~source:raw ~start_offset:0 ~raw with
  | Error error -> Error (Format.asprintf "%a" Parse_error.pp error)
  | Ok frontmatter ->
      Ok
        (List.map
           (fun (key, value) -> (key, frontmatter_value_of_yaml value))
           frontmatter.fields)

let top_level_key line =
  if line = "" || line.[0] = ' ' || line.[0] = '\t' then None
  else
    match String.index_opt line ':' with
    | None -> None
    | Some 0 -> None
    | Some index -> Some (String.sub line 0 index |> String.trim)

let patch_frontmatter_raw raw updates =
  let updates = merge_fields [] updates in
  let update_for key = List.assoc_opt key updates in
  let lines = String.split_on_char '\n' raw in
  let seen = ref [] in
  let patched =
    lines
    |> List.filter_map (fun line ->
           match top_level_key line with
           | Some key when update_for key <> None ->
               if List.mem key !seen then None
               else (
                 seen := key :: !seen;
                 Some (render_field (key, Option.get (update_for key))))
           | _ -> Some line)
  in
  let appended =
    updates
    |> List.filter (fun (key, _) -> not (List.mem key !seen))
    |> List.map render_field
  in
  String.concat "\n" (patched @ appended)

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
              match parse_fields raw with
              | Error _ as error -> error
              | Ok frontmatter -> Ok { path; frontmatter; body })))

let update ~vault ~ref ~frontmatter ~body =
  if frontmatter = [] && body = None then Error "note update requires frontmatter or body"
  else
    match resolve_ref ~vault ~ref with
    | Error _ as error -> error
    | Ok path -> (
        match read_file path with
        | Error _ as error -> error
        | Ok source -> (
            match split_frontmatter source with
            | Error _ as error -> error
            | Ok (raw, old_body) -> (
                let existing =
                  match raw with
                  | None -> Ok []
                  | Some raw -> parse_fields raw
                in
                match existing with
                | Error _ as error -> error
                | Ok _ ->
                    let body = Option.value body ~default:old_body in
                    let frontmatter =
                      match raw with
                      | None -> render_frontmatter frontmatter
                      | Some raw ->
                          "---\n" ^ patch_frontmatter_raw raw frontmatter ^ "\n---\n"
                    in
                    let contents = frontmatter ^ body in
                    match write_file_atomic path contents with
                    | Error _ as error -> error
                    | Ok () -> Ok path)))
