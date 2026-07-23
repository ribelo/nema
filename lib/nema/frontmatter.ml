let position ~start_offset raw =
  Position.unsafe_make ~start_offset ~end_offset:(start_offset + String.length raw)

let error ~start_offset raw message =
  Error (Parse_error.make ~position:(position ~start_offset raw) ~message)

let error_at ~start_offset ~line_start ~line_length message =
  let position =
    Position.unsafe_make
      ~start_offset:(start_offset + line_start)
      ~end_offset:(start_offset + line_start + line_length)
  in
  Error (Parse_error.make ~position ~message)

let trim = String.trim
module Key_set = Set.Make (String)

let is_number text =
  Result.is_ok (Output.Json.Number.canonical text)

let is_iso_date text =
  String.length text = 10
  && (match (text.[4], text.[7]) with '-', '-' -> true | _ -> false)
  &&
  let is_digit = function '0' .. '9' -> true | _ -> false in
  is_digit text.[0] && is_digit text.[1] && is_digit text.[2]
  && is_digit text.[3] && is_digit text.[5] && is_digit text.[6]
  && is_digit text.[8] && is_digit text.[9]

let is_valid_iso_date text =
  if not (is_iso_date text) then false
  else
    let int_at start len = int_of_string (String.sub text start len) in
    let year = int_at 0 4 in
    let month = int_at 5 2 in
    let day = int_at 8 2 in
    let leap =
      (year mod 4 = 0 && year mod 100 <> 0) || year mod 400 = 0
    in
    let days_in_month =
      match month with
      | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> 31
      | 4 | 6 | 9 | 11 -> 30
      | 2 -> if leap then 29 else 28
      | _ -> 0
    in
    year > 0 && day >= 1 && day <= days_in_month

let looks_like_number text =
  let len = String.length text in
  let start =
    if len > 0 && (text.[0] = '-' || text.[0] = '+') then 1 else 0
  in
  start < len
  && String.for_all
       (function '0' .. '9' | '.' -> true | _ -> false)
       (String.sub text start (len - start))
  && String.exists (function '0' .. '9' -> true | _ -> false) text

let unquote text =
  let len = String.length text in
  if len >= 2 then
    match (text.[0], text.[len - 1]) with
    | '\'', '\'' ->
        let buffer = Buffer.create (len - 2) in
        let rec loop index =
          if index >= len - 1 then Buffer.contents buffer
          else if
            text.[index] = '\'' && index + 1 < len - 1
            && text.[index + 1] = '\''
          then (
            Buffer.add_char buffer '\'';
            loop (index + 2))
          else (
            Buffer.add_char buffer text.[index];
            loop (index + 1))
        in
        loop 1
    | '"', '"' ->
        let buffer = Buffer.create (len - 2) in
        let is_hex ch =
          (ch >= '0' && ch <= '9')
          || (ch >= 'a' && ch <= 'f')
          || (ch >= 'A' && ch <= 'F')
        in
        let rec loop index =
          if index >= len - 1 then Buffer.contents buffer
          else if text.[index] = '\\' && index + 1 < len then (
            match text.[index + 1] with
            | '"' -> Buffer.add_char buffer '"'; loop (index + 2)
            | '\\' -> Buffer.add_char buffer '\\'; loop (index + 2)
            | 'n' -> Buffer.add_char buffer '\n'; loop (index + 2)
            | 'r' -> Buffer.add_char buffer '\r'; loop (index + 2)
            | 't' -> Buffer.add_char buffer '\t'; loop (index + 2)
            | 'u' when index + 5 < len
              && is_hex text.[index + 2]
              && is_hex text.[index + 3]
              && is_hex text.[index + 4]
              && is_hex text.[index + 5] ->
                let code =
                  int_of_string ("0x" ^ String.sub text (index + 2) 4)
                in
                Uutf.Buffer.add_utf_8 buffer (Uchar.of_int code);
                loop (index + 6)
            | other -> Buffer.add_char buffer other; loop (index + 2))
          else (
            Buffer.add_char buffer text.[index];
            loop (index + 1))
        in
        loop 1
    | _ -> text
  else text

let reject_yaml_feature ~start_offset raw text =
  let text = trim text in
  let yaml_name_char = function
    | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
    | _ -> false
  in
  let feature_token index =
    let len = String.length text in
    (index = 0 || match text.[index - 1] with ' ' | '\t' | '[' | '{' | ',' -> true | _ -> false)
    &&
    if index + 1 >= len then true
    else if not (yaml_name_char text.[index + 1]) then false
    else
      let rec name_end i =
        if i < len && yaml_name_char text.[i] then name_end (i + 1) else i
      in
      match name_end (index + 1) with
      | stop when stop = len -> true
      | stop -> (
          match text.[stop] with
          | ' ' | '\t' | ',' | ']' | '}' -> true
          | _ -> false)
  in
  let rec loop index quote =
    if index >= String.length text then Ok ()
    else
      match quote with
      | Some q when Char.equal text.[index] q -> loop (index + 1) None
      | Some _ when text.[index] = '\\' && index + 1 < String.length text ->
          loop (index + 2) quote
      | Some _ -> loop (index + 1) quote
      | None when text.[index] = '\'' || text.[index] = '"' ->
          loop (index + 1) (Some text.[index])
      | None -> (
          match text.[index] with
          | '&' when feature_token index ->
              error ~start_offset raw "frontmatter anchors are not supported"
          | '*' when feature_token index ->
              error ~start_offset raw "frontmatter aliases are not supported"
          | '!' when feature_token index ->
              error ~start_offset raw "frontmatter tags are not supported"
          | '|' | '>' when index = 0 ->
              error ~start_offset raw "frontmatter block scalars are not supported"
          | _ -> loop (index + 1) None)
	  in
	  loop 0 None

let hex_value = function
  | '0' .. '9' as ch -> Some (Char.code ch - Char.code '0')
  | 'a' .. 'f' as ch -> Some (10 + Char.code ch - Char.code 'a')
  | 'A' .. 'F' as ch -> Some (10 + Char.code ch - Char.code 'A')
  | _ -> None

let decode_hex text index count =
  let rec loop acc offset =
    if offset = count then Some acc
    else
      match hex_value text.[index + offset] with
      | None -> None
      | Some value -> loop ((acc * 16) + value) (offset + 1)
  in
  if index + count <= String.length text then loop 0 0 else None

let high_surrogate code = code >= 0xD800 && code <= 0xDBFF
let low_surrogate code = code >= 0xDC00 && code <= 0xDFFF

let scalar_error ~start_offset raw message = error ~start_offset raw message

let parse_quoted_scalar ~start_offset raw text =
  let len = String.length text in
  if len < 2 then scalar_error ~start_offset raw "frontmatter quoted scalar is unterminated"
  else
    match text.[0] with
    | '\'' ->
        if text.[len - 1] <> '\'' then
          scalar_error ~start_offset raw "frontmatter single-quoted scalar is unterminated"
        else Ok (unquote text)
    | '"' ->
        if text.[len - 1] <> '"' then
          scalar_error ~start_offset raw "frontmatter double-quoted scalar is unterminated"
        else
          let buffer = Buffer.create (len - 2) in
          let add_code code =
            try
              Uutf.Buffer.add_utf_8 buffer (Uchar.of_int code);
              Ok ()
            with Invalid_argument _ ->
              scalar_error ~start_offset raw "frontmatter unicode escape is invalid"
          in
          let rec loop index =
            if index >= len - 1 then Ok (Buffer.contents buffer)
            else if text.[index] <> '\\' then (
              Buffer.add_char buffer text.[index];
              loop (index + 1))
            else if index + 1 >= len - 1 then
              scalar_error ~start_offset raw "frontmatter double-quoted escape is incomplete"
            else
              match text.[index + 1] with
              | '"' -> Buffer.add_char buffer '"'; loop (index + 2)
              | '\\' -> Buffer.add_char buffer '\\'; loop (index + 2)
              | 'n' -> Buffer.add_char buffer '\n'; loop (index + 2)
              | 'r' -> Buffer.add_char buffer '\r'; loop (index + 2)
              | 't' -> Buffer.add_char buffer '\t'; loop (index + 2)
              | 'b' -> Buffer.add_char buffer (Char.chr 8); loop (index + 2)
              | 'f' -> Buffer.add_char buffer (Char.chr 12); loop (index + 2)
              | 'u' -> (
                  match decode_hex text (index + 2) 4 with
                  | None ->
                      scalar_error ~start_offset raw "frontmatter unicode escape is invalid"
                  | Some high when high_surrogate high -> (
                      if
                        index + 12 <= len - 1
                        && text.[index + 6] = '\\'
                        && text.[index + 7] = 'u'
                      then
                        match decode_hex text (index + 8) 4 with
                        | Some low when low_surrogate low ->
                            let code =
                              0x10000 + (((high - 0xD800) lsl 10) + (low - 0xDC00))
                            in
                            Result.bind (add_code code) (fun () -> loop (index + 12))
                        | _ ->
                            scalar_error ~start_offset raw
                              "frontmatter unicode escape is invalid"
                      else
                        scalar_error ~start_offset raw
                          "frontmatter unicode escape is invalid")
                  | Some low when low_surrogate low ->
                      scalar_error ~start_offset raw "frontmatter unicode escape is invalid"
                  | Some code -> Result.bind (add_code code) (fun () -> loop (index + 6)))
              | 'U' -> (
                  match decode_hex text (index + 2) 8 with
                  | None ->
                      scalar_error ~start_offset raw "frontmatter unicode escape is invalid"
                  | Some code -> Result.bind (add_code code) (fun () -> loop (index + 10)))
	              | other ->
	                  scalar_error ~start_offset raw
	                    (Printf.sprintf
	                       "frontmatter double-quoted escape \\%c is invalid" other)
          in
          loop 1
    | _ -> Ok text

let parse_mapping_key ~start_offset raw key_text =
  if
    String.length key_text > 0
    && (key_text.[0] = '\'' || key_text.[0] = '"')
  then parse_quoted_scalar ~start_offset raw key_text
  else Ok key_text

let quote_starts_scalar text index =
  let rec previous_non_space index =
    if index < 0 then None
    else
      match text.[index] with
      | ' ' | '\t' -> previous_non_space (index - 1)
      | ch -> Some ch
  in
  match previous_non_space (index - 1) with
  | None | Some ('[' | '{' | ',' | ':') -> true
  | Some _ -> false

type structure = {
  commas : int list;
  colons : int list;
  comment : int option;
  balanced : bool;
}

let scan_structure text =
  let len = String.length text in
  let starts_comment index =
    Char.equal text.[index] '#'
    && (index = 0 || match text.[index - 1] with ' ' | '\t' -> true | _ -> false)
  in
  let rec loop depth quote underflow commas colons comment index =
    if index >= len || Option.is_some comment then
      {
        commas = List.rev commas;
        colons = List.rev colons;
        comment;
        balanced = depth = 0 && not underflow;
      }
    else
      let ch = text.[index] in
      match quote with
      | Some quote ->
          if ch = '\\' && index + 1 < len then
            loop depth (Some quote) underflow commas colons comment (index + 2)
          else if ch = quote then
            loop depth None underflow commas colons comment (index + 1)
          else loop depth (Some quote) underflow commas colons comment (index + 1)
      | None ->
          if starts_comment index then
            loop depth None underflow commas colons (Some index) index
          else
            match ch with
            | ('\'' | '"') when quote_starts_scalar text index ->
                loop depth (Some ch) underflow commas colons comment (index + 1)
            | '[' | '{' ->
                loop (depth + 1) None underflow commas colons comment (index + 1)
            | ']' | '}' when depth = 0 ->
                loop depth None true commas colons comment (index + 1)
            | ']' | '}' ->
                loop (depth - 1) None underflow commas colons comment (index + 1)
            | ',' when depth = 0 ->
                loop depth None underflow (index :: commas) colons comment (index + 1)
            | ':' when depth = 0 ->
                loop depth None underflow commas (index :: colons) comment (index + 1)
            | _ ->
                loop depth None underflow commas colons comment (index + 1)
  in
  loop 0 None false [] [] None 0

let split_top_level_commas text =
  let structure = scan_structure text in
  let stop = Option.value structure.comment ~default:(String.length text) in
  let rec split start acc = function
    | comma :: rest when comma < stop ->
        let item = String.sub text start (comma - start) |> trim in
        split (comma + 1) (item :: acc) rest
    | _ ->
        let item = String.sub text start (stop - start) |> trim in
        let items = List.rev (item :: acc) in
        (match items with "" :: (_ :: _ as rest) -> rest | items -> items)
  in
  split 0 [] structure.commas

let find_top_level_colon text =
  match (scan_structure text).colons with index :: _ -> Some index | [] -> None

let find_flow_object_colon text =
  let len = String.length text in
  (scan_structure text).colons
  |> List.find_opt (fun index ->
         index + 1 = len || text.[index + 1] = ' ' || text.[index + 1] = '\t')

let balanced_flow text = (scan_structure text).balanced

let unsafe_flow_key key_text =
  let quoted =
    String.length key_text >= 2
    && ((key_text.[0] = '"' && key_text.[String.length key_text - 1] = '"')
       || (key_text.[0] = '\'' && key_text.[String.length key_text - 1] = '\''))
  in
  (not quoted)
  && String.exists
       (function ' ' | '\t' | ':' | '[' | ']' | '{' | '}' -> true | _ -> false)
       key_text

let needs_quoted_continuation text =
  let len = String.length text in
  len > 0
  && (text.[0] = '"' || text.[0] = '\'')
  && (len = 1 || text.[len - 1] <> text.[0] || (len >= 2 && text.[len - 2] = '\\'))

let starts_flow_collection text =
  String.length text > 0 && (text.[0] = '[' || text.[0] = '{')

let strip_inline_comment text =
  let text = trim text in
  match (scan_structure text).comment with
  | None -> text
  | Some index -> String.sub text 0 index |> trim

let yaml position value : Ast.yaml = { position; value }

let rec parse_scalar ~start_offset ~value_position raw text =
  let text = strip_inline_comment text in
  match reject_yaml_feature ~start_offset raw text with
  | Error _ as error -> error
  | Ok () -> (
  match String.lowercase_ascii text with
  | "" | "null" | "~" -> Ok (yaml value_position Ast.Yaml_null)
		  | "true" -> Ok (yaml value_position (Yaml_bool true))
		  | "false" -> Ok (yaml value_position (Yaml_bool false))
	  | _ when String.length text >= 2 && text.[0] = '[' && text.[String.length text - 1] = ']' ->
	      let inner = String.sub text 1 (String.length text - 2) in
	      let items =
        if trim inner = "" then [] else split_top_level_commas inner
      in
	      parse_list_items ~start_offset ~value_position raw items
	      |> Result.map (fun values -> yaml value_position (Ast.Yaml_list values))
	  | _ when is_number text -> Ok (yaml value_position (Yaml_number text))
	  | _ when looks_like_number text ->
	      error ~start_offset raw "frontmatter number is malformed"
	  | _ when is_iso_date text ->
	      if is_valid_iso_date text then Ok (yaml value_position (Yaml_date text))
	      else Ok (yaml value_position (Yaml_string text))
		  | _ when String.length text > 0 && (text.[0] = '\'' || text.[0] = '"') ->
		      parse_quoted_scalar ~start_offset raw text
		      |> Result.map (fun value -> yaml value_position (Ast.Yaml_string value))
		  | _ -> Ok (yaml value_position (Yaml_string (unquote text))))

and parse_list_items ~start_offset ~value_position raw = function
  | [] -> Ok []
  | item :: _ when trim item = "" ->
      error ~start_offset raw "frontmatter flow list contains an empty item"
  | item :: rest -> (
	        match parse_value ~start_offset ~value_position raw item with
      | Error _ as error -> error
      | Ok value ->
	          parse_list_items ~start_offset ~value_position raw rest
          |> Result.map (fun values -> value :: values))

and parse_flow_object ~start_offset ~value_position raw text =
  let inner = String.sub text 1 (String.length text - 2) in
  let fields = if trim inner = "" then [] else split_top_level_commas inner in
	let rec loop seen acc = function
		  | [] -> Ok (yaml value_position (Ast.Yaml_object (List.rev acc)))
	  | field :: rest -> (
	      match find_flow_object_colon field with
	      | None -> error ~start_offset raw "frontmatter flow object field must contain ':'"
	      | Some index -> (
	          let key_text = String.sub field 0 index |> trim in
	          if key_text = "" then error ~start_offset raw "frontmatter key must not be empty"
	          else
              Result.bind (reject_yaml_feature ~start_offset raw key_text) (fun () ->
                  Result.bind
                    (parse_mapping_key ~start_offset raw key_text)
                    (fun key ->
                      if key = "" || unsafe_flow_key key_text then
                        error ~start_offset raw
                          "frontmatter flow object key is malformed"
                      else if Key_set.mem key seen then
                        error ~start_offset raw
                          (Printf.sprintf
                             "frontmatter mapping key %S is duplicated" key)
                      else
                        let value_text =
                          String.sub field (index + 1)
                            (String.length field - index - 1)
                        in
                        Result.bind
                          (parse_value ~start_offset ~value_position raw value_text)
                          (fun value ->
                            loop (Key_set.add key seen) ((key, value) :: acc)
                              rest)))))
  in
	loop Key_set.empty [] fields

and parse_value ~start_offset ~value_position raw text =
  let text = strip_inline_comment text in
  if String.length text > 0 && (text.[0] = '{' || text.[0] = '[')
     && not (balanced_flow text)
  then error ~start_offset raw "frontmatter flow collection is malformed"
  else if String.length text >= 2 && text.[0] = '{'
     && text.[String.length text - 1] = '}'
	  then parse_flow_object ~start_offset ~value_position raw text
  else if String.length text > 0 && text.[0] = '{' then
    error ~start_offset raw "frontmatter flow object is unterminated"
  else if String.length text > 0 && text.[0] = '['
          && text.[String.length text - 1] <> ']'
  then error ~start_offset raw "frontmatter flow list is unterminated"
	  else parse_scalar ~start_offset ~value_position raw text

type row = {
  indent : int;
  content : string;
  line_start : int;
  line_length : int;
}

let row_of_line ~line_start line =
  let rec count index =
    if index < String.length line && line.[index] = ' '
    then count (index + 1)
    else index
  in
  let indent = count 0 in
  let indent = if indent < String.length line && line.[indent] = '\t' then -1 else indent in
  let content_start = if indent < 0 then 0 else indent in
  let content = String.sub line content_start (String.length line - content_start) |> trim in
  if content = "" || String.starts_with ~prefix:"#" content then None
  else Some { indent; content; line_start; line_length = String.length line }

let error_row ~start_offset row message =
  error_at ~start_offset ~line_start:row.line_start ~line_length:row.line_length
    message

let row_position ~start_offset row =
  Position.unsafe_make
    ~start_offset:(start_offset + row.line_start)
    ~end_offset:(start_offset + row.line_start + row.line_length)

let scalar_position ~start_offset row colon value_text =
  let first = row.line_start + row.indent + colon + 1 in
  let rec skip index =
    if index < row.line_start + row.line_length then
      match row.content.[index - row.line_start - row.indent] with
      | ' ' | '\t' -> skip (index + 1)
      | _ -> index
    else index
  in
  let first = skip first in
  Position.unsafe_make ~start_offset:(start_offset + first)
    ~end_offset:(start_offset + first + String.length value_text)

let collect_value_continuations indent value_text rows =
  let flow = starts_flow_collection value_text && not (balanced_flow value_text) in
  let quoted = needs_quoted_continuation value_text in
  let plain =
    (not flow) && (not quoted)
    &&
    match rows with
    | next :: _ when next.indent > indent ->
        not (String.starts_with ~prefix:"-" next.content)
        && find_flow_object_colon next.content = None
    | _ -> false
  in
  if not (flow || quoted || plain) then (value_text, rows)
  else
    let rec loop acc = function
      | next :: rest when next.indent > indent ->
          loop (acc ^ " " ^ next.content) rest
      | rest -> (acc, rest)
    in
    loop value_text rows

let reject_yaml_feature_row ~start_offset row text =
  match reject_yaml_feature ~start_offset "" text with
  | Ok () -> Ok ()
  | Error error -> error_row ~start_offset row (Parse_error.message error)

let rows_of_raw raw =
  let rec loop offset acc =
    if offset >= String.length raw then List.rev acc
    else
      let next =
        match String.index_from_opt raw offset '\n' with
        | None -> String.length raw
        | Some index -> index + 1
      in
      let line_end = if next > offset && raw.[next - 1] = '\n' then next - 1 else next in
      let line = String.sub raw offset (line_end - offset) in
      let acc =
        match row_of_line ~line_start:offset line with
        | None -> acc
        | Some row -> row :: acc
      in
      loop next acc
  in
  loop 0 []

let rec parse_object ~start_offset raw indent rows =
  parse_object_with_keys ~start_offset raw indent Key_set.empty rows

and parse_object_with_keys ~start_offset raw indent keys rows =
  match rows with
  | row :: _ when row.indent < indent -> Ok ([], rows)
  | row :: _ when row.indent > indent ->
      error_row ~start_offset row "frontmatter indentation is malformed"
  | row :: rest when String.starts_with ~prefix:"-" row.content ->
      Ok ([], rows)
  | row :: rest -> (
      match find_flow_object_colon row.content with
      | None -> error_row ~start_offset row "frontmatter line must contain ':'"
      | Some 0 -> error_row ~start_offset row "frontmatter key must not be empty"
      | Some index ->
          let key_text = String.sub row.content 0 index |> trim in
          let value_text =
            String.sub row.content (index + 1) (String.length row.content - index - 1)
            |> strip_inline_comment
          in
          Result.bind (reject_yaml_feature_row ~start_offset row key_text) (fun () ->
              Result.bind
                (parse_mapping_key ~start_offset:(start_offset + row.line_start) raw
                   key_text)
                (fun key ->
                  if key = "" || unsafe_flow_key key_text then
                    error_row ~start_offset row "frontmatter key is malformed"
                  else if Key_set.mem key keys then
                    error_row ~start_offset row
                      (Printf.sprintf
                         "frontmatter mapping key %S is duplicated" key)
                  else
                    Result.bind
                      (reject_yaml_feature_row ~start_offset row value_text)
                      (fun () ->
                        let parse_nested rest =
                          match rest with
                          | next :: _ when next.indent > indent ->
                              if String.starts_with ~prefix:"-" next.content then
                                parse_list ~start_offset raw next.indent rest
                              else
                                parse_object ~start_offset raw next.indent rest
                                |> Result.map (fun (fields, rest) ->
                                       ( yaml (row_position ~start_offset row)
                                           (Ast.Yaml_object fields),
                                         rest ))
                          | _ ->
                              Ok
                                ( yaml (row_position ~start_offset row) Ast.Yaml_null,
                                  rest )
                        in
                        let value_result =
                          if value_text = "" then parse_nested rest
                          else
                            let value_text, rest =
                              collect_value_continuations indent value_text rest
                            in
                            parse_value ~start_offset
                              ~value_position:
                                (scalar_position ~start_offset row index value_text)
                              raw value_text
                            |> Result.map (fun value -> (value, rest))
                        in
                        Result.bind value_result (fun (value, rest) ->
                            parse_object_with_keys ~start_offset raw indent
                              (Key_set.add key keys) rest
                            |> Result.map (fun (fields, rest) ->
                                   ((key, value) :: fields, rest)))))))

  | [] -> Ok ([], [])

and parse_list ~start_offset raw indent rows =
  match rows with
	  | row :: _ when row.indent < indent ->
	      Ok (yaml (row_position ~start_offset row) (Ast.Yaml_list []), rows)
  | row :: _ when row.indent > indent ->
      error_row ~start_offset row "frontmatter indentation is malformed"
  | row :: rest when String.starts_with ~prefix:"-" row.content ->
      let item_text =
        String.sub row.content 1 (String.length row.content - 1)
        |> strip_inline_comment
      in
      let item_result =
        match reject_yaml_feature_row ~start_offset row item_text with
        | Error _ as error -> error
        | Ok () ->
            if item_text = "" then
              match rest with
              | next :: _ when next.indent > indent ->
                  if String.starts_with ~prefix:"-" next.content then
                    parse_list ~start_offset raw next.indent rest
                  else
                    parse_object ~start_offset raw next.indent rest
	                    |> Result.map (fun (fields, rest) ->
                           (yaml (row_position ~start_offset row) (Ast.Yaml_object fields), rest))
	              | _ -> Ok (yaml (row_position ~start_offset row) Ast.Yaml_null, rest)
            else
              match find_top_level_colon item_text with
              | Some index
                when index > 0
                     && (index + 1 = String.length item_text
                        || item_text.[index + 1] = ' '
                        || item_text.[index + 1] = '\t') ->
                  let key_text = String.sub item_text 0 index |> trim in
                  let value_text =
                    String.sub item_text (index + 1)
                      (String.length item_text - index - 1)
                    |> strip_inline_comment
                  in
                  Result.bind
                    (reject_yaml_feature_row ~start_offset row key_text)
                    (fun () ->
                      Result.bind
                        (parse_mapping_key
                           ~start_offset:(start_offset + row.line_start) raw
                           key_text)
                        (fun key ->
                          if key = "" || unsafe_flow_key key_text then
                            error_row ~start_offset row
                              "frontmatter list mapping key is malformed"
                          else
                            let parse_empty_value rest =
                              match rest with
                              | next :: _ when next.indent > indent ->
                                  if String.starts_with ~prefix:"-" next.content then
                                    parse_list ~start_offset raw next.indent rest
                                  else
                                    parse_object ~start_offset raw next.indent rest
                                    |> Result.map (fun (fields, rest) ->
                                           ( yaml (row_position ~start_offset row)
                                               (Ast.Yaml_object fields),
                                             rest ))
                              | _ ->
                                  Ok
                                    ( yaml (row_position ~start_offset row)
                                        Ast.Yaml_null,
                                      rest )
                            in
                            let value_result =
                              if value_text = "" then parse_empty_value rest
                              else
                                parse_value ~start_offset
                                  ~value_position:(row_position ~start_offset row)
                                  raw value_text
                                |> Result.map (fun value -> (value, rest))
                            in
                            Result.bind value_result (fun (value, rest) ->
                                match rest with
                                | next :: _ when next.indent > indent ->
                                    parse_object_with_keys ~start_offset raw
                                      next.indent (Key_set.singleton key) rest
                                    |> Result.map (fun (fields, rest) ->
                                           ( yaml (row_position ~start_offset row)
                                               (Ast.Yaml_object
                                                  ((key, value) :: fields)),
                                             rest ))
                                | _ ->
                                    Ok
                                      ( yaml (row_position ~start_offset row)
                                          (Ast.Yaml_object [ (key, value) ]),
                                        rest ))))

	              | _ ->
	                  parse_value ~start_offset
	                    ~value_position:(row_position ~start_offset row)
	                    raw item_text
                  |> Result.map (fun value -> (value, rest))
      in
      (match item_result with
      | Error _ as error -> error
      | Ok (item, rest) -> (
          match parse_list ~start_offset raw indent rest with
          | Error _ as error -> error
	          | Ok (({ Ast.value = Ast.Yaml_list items; _ } as list), rest) ->
	              Ok ({ list with value = Ast.Yaml_list (item :: items) }, rest)
	          | Ok (_, rest) ->
	              Ok (yaml (row_position ~start_offset row) (Ast.Yaml_list [ item ]), rest)))
	  | _ ->
	      let position =
	        match rows with
	        | row :: _ -> row_position ~start_offset row
	        | [] -> position ~start_offset ""
	      in
	      Ok (yaml position (Ast.Yaml_list []), rows)

let parse_lines ~start_offset raw =
  let rows = rows_of_raw raw in
  match parse_object ~start_offset raw 0 rows with
  | Error _ as error -> error
  | Ok (fields, []) -> Ok fields
  | Ok (_fields, row :: _) ->
      error_row ~start_offset row "frontmatter indentation is malformed"

let parse ~source:_ ~start_offset ~raw =
  match parse_lines ~start_offset raw with
  | Error _ as error -> error
  | Ok fields -> Ok { Ast.position = position ~start_offset raw; raw; fields }
