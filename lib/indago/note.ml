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

let render ~tm ~uuid ~title template =
  let id = timestamp tm in
  let header =
    String.concat "\n"
      [
        "---";
        "id: " ^ id;
        "created: " ^ iso8601 tm;
        "aliases: [" ^ yaml_string title ^ "]";
        "---";
        "# " ^ title;
        "";
      ]
  in
  match template with
  | None -> header
  | Some template ->
      let body = replace_placeholders ~tm ~title ~uuid template |> String.trim in
      if body = "" then header else header ^ "\n" ^ body ^ "\n"

let create ?now ?uuid ?editor ~vault ~title ~template ~edit () =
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
              let contents = render ~tm ~uuid ~title template in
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
