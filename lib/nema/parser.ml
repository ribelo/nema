type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let block ?block_id position value : Ast.block = { Ast.position; block_id; value }
let inline position value : Ast.inline = { Ast.position; value }
let line_text_without_newline = Parser_line.text_without_newline
let lines = Parser_line.split
let is_blank = Parser_line.is_blank

let parse_inlines = Parser_inline.parse
let extract_trailing_block_id = Parser_inline.extract_trailing_block_id

let atx_heading line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec indent i = if i < len && text.[i] = ' ' then indent (i + 1) else i in
  let indent = indent 0 in
  if indent > 3 then None
  else
    let rec hashes i = if i < len && text.[i] = '#' then hashes (i + 1) else i in
    let stop = hashes indent in
    let level = stop - indent in
    if level < 1 || level > 6 then None
    else if stop < len && text.[stop] <> ' ' && text.[stop] <> '\t' then None
    else
      let content_start =
        let rec skip i =
          if i < len && (text.[i] = ' ' || text.[i] = '\t') then skip (i + 1) else i
        in
        skip stop
      in
      let raw_content = String.sub text content_start (len - content_start) in
      let rec strip_closing_hashes text =
        let trimmed = String.trim text in
        let len = String.length trimmed in
        let rec hashes i =
          if i >= 0 && trimmed.[i] = '#' then hashes (i - 1) else i
        in
        let before_hashes = hashes (len - 1) in
        if before_hashes < 0 && len > 0 then ""
        else if before_hashes >= 0 && before_hashes + 1 < len
           && (trimmed.[before_hashes] = ' ' || trimmed.[before_hashes] = '\t')
        then String.sub trimmed 0 before_hashes |> String.trim
        else trimmed
      in
      let content = strip_closing_hashes raw_content in
      Some (level, content_start, content)

let is_thematic line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec indent index =
    if index < len && index < 3 && text.[index] = ' ' then indent (index + 1)
    else index
  in
  let start = indent 0 in
  let rec rtrim index =
    if index >= start && (text.[index] = ' ' || text.[index] = '\t') then
      rtrim (index - 1)
    else index
  in
  let stop = rtrim (len - 1) in
  start <= stop
  &&
  let ch = text.[start] in
  (ch = '-' || ch = '*' || ch = '_')
  &&
  let marker_count =
    let rec loop count index =
      if index > stop then Some count
      else
        let c = text.[index] in
        if c = ch then loop (count + 1) (index + 1)
        else if c = ' ' || c = '\t' then loop count (index + 1)
        else None
    in
    loop 0 start
  in
  (* CommonMark requires at least three matching marker characters; "- -" has
     only two and is a list item, not a thematic break. *)
  match marker_count with Some count -> count >= 3 | None -> false

let setext_marker line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec indent index =
    if index < len && index < 3 && text.[index] = ' ' then indent (index + 1)
    else index
  in
  let start = indent 0 in
  if start >= len then None
  else
    let ch = text.[start] in
    if ch <> '=' && ch <> '-' then None
    else
      let rec markers index =
        if index < len && text.[index] = ch then markers (index + 1) else index
      in
      let stop = markers start in
      if stop = start then None
      else
        let rec trailing index =
          if index >= len then true
          else
            match text.[index] with
            | ' ' | '\t' -> trailing (index + 1)
            | _ -> false
        in
        if trailing stop then Some (if ch = '=' then 1 else 2) else None

let math_fence_length text =
  let raw = line_text_without_newline text |> String.trim in
  let len = String.length raw in
  if len >= 2 && String.for_all (Char.equal '$') raw then Some len
  else None

let fence_marker_detail text =
  let raw = line_text_without_newline text in
  let len = String.length raw in
  let rec count_indent index =
    if index < len && raw.[index] = ' ' then count_indent (index + 1) else index
  in
  let indent = count_indent 0 in
  if indent <= 3 && len - indent >= 3 then
    let text = String.sub raw indent (len - indent) in
    let ch = text.[0] in
    if ch = '`' || ch = '~' then
      let rec finish index =
        if index < String.length text && Char.equal text.[index] ch then
          finish (index + 1)
        else index
      in
      let stop = finish 0 in
      if stop >= 3 then
        let info = String.sub text stop (String.length text - stop) |> String.trim in
        if ch = '`' && String.contains info '`' then None
        else Some (indent, String.sub text 0 stop, info)
      else None
    else None
  else None

let fence_marker text =
  match fence_marker_detail text with
  | Some (_, fence, info) -> Some (fence, info)
  | None -> None

let code_kind info contents =
  let info = Option.value ~default:"" info |> String.lowercase_ascii in
  let lower_contents = String.lowercase_ascii contents in
  if String.starts_with ~prefix:"mermaid" info then Ast.Mermaid
  else if String.starts_with ~prefix:"math" info then Math
  else if
    String_util.contains_substring ~needle:"excalidraw" info
    || String_util.contains_substring ~needle:"excalidraw" lower_contents
  then Excalidraw
  else Generic

let strip_quote text =
  let text = line_text_without_newline text in
  let len = String.length text in
  let rec indent index =
    if index < len && index < 3 && text.[index] = ' ' then indent (index + 1)
    else index
  in
  let start = indent 0 in
  if start < len && text.[start] = '>' then
    let content_start =
      if start + 1 < len && (text.[start + 1] = ' ' || text.[start + 1] = '\t') then
        start + 2
      else start + 1
    in
    String.sub text content_start (len - content_start)
  else text

let quoted_line line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec indent index =
    if index < len && index < 3 && text.[index] = ' ' then indent (index + 1)
    else index
  in
  let start = indent 0 in
  if start < len && text.[start] = '>' then
    let content_start =
      if start + 1 < len && (text.[start + 1] = ' ' || text.[start + 1] = '\t') then
        start + 2
      else start + 1
    in
    Some
      {
        text = String.sub line.text content_start (String.length line.text - content_start);
        start_offset = line.start_offset + content_start;
        end_offset = line.end_offset;
      }
  else None

type html_block_end =
  | Html_until of string
  | Html_line_start_until of string
  | Html_blank

let html_tag_name text =
  let text = String.trim text in
  let len = String.length text in
  if len < 3 || text.[0] <> '<' then None
  else
    let start = if text.[1] = '/' then 2 else 1 in
    if start >= len then None
    else
      match text.[start] with
      | 'A' .. 'Z' | 'a' .. 'z' ->
          let rec name_end i =
            if i < len then
              match text.[i] with
              | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> name_end (i + 1)
              | _ -> i
            else i
          in
          let stop = name_end (start + 1) in
          if stop >= len then None
          else (
            match text.[stop] with
            | ' ' | '\t' | '>' | '/' -> Some (String.sub text start (stop - start))
            | _ -> None)
      | _ -> None

let html_standalone_tag_name text =
  let text = String.trim text in
  let len = String.length text in
  let rec close index quote =
    if index >= len then None
    else
      match quote with
      | Some q -> close (index + 1) (if text.[index] = q then None else quote)
      | None -> (
          match text.[index] with
          | '"' | '\'' -> close (index + 1) (Some text.[index])
          | '>' -> Some index
          | _ -> close (index + 1) None)
  in
  match html_tag_name text with
  | None -> None
  | Some tag -> (
      match close 1 None with
      | Some stop
        when String.for_all
               (function ' ' | '\t' -> true | _ -> false)
               (String.sub text (stop + 1) (len - stop - 1)) ->
          Some tag
      | _ -> None)

let html_named_block_tags =
  [
    "address"; "article"; "aside"; "base"; "basefont"; "blockquote"; "body";
    "caption"; "center"; "col"; "colgroup"; "dd"; "details"; "dialog"; "dir";
    "div"; "dl"; "dt"; "fieldset"; "figcaption"; "figure"; "footer"; "form";
    "frame"; "frameset"; "h1"; "h2"; "h3"; "h4"; "h5"; "h6"; "head";
    "header"; "hr"; "html"; "iframe"; "legend"; "li"; "link"; "main"; "menu";
    "menuitem"; "nav"; "noframes"; "ol"; "optgroup"; "option"; "p"; "param";
    "search"; "section"; "summary"; "table"; "tbody"; "td"; "tfoot"; "th";
    "thead"; "title"; "tr"; "track"; "ul";
  ]

let html_block_closer opening =
  let opening = String.trim opening |> String.lowercase_ascii in
  if String.starts_with ~prefix:"<!--" opening then Some (Html_until "-->")
  else if String.starts_with ~prefix:"<?" opening then Some (Html_until "?>")
  else if String.starts_with ~prefix:"<![cdata[" opening then Some (Html_until "]]>")
  else if String.starts_with ~prefix:"<!" opening then Some (Html_until ">")
  else
    match html_tag_name opening with
    | Some ("script" | "pre" | "style" as tag) ->
        Some (Html_line_start_until ("</" ^ tag ^ ">"))
    | Some tag when List.mem tag html_named_block_tags -> Some Html_blank
    | Some _ -> (
        match html_standalone_tag_name opening with
        | Some _ -> Some Html_blank
        | None -> None)
    | None -> None

let is_html_block_start text = html_block_closer text <> None

let is_html_block_start_line line =
  let text = line_text_without_newline line.text in
  String.starts_with ~prefix:"<" (String.trim text) && is_html_block_start text

let footnote_definition_prefix text =
  let len = String.length text in
  let rec skip_spaces i =
    if i < len && i < 3 && (text.[i] = ' ' || text.[i] = '\t') then
      skip_spaces (i + 1)
    else i
  in
  let start = skip_spaces 0 in
  if start + 2 < len && text.[start] = '[' && text.[start + 1] = '^' then
    Some start
  else None

let is_footnote_definition_line line =
  let text = line_text_without_newline line.text in
  match footnote_definition_prefix text with
  | None -> false
  | Some start ->
      let len = String.length text in
      start + 2 < len
      &&
      match Parser_reference.find_unescaped text (start + 2) ']' with
      | Some close ->
          close > start + 2 && close + 1 < len && text.[close + 1] = ':'
      | None -> false

let fence_closes ~opening closing =
  String.length closing >= String.length opening
  && String.length closing > 0
  && String.for_all (Char.equal opening.[0]) closing

type list_marker_kind = Bullet of char | Ordered of char

type list_marker_info = {
  list_indent : int;
  list_marker_text : string;
  list_content_start : int;
  list_kind : list_marker_kind;
  list_number : int option;
}

let list_marker text =
  let text = line_text_without_newline text in
  let rec leading_spaces index =
    if index < String.length text && text.[index] = ' ' then leading_spaces (index + 1)
    else index
  in
  let indent = leading_spaces 0 in
  if String.length text >= indent + 2 then
    let marker = text.[indent] in
    if
      (marker = '-' || marker = '*' || marker = '+')
      && (text.[indent + 1] = ' ' || text.[indent + 1] = '\t')
    then
      Some
        {
          list_indent = indent;
          list_marker_text = String.make 1 marker;
          list_content_start = indent + 2;
          list_kind = Bullet marker;
          list_number = None;
        }
    else
      let rec digits index =
        if index < String.length text then
          match text.[index] with
          | '0' .. '9' -> digits (index + 1)
          | _ -> index
        else index
      in
      let stop = digits indent in
      if stop > indent && stop - indent <= 9 && stop + 1 < String.length text
         && (text.[stop] = '.' || text.[stop] = ')')
         && (text.[stop + 1] = ' ' || text.[stop + 1] = '\t')
      then
        let marker_text = String.sub text indent (stop - indent + 1) in
        Some
          {
            list_indent = indent;
            list_marker_text = marker_text;
            list_content_start = stop + 2;
            list_kind = Ordered text.[stop];
            list_number =
              Some (int_of_string (String.sub text indent (stop - indent)));
          }
      else None
  else None

let same_list_marker left right =
  match (left, right) with
  | Bullet a, Bullet b -> Char.equal a b
  | Ordered a, Ordered b -> Char.equal a b
  | (Bullet _ | Ordered _), _ -> false

let list_marker_can_interrupt_paragraph marker =
  match (marker.list_kind, marker.list_number) with
  | Ordered _, Some number -> number = 1
  | _ -> true

let indented_code_line line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec loop index column =
    if index >= len then None
    else
      match text.[index] with
      | ' ' ->
          let column = column + 1 in
          if column >= 4 then Some (String.sub text (index + 1) (len - index - 1))
          else loop (index + 1) column
      | '\t' ->
          let column = column + (4 - (column mod 4)) in
          if column >= 4 then Some (String.sub text (index + 1) (len - index - 1))
          else loop (index + 1) column
      | _ -> None
  in
  loop 0 0

let setext_heading_candidate line =
  (not (is_blank line))
  && atx_heading line = None
  && (not (is_thematic line))
  && indented_code_line line = None
  && fence_marker line.text = None
  && list_marker line.text = None
  && (not (String.starts_with ~prefix:">" (String.trim (line_text_without_newline line.text))))
  && (not (String.starts_with ~prefix:"<" (String.trim (line_text_without_newline line.text))))

let leading_spaces text =
  let text = line_text_without_newline text in
  let rec loop index =
    if index < String.length text && text.[index] = ' ' then loop (index + 1)
    else index
  in
  loop 0

let task_prefix text =
  if String.length text >= 3 && text.[0] = '[' && text.[2] = ']'
     && (String.length text = 3 || text.[3] = ' ' || text.[3] = '\t')
  then
    let content_start = if String.length text = 3 then 3 else 4 in
    match text.[1] with
    | ' ' -> (Some false, String.sub text content_start (String.length text - content_start), content_start)
    | 'x' | 'X' ->
        (Some true, String.sub text content_start (String.length text - content_start), content_start)
    | _ -> (None, text, 0)
  else (None, text, 0)

let reference_definition = Parser_reference.definition
let collect_references = Parser_reference.collect

let rec parse_blocks ~references acc = function
  | [] -> List.rev acc
  | line :: rest when is_blank line -> parse_blocks ~references acc rest
  | line :: rest when reference_definition line <> None ->
      (* Skip the reference definition line and also skip the title continuation
         if it's on the next line. *)
      let rest' =
        match rest with
        | next :: rest' when Parser_reference.is_title_continuation_line next ->
            rest'
        | _ -> rest
      in
      parse_blocks ~references acc rest'
  | line :: marker :: rest
    when setext_heading_candidate line && setext_marker marker <> None ->
      (match setext_marker marker with
      | None -> parse_non_heading ~references acc line (marker :: rest)
      | Some level ->
          let text = line_text_without_newline line.text |> String.trim in
          let content, block_id =
            parse_inlines ~references ~base:line.start_offset text
            |> extract_trailing_block_id
          in
          let value = Ast.Heading { level; content } in
          parse_blocks ~references
            (block ?block_id (pos line.start_offset marker.end_offset) value :: acc)
            rest)
  | line :: rest -> (
      match atx_heading line with
      | Some (level, content_start, content) ->
          let content, block_id =
            parse_inlines ~references ~base:(line.start_offset + content_start) content
            |> extract_trailing_block_id
          in
          let value =
            Ast.Heading
              { level; content }
          in
          parse_blocks ~references (block ?block_id (pos line.start_offset line.end_offset) value :: acc) rest
      | None when is_thematic line ->
          parse_blocks ~references (block (pos line.start_offset line.end_offset) Ast.Thematic_break :: acc) rest
      | None -> parse_non_heading ~references acc line rest)

and parse_non_heading ~references acc line rest =
  let text = line_text_without_newline line.text in
  match fence_marker_detail line.text with
  | Some (opening_indent, fence, info_text) ->
      let rec collect contents = function
        | [] ->
            let end_offset =
              match contents with last :: _ -> last.end_offset | [] -> line.end_offset
            in
            (List.rev contents, [], end_offset)
        | next :: rest -> (
            match fence_marker next.text with
            | Some (closing, trailing) when trailing = "" && fence_closes ~opening:fence closing ->
                (List.rev contents, rest, next.end_offset)
            | _ -> collect (next :: contents) rest)
      in
      let content_lines, rest, end_offset = collect [] rest in
      let strip_content_line line =
        let text = line_text_without_newline line.text in
        let len = String.length text in
        let rec strip index remaining =
          if remaining > 0 && index < len && text.[index] = ' ' then
            strip (index + 1) (remaining - 1)
          else index
        in
        let start = strip 0 opening_indent in
        let newline =
          if String.ends_with ~suffix:"\r\n" line.text || String.ends_with ~suffix:"\n" line.text
          then "\n"
          else ""
        in
        String.sub text start (len - start) ^ newline
      in
      let contents = String.concat "" (List.map strip_content_line content_lines) in
      let info = if info_text = "" then None else Some info_text in
      let value = Ast.Code_block { fence; info; contents; kind = code_kind info contents } in
      parse_blocks ~references (block (pos line.start_offset end_offset) value :: acc) rest
  | None when indented_code_line line <> None -> parse_indented_code ~references acc line rest
  | None when math_fence_length text <> None ->
      let opening_fence_len = Option.get (math_fence_length text) in
      let rec collect contents = function
        | [] ->
            let end_offset =
              match contents with last :: _ -> last.end_offset | [] -> line.end_offset
            in
            (List.rev contents, [], end_offset)
        | next :: rest ->
            match math_fence_length next.text with
            | Some closing_len when closing_len >= opening_fence_len ->
                (List.rev contents, rest, next.end_offset)
            | _ -> collect (next :: contents) rest
      in
      let content_lines, rest, end_offset = collect [] rest in
      let contents = String.concat "" (List.map (fun line -> line.text) content_lines) in
      parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Math_block contents) :: acc) rest
  | None when String.starts_with ~prefix:"> [!" (String.trim text) ->
      parse_callout ~references acc line rest
  | None when String.starts_with ~prefix:">" (String.trim text) ->
      parse_block_quote ~references acc line rest
  | None when String.starts_with ~prefix:"<" (String.trim text) && is_html_block_start text ->
      parse_html_block ~references acc line rest
  | None when footnote_definition_prefix text <> None ->
      parse_footnote_or_paragraph ~references acc line rest
  | None -> (
      match list_marker line.text with
      | Some _ -> parse_list ~references acc line rest
      | None -> parse_paragraph ~references acc line rest)

and collect_quoted first rest =
  let quote_content_line line =
    match quoted_line line with Some line -> line | None -> line
  in
  let quote_marker line = quoted_line line <> None in
  let lazy_continuation line =
    let text = line_text_without_newline line.text in
    (not (is_blank line))
    && atx_heading line = None
    && not (is_thematic line)
    && setext_marker line = None
    && fence_marker line.text = None
    && math_fence_length line.text = None
    && reference_definition line = None
    && not (is_footnote_definition_line line)
    && not (is_html_block_start_line line)
    && list_marker line.text = None
    && not (String.starts_with ~prefix:">" (String.trim text))
  in
  let toggles_math line = math_fence_length (quote_content_line line).text <> None in
  let toggle_math open_math line = if toggles_math line then not open_math else open_math in
  let rec collect open_math quoted = function
    | next :: rest when quote_marker next ->
        collect (toggle_math open_math next) (next :: quoted) rest
    | blank :: ((next :: _) as rest) when is_blank blank && quote_marker next ->
        collect open_math (blank :: quoted) rest
    | next :: rest when open_math && not (is_blank next) ->
        collect (toggle_math open_math next) (next :: quoted) rest
    | next :: rest when lazy_continuation next ->
        collect (toggle_math open_math next) (next :: quoted) rest
    | rest -> (List.rev quoted, rest)
  in
  collect (toggle_math false first) [ first ] rest

and quote_content_line line =
  match quoted_line line with Some line -> Some line | None -> Some line

and lift_trailing_block_id blocks =
  match List.rev blocks with
  | ({ Ast.block_id = Some id; _ } as last) :: rest ->
      (List.rev ({ last with Ast.block_id = None } :: rest), Some id)
  | _ -> (blocks, None)

and parse_callout ~references acc line rest =
  let quoted, rest = collect_quoted line rest in
  match quoted_line line with
  | None -> parse_block_quote ~references acc line rest
  | Some first_line -> (
      let first = line_text_without_newline first_line.text in
      match String.index_opt first ']' with
      | None -> parse_block_quote ~references acc line rest
      | Some close ->
          let kind =
            if close > 2 then String.sub first 2 (close - 2) |> String.trim else ""
          in
          if kind = "" then parse_block_quote ~references acc line rest
          else
          let marker_end =
            if close + 1 < String.length first
               && (first.[close + 1] = '+' || first.[close + 1] = '-')
            then close + 2
            else close + 1
          in
          let title_start =
            let rec skip index =
              if index < String.length first
                 && (first.[index] = ' ' || first.[index] = '\t')
              then skip (index + 1)
              else index
            in
            skip marker_end
          in
          let title =
            if title_start < String.length first then
              String.sub first title_start (String.length first - title_start)
            else ""
          in
          let contents =
            match quoted with
            | _first :: rest -> List.filter_map quote_content_line rest |> parse_blocks ~references []
            | [] -> []
          in
          let end_offset =
            match List.rev quoted with last :: _ -> last.end_offset | [] -> line.end_offset
          in
          let title, block_id =
            parse_inlines ~references
              ~base:(first_line.start_offset + title_start)
              title
            |> extract_trailing_block_id
          in
          let value =
            Ast.Callout
              {
                kind;
                title;
                contents;
              }
          in
          parse_blocks ~references
            (block ?block_id (pos line.start_offset end_offset) value :: acc)
            rest)

and parse_block_quote ~references acc line rest =
  let quoted, rest = collect_quoted line rest in
  let contents, block_id =
    quoted
    |> List.filter_map quote_content_line
    |> parse_blocks ~references []
    |> lift_trailing_block_id
  in
  let end_offset =
    match List.rev quoted with last :: _ -> last.end_offset | [] -> line.end_offset
  in
  parse_blocks ~references
    (block ?block_id (pos line.start_offset end_offset) (Ast.Block_quote contents) :: acc)
    rest

and parse_html_block ~references acc line rest =
  let first_text = line_text_without_newline line.text in
  let rec collect_until_contains closer lines = function
    | [] -> (List.rev lines, [])
    | next :: tail ->
        let text = line_text_without_newline next.text |> String.lowercase_ascii in
        let lines = next :: lines in
        if String_util.contains_substring ~needle:closer text then (List.rev lines, tail)
        else collect_until_contains closer lines tail
  in
  let rec collect_until_line_start closer lines = function
    | [] -> (List.rev lines, [])
    | next :: tail ->
        let text = line_text_without_newline next.text |> String.trim |> String.lowercase_ascii in
        let lines = next :: lines in
        if String.starts_with ~prefix:closer text then (List.rev lines, tail)
        else collect_until_line_start closer lines tail
  in
  let rec collect_until_blank lines = function
    | next :: tail when not (is_blank next) -> collect_until_blank (next :: lines) tail
    | rest -> (List.rev lines, rest)
  in
  let contains closer text =
    String_util.contains_substring ~needle:closer (String.lowercase_ascii text)
  in
  let html_lines, rest =
    match html_block_closer first_text with
    | Some (Html_until closer) when contains closer first_text -> ([ line ], rest)
    | Some (Html_until closer) -> collect_until_contains closer [ line ] rest
    | Some (Html_line_start_until closer)
      when String.starts_with ~prefix:closer
             (String.trim first_text |> String.lowercase_ascii) ->
        ([ line ], rest)
    | Some (Html_line_start_until closer) -> collect_until_line_start closer [ line ] rest
    | Some Html_blank | None -> collect_until_blank [ line ] rest
  in
  let contents =
    html_lines
    |> List.map (fun line -> line_text_without_newline line.text)
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev html_lines with last :: _ -> last.end_offset | [] -> line.start_offset
  in
  parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Html_block contents) :: acc) rest

and parse_footnote_or_paragraph ~references acc line rest =
  let text = line_text_without_newline line.text in
  match footnote_definition_prefix text with
  | None -> parse_paragraph ~references acc line rest
  | Some start -> (
      let text = String.sub text start (String.length text - start) in
      match Parser_reference.find_unescaped text 2 ']' with
      | Some close when close > 2 && close + 1 < String.length text && text.[close + 1] = ':' ->
          let label =
            String.sub text 2 (close - 2) |> Parser_reference.normalize_label
          in
          let content_start = close + 2 in
          let first_content_raw =
            String.sub text content_start (String.length text - content_start)
          in
          let first_content = String.trim first_content_raw in
          let rec leading_spaces_count s i =
            if i < String.length s && (s.[i] = ' ' || s.[i] = '\t') then
              leading_spaces_count s (i + 1)
            else i
          in
          let inline_base =
            line.start_offset + start + content_start
            + leading_spaces_count first_content_raw 0
          in
          let continuation_text line =
            match indented_code_line line with
            | Some text -> Some text
            | None ->
                if is_blank line then None
                else
                  let text = line_text_without_newline line.text in
                  if atx_heading line <> None || is_thematic line
                     || fence_marker line.text <> None
                     || math_fence_length line.text <> None
                     || list_marker line.text <> None
                     || footnote_definition_prefix text <> None
                     || is_html_block_start_line line
                  then None
                  else Some (String.trim text)
          in
          let rec has_following_indented_continuation = function
            | [] -> false
            | next :: tail when is_blank next -> has_following_indented_continuation tail
            | next :: _ -> indented_code_line next <> None
          in
          let rec collect lines = function
            | next :: tail when is_blank next && has_following_indented_continuation tail ->
                collect lines tail
            | next :: tail -> (
                match continuation_text next with
                | Some text -> collect ((next, text) :: lines) tail
                | None -> (List.rev lines, next :: tail))
            | [] -> (List.rev lines, [])
          in
          let continuation_lines, rest = collect [] rest in
          let continuation = List.map snd continuation_lines in
          let content_parts =
            if first_content = "" then continuation else first_content :: continuation
          in
          let content = String.concat "\n" content_parts in
          let end_offset =
            match List.rev continuation_lines with
            | [] -> line.end_offset
            | (last, _) :: _ -> last.end_offset
          in
          let content, block_id =
            parse_inlines ~references ~base:inline_base content
            |> extract_trailing_block_id
          in
          let value = Ast.Footnote_def { label; content } in
          parse_blocks ~references
            (block ?block_id (pos line.start_offset end_offset) value :: acc) rest
      | _ -> parse_paragraph ~references acc line rest)

and parse_indented_code ~references acc line rest =
  let rec has_following_indented_code = function
    | [] -> false
    | next :: tail when is_blank next -> has_following_indented_code tail
    | next :: _ -> indented_code_line next <> None
  in
  let rec collect lines = function
    | next :: tail when indented_code_line next <> None -> collect (next :: lines) tail
    | next :: tail when is_blank next && has_following_indented_code tail ->
        collect (next :: lines) tail
    | rest -> (List.rev lines, rest)
  in
  let code_lines, rest = collect [ line ] rest in
  let contents =
    code_lines
    |> List.map (fun line ->
           match indented_code_line line with
           | Some text -> text
           | None -> "")
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev code_lines with last :: _ -> last.end_offset | [] -> line.end_offset
  in
  parse_blocks ~references
    (block (pos line.start_offset end_offset) (Ast.Indented_code_block contents) :: acc)
    rest

and parse_list ~references acc line rest =
  let rec item_end (item : Ast.list_item) =
    let end_offsets =
      Position.end_offset item.position
      :: List.map item_end item.Ast.children
      @ List.map (fun (block : Ast.block) -> Position.end_offset block.position) item.blocks
    in
    List.fold_left max 0 end_offsets
  in
  let continuation_indent item_indent marker = item_indent + String.length marker + 1 in
  let strip_list_continuation content_indent line =
    let line_indent = leading_spaces line.text in
    let strip = min content_indent line_indent in
    {
      line with
      text = String.sub line.text strip (String.length line.text - strip);
      start_offset = line.start_offset + strip;
    }
  in
  let block_continuation content_indent line =
    let stripped = strip_list_continuation content_indent line in
    let text = line_text_without_newline stripped.text in
    let line_indent = leading_spaces line.text in
    String.starts_with ~prefix:">" (String.trim text)
    || fence_marker text <> None
    || math_fence_length text <> None
    || footnote_definition_prefix text <> None
    || is_thematic stripped
    || atx_heading stripped <> None
    || line_indent >= content_indent + 4
  in
  let lazy_continuation line =
    let text = line_text_without_newline line.text in
    atx_heading line = None
    && not (is_thematic line)
    && fence_marker line.text = None
    && math_fence_length line.text = None
    && footnote_definition_prefix text = None
    && not (is_html_block_start_line line)
    && not (String.starts_with ~prefix:">" (String.trim text))
  in
  let collect_block_continuation item_indent content_indent first rest =
    let rec collect acc = function
      | next :: tail -> (
          match list_marker next.text with
          | Some marker when marker.list_indent <= item_indent ->
              (List.rev acc, next :: tail)
          | _ when is_blank next || leading_spaces next.text > item_indent ->
              collect (strip_list_continuation content_indent next :: acc) tail
          | _ -> (List.rev acc, next :: tail))
      | [] -> (List.rev acc, [])
    in
    let lines, rest = collect [ strip_list_continuation content_indent first ] rest in
    (parse_blocks ~references [] lines, rest)
  in
  let append_continuation parent line continuation_start =
    let line_text = line_text_without_newline line.text in
    let text =
      String.sub line_text continuation_start
        (String.length line_text - continuation_start)
      |> String.trim
    in
    let continuation =
      parse_inlines ~references ~base:(line.start_offset + continuation_start) text
    in
    let join =
      match List.rev parent.Ast.content with
      | [] -> []
      | { Ast.value = Ast.Hard_break; _ } :: _ -> []
      | _ -> [ inline (pos line.start_offset line.start_offset) Ast.Soft_break ]
    in
    let content, block_id =
      parent.Ast.content
      @ join @ continuation
      |> extract_trailing_block_id
    in
    {
      parent with
      Ast.content;
      block_id = (match block_id with Some _ -> block_id | None -> parent.block_id);
      position =
        pos (Position.start_offset parent.position) line.end_offset;
    }
  in
  let parse_item_inlines ~base content =
    let source =
      if String.ends_with ~suffix:"  " content then content ^ "\n" else content
    in
    parse_inlines ~references ~base source
  in
  let rec parse_items indent list_kind items = function
    | next :: rest -> (
        match list_marker next.text with
        | Some marker when marker.list_indent < indent ->
            (List.rev items, next :: rest)
        | Some marker when marker.list_indent > indent -> (
            match items with
            | [] -> (List.rev items, next :: rest)
            | (parent : Ast.list_item) :: parents ->
                let children, rest =
                  parse_items marker.list_indent marker.list_kind [] (next :: rest)
                in
                let end_offset =
                  match List.rev children with
                  | [] -> Position.end_offset parent.position
                  | child :: _ -> item_end child
                in
                let parent =
                  {
                    parent with
                    Ast.children;
                    position =
                      pos (Position.start_offset parent.position) end_offset;
                  }
                in
                parse_items indent list_kind (parent :: parents) rest)
        | Some marker
          when marker.list_indent = indent
               && same_list_marker list_kind marker.list_kind ->
            let line_text = line_text_without_newline next.text in
            let raw =
              String.sub line_text marker.list_content_start
                (String.length line_text - marker.list_content_start)
            in
            let checked, content, task_len = task_prefix raw in
            let content_start = marker.list_content_start + task_len in
            let content_line =
              {
                next with
                text = content;
                start_offset = next.start_offset + content_start;
              }
            in
            let content, block_id, blocks =
              if checked = None && footnote_definition_prefix content <> None then
                ([], None, parse_blocks ~references [] [ content_line ])
              else
                let content, block_id =
                  parse_item_inlines ~base:(next.start_offset + content_start) content
                  |> extract_trailing_block_id
                in
                (content, block_id, [])
            in
            let item =
              {
                Ast.position = pos next.start_offset next.end_offset;
                marker = marker.list_marker_text;
                checked;
                block_id;
                content;
                children = [];
                blocks;
              }
            in
            parse_items indent list_kind (item :: items) rest
        | Some _ -> (List.rev items, next :: rest)
        | None ->
            let line_indent = leading_spaces next.text in
            if is_blank next then
              match items with
              | [] -> (List.rev items, next :: rest)
              | parent :: parents -> (
                  match rest with
                  | following :: tail -> (
                      match list_marker following.text with
                      | Some marker
                        when marker.list_indent = indent
                             && same_list_marker list_kind marker.list_kind ->
                          parse_items indent list_kind items (following :: tail)
                      | _ -> (
                          match rest with
                          | following :: _ when leading_spaces following.text > indent ->
                              let content_indent = continuation_indent indent parent.marker in
                              let blocks, rest =
                                collect_block_continuation indent content_indent next rest
                              in
                              let parent =
                                {
                                  parent with
                                  Ast.blocks = parent.blocks @ blocks;
                                  position =
                                    pos (Position.start_offset parent.position)
                                      (item_end
                                         { parent with blocks = parent.blocks @ blocks });
                                }
                              in
                              parse_items indent list_kind (parent :: parents) rest
                          | _ -> (List.rev items, next :: rest)))
                  | [] -> (List.rev items, next :: rest))
            else if line_indent > indent then
              match items with
              | [] -> (List.rev items, next :: rest)
              | parent :: parents ->
                  let content_indent = continuation_indent indent parent.marker in
                  if block_continuation content_indent next then
                    let blocks, rest =
                      collect_block_continuation indent content_indent next rest
                    in
                    let parent =
                      {
                        parent with
                        Ast.blocks = parent.blocks @ blocks;
                        position =
                          pos (Position.start_offset parent.position)
                            (item_end { parent with blocks = parent.blocks @ blocks });
                      }
                    in
                    parse_items indent list_kind (parent :: parents) rest
                  else
                    let parent =
                      append_continuation parent next
                        (min content_indent
                           (String.length (line_text_without_newline next.text)))
                    in
                    parse_items indent list_kind (parent :: parents) rest
            else
              match items with
              | [] -> (List.rev items, next :: rest)
              | parent :: parents when parent.blocks = [] && lazy_continuation next ->
                  let parent = append_continuation parent next 0 in
                  parse_items indent list_kind (parent :: parents) rest
              | _ -> (List.rev items, next :: rest))
    | [] -> (List.rev items, [])
  in
  let initial_marker =
    match list_marker line.text with
    | Some marker -> marker
    | None -> assert false
  in
  let items, rest =
    parse_items initial_marker.list_indent initial_marker.list_kind [] (line :: rest)
  in
  let position =
    match (items, List.rev items) with
    | first :: _, last :: _ ->
        pos (Position.start_offset first.position) (item_end last)
    | _ -> pos line.start_offset line.end_offset
  in
  parse_blocks ~references (block position (Ast.List items) :: acc) rest

and parse_paragraph ~references acc first rest =
  (* Pipe-table syntax intentionally remains paragraph text until Nema has a
     table AST variant; indexing must not infer unsupported table structure. *)
  let rec collect paragraph_lines = function
    | next :: tail
      when (not (is_blank next))
           && atx_heading next = None
           && (not (is_thematic next))
           && setext_marker next = None
           && fence_marker next.text = None
           && reference_definition next = None
           && (not (is_footnote_definition_line next))
           && (not (is_html_block_start_line next))
           && (not (String.starts_with ~prefix:">" (String.trim (line_text_without_newline next.text))))
           && (match list_marker next.text with
              | None -> true
              | Some marker -> not (list_marker_can_interrupt_paragraph marker)) ->
        collect (next :: paragraph_lines) tail
    | rest -> (List.rev paragraph_lines, rest)
  in
  let paragraph_lines, rest = collect [ first ] rest in
  let text =
    (* Keep the original bytes between lines (LF or CRLF) and strip only the
       final line ending, so inline byte offsets map 1:1 onto the source. For
       LF input this is identical to joining stripped lines with "\n". *)
    let raw =
      paragraph_lines |> List.map (fun line -> line.text) |> String.concat ""
    in
    if String.ends_with ~suffix:"\r\n" raw then
      String.sub raw 0 (String.length raw - 2)
    else if String.ends_with ~suffix:"\n" raw then
      String.sub raw 0 (String.length raw - 1)
    else raw
  in
  let end_offset =
    match List.rev paragraph_lines with last :: _ -> last.end_offset | [] -> first.end_offset
  in
  match rest with
  | marker :: rest' when setext_marker marker <> None ->
      (* A setext heading marker immediately following a paragraph turns the
         entire paragraph into a heading, even when the heading content spans
         multiple lines. *)
      (match setext_marker marker with
      | None -> assert false
      | Some level ->
          let text =
            paragraph_lines
            |> List.map (fun line -> line_text_without_newline line.text |> String.trim)
            |> String.concat "\n"
          in
          let content, block_id =
            parse_inlines ~references ~base:first.start_offset text
            |> extract_trailing_block_id
          in
          let value = Ast.Heading { level; content } in
          parse_blocks ~references
            (block ?block_id
               (pos first.start_offset marker.end_offset)
               value :: acc)
            rest')
  | _ ->
      let inlines, block_id =
        parse_inlines ~references ~base:first.start_offset text
        |> extract_trailing_block_id
      in
      let value = Ast.Paragraph inlines in
      parse_blocks ~references (block ?block_id (pos first.start_offset end_offset) value :: acc) rest

let parse_frontmatter source source_lines =
  match source_lines with
  | first :: rest when line_text_without_newline first.text = "---" ->
      let rec find_close raw_lines = function
        | [] ->
            if raw_lines = [] then Ok (None, 0, source_lines)
            else
              Error
                (Parse_error.make
                   ~position:(pos first.start_offset first.end_offset)
                   ~message:"frontmatter closing delimiter is missing")
        | line :: tail when line_text_without_newline line.text = "---" ->
            let raw = String.concat "" (List.map (fun line -> line.text) (List.rev raw_lines)) in
            let start_offset = first.end_offset in
            Frontmatter.parse ~source ~start_offset ~raw
            |> Result.map (fun frontmatter -> (Some frontmatter, line.end_offset, tail))
        | line :: tail -> find_close (line :: raw_lines) tail
      in
      find_close [] rest
  | _ -> Ok (None, 0, source_lines)

let parse source =
  let source_lines = lines source in
  match parse_frontmatter source source_lines with
  | Error _ as error -> error
  | Ok (frontmatter, body_start, body_lines) ->
      let references = collect_references body_lines in
      let blocks = parse_blocks ~references [] body_lines in
      Ok
        {
          Ast.position = pos 0 (String.length source);
          frontmatter;
          body_start;
          references;
          blocks;
        }

module Rich = Parser_rich
