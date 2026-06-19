let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let inline position value : Ast.inline = { Ast.position; value }
let starts_with_at source index prefix =
  let prefix_len = String.length prefix in
  index + prefix_len <= String.length source
  && String.sub source index prefix_len = prefix

let find_from source start needle =
  let len = String.length source and needle_len = String.length needle in
  let rec loop index =
    if index + needle_len > len then None
    else if starts_with_at source index needle then Some index
    else loop (index + 1)
  in
  loop start

(* Find the matching closing `]]` for a wikilink, accounting for nested
   `[[...]]` inside aliases. Returns the index of the closing `]]` only when
   the nesting depth returns to zero. *)
let find_wikilink_close text start =
  let len = String.length text in
  let rec loop index depth =
    if index + 2 > len then None
    else if text.[index] = '\\' && index + 1 < len then loop (index + 2) depth
    else if starts_with_at text index "[[" then
      loop (index + 2) (depth + 1)
    else if starts_with_at text index "]]" then
      if depth = 1 then Some index
      else loop (index + 2) (depth - 1)
    else loop (index + 1) depth
  in
  loop start 1

(* Find the first occurrence of [ch] in [text] at or after [start] that is not
   backslash-escaped. Used by inline constructs whose closing delimiter is a
   single character that the emitter escapes for round-trip safety. *)
let find_unescaped text start ch =
  let len = String.length text in
  let rec loop index =
    if index >= len then None
    else if text.[index] = '\\' && index + 1 < len then loop (index + 2)
    else if text.[index] = ch then Some index
    else loop (index + 1)
  in
  loop start

(* Remove one level of backslash escaping from a captured scalar. *)
let unescape_scalar text =
  let len = String.length text in
  if not (String.contains text '\\') then text
  else
    let buffer = Buffer.create len in
    let rec loop index =
      if index >= len then Buffer.contents buffer
      else if text.[index] = '\\' && index + 1 < len then (
        Buffer.add_char buffer text.[index + 1];
        loop (index + 2))
      else (
        Buffer.add_char buffer text.[index];
        loop (index + 1))
    in
    loop 0

let find_substring_from text start needle =
  let len = String.length text in
  let needle_len = String.length needle in
  let rec loop index =
    if index + needle_len > len then None
    else if String.sub text index needle_len = needle then
      Some (index + needle_len - 1)
    else loop (index + 1)
  in
  loop start

(* Find the closing byte of an inline HTML construct. Comments, processing
   instructions, and CDATA use their full delimiters; normal tags treat quoted
   attribute values as opaque and reject '<' in unquoted attribute text. *)
let find_html_close text start =
  let len = String.length text in
  if start > 0 && starts_with_at text (start - 1) "<!--" then
    find_substring_from text (start + 3) "-->"
  else if start > 0 && starts_with_at text (start - 1) "<?" then
    find_substring_from text (start + 1) "?>"
  else if start > 0 && starts_with_at text (start - 1) "<![CDATA[" then
    find_substring_from text (start + 8) "]]>"
  else
    let rec loop index quote =
      if index >= len then None
      else
        match quote with
        | Some q -> loop (index + 1) (if text.[index] = q then None else quote)
        | None -> (
            match text.[index] with
            | '"' | '\'' -> loop (index + 1) (Some text.[index])
            | '<' -> None
            | '>' -> Some index
            | _ -> loop (index + 1) None)
    in
    loop start None

let text_inline ~base text = inline (pos base (base + String.length text)) (Ast.Text text)

let normalize_code_span contents =
  let contents =
    let len = String.length contents in
    let buffer = Buffer.create len in
    let rec loop index =
      if index < len then
        match contents.[index] with
        | '\r' when index + 1 < len && contents.[index + 1] = '\n' ->
            Buffer.add_char buffer ' ';
            loop (index + 2)
        | '\r' | '\n' ->
            Buffer.add_char buffer ' ';
            loop (index + 1)
        | ch ->
            Buffer.add_char buffer ch;
            loop (index + 1)
    in
    loop 0;
    Buffer.contents buffer
  in
  let len = String.length contents in
  if len >= 2 && contents.[0] = ' ' && contents.[len - 1] = ' ' then
    let inner = String.sub contents 1 (len - 2) in
    if String.exists (fun ch -> ch <> ' ' && ch <> '\t') inner then inner
    else contents
  else contents

let split_once text ch =
  match String.index_opt text ch with
  | None -> (text, None)
  | Some index ->
      ( String.sub text 0 index,
        Some (String.sub text (index + 1) (String.length text - index - 1)) )

let escaped_before text index =
  let rec count backslashes i =
    if i >= 0 && text.[i] = '\\' then count (backslashes + 1) (i - 1)
    else backslashes
  in
  count 0 (index - 1) mod 2 = 1

let split_once_unescaped text ch =
  let rec loop index =
    if index >= String.length text then (text, None)
    else if text.[index] = ch && not (escaped_before text index) then
      ( String.sub text 0 index,
        Some (String.sub text (index + 1) (String.length text - index - 1)) )
    else loop (index + 1)
  in
  loop 0

let index_unescaped_opt text ch =
  let rec loop index =
    if index >= String.length text then None
    else if text.[index] = ch && not (escaped_before text index) then Some index
    else loop (index + 1)
  in
  loop 0

let lookup_reference = Parser_reference.lookup

let local_markdown_fragment_destination text =
  let text = String.trim text in
  match index_unescaped_opt text '#' with
  | None -> None
  | Some hash ->
      let path = String.sub text 0 hash in
      let fragment =
        String.sub text (hash + 1) (String.length text - hash - 1)
      in
      let has_space =
        String.exists (function ' ' | '\t' -> true | _ -> false) fragment
      in
      let local_markdown_path =
        path = "" || Filename.check_suffix path ".md"
        || Filename.check_suffix path ".markdown"
      in
      if has_space && local_markdown_path then
        Some (Parser_reference.strip_angle_destination text, None)
      else None

let parse_link_target text =
  match Parser_reference.parse_target_strict text with
  | Some (destination, title) -> Some (Parser_reference.strip_angle_destination destination, title)
  | None -> local_markdown_fragment_destination text

let find_closing_label text open_index =
  let len = String.length text in
  let rec backtick_run index =
    if index < len && text.[index] = '`' then 1 + backtick_run (index + 1)
    else 0
  in
  let skip_code_span open_tick =
    let width = backtick_run open_tick in
    let rec scan index =
      if index + width > len then open_tick + width
      else if text.[index] = '`' && backtick_run index = width then index + width
      else scan (index + 1)
    in
    scan (open_tick + width)
  in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
      | '`' -> loop depth (skip_code_span index)
      | '[' -> loop (depth + 1) (index + 1)
      | ']' when depth = 0 -> Some index
      | ']' -> loop (depth - 1) (index + 1)
      | _ -> loop depth (index + 1)
  in
  loop 0 (open_index + 1)

let find_closing_destination text open_index =
  let len = String.length text in
  let rec skip_angle index =
    if index >= len then len
    else
      match text.[index] with
      | '\\' when index + 1 < len -> skip_angle (index + 2)
      | '>' -> index + 1
      | _ -> skip_angle (index + 1)
  in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
      | '<' -> loop depth (skip_angle (index + 1))
      | '(' -> loop (depth + 1) (index + 1)
      | ')' when depth = 0 -> Some index
      | ')' -> loop (depth - 1) (index + 1)
      | _ -> loop depth (index + 1)
  in
  loop 0 (open_index + 1)

let find_code_span_close text open_index =
  let len = String.length text in
  let rec run_length index =
    if index < len && text.[index] = '`' then 1 + run_length (index + 1) else 0
  in
  let width = run_length open_index in
  let rec loop index =
    if index + width > len then None
    else if text.[index] = '`' && run_length index = width then Some (index, width)
    else loop (index + 1)
  in
  loop (open_index + width)

let escaped_at text index =
  escaped_before text index

let valid_math_open text index =
  index + 1 < String.length text
  && not (escaped_at text index)
  && (index = 0 || text.[index - 1] <> '$')
  && text.[index + 1] <> '$'
  && not
       (match text.[index + 1] with
       | ' ' | '\t' | '\n' | '\r' | '0' .. '9' -> true
       | _ -> false)

let valid_math_close text index =
  index > 0
  && not (escaped_at text index)
  && (index = 0 || text.[index - 1] <> '$')
  && not (match text.[index - 1] with ' ' | '\t' | '\n' | '\r' -> true | _ -> false)

let is_html_syntax_tag_name_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> true
  | _ -> false

let html_syntax_start text index close =
  let len = String.length text in
  if starts_with_at text index "<!--" then true
  else if starts_with_at text index "<?" || starts_with_at text index "<!" then true
  else
    let start =
      if index + 1 < len && text.[index + 1] = '/' then index + 2 else index + 1
    in
    if start >= close then false
    else
      match text.[start] with
      | 'A' .. 'Z' | 'a' .. 'z' ->
          let rec name_end i =
            if i < close && is_html_syntax_tag_name_char text.[i] then name_end (i + 1)
            else i
          in
          let stop = name_end (start + 1) in
          if stop >= close then true
          else (
            match text.[stop] with
            | ' ' | '\t' | '\n' | '\r' | '>' | '/' -> true
            | _ -> false)
      | _ -> false

let syntax_skip text index =
  match text.[index] with
  | '`' -> (
      match find_code_span_close text index with
      | None -> index + 1
      | Some (close, width) -> close + width)
  | '$' when valid_math_open text index ->
      (* Math spans are opaque; scan directly for the closing [$] so the inline
         scanners step over delimiters that live inside math. *)
      let len = String.length text in
      let rec scan i =
        if i >= len then index + 1
        else if text.[i] = '$' && valid_math_close text i then i + 1
        else scan (i + 1)
      in
      scan (index + 1)
  | '!' when index + 2 < String.length text && starts_with_at text (index + 1) "[[" -> (
      match find_from text (index + 3) "]]" with
      | None -> index + 1
      | Some close -> close + 2)
  | '[' when index + 1 < String.length text && text.[index + 1] = '[' -> (
      match find_from text (index + 2) "]]" with
      | None -> index + 1
      | Some close -> close + 2)
  | '[' -> (
      match find_closing_label text index with
      | Some close when close + 1 < String.length text && text.[close + 1] = '(' -> (
          match find_closing_destination text (close + 1) with
          | None -> index + 1
          | Some dest_close -> dest_close + 1)
      | Some close when close + 1 < String.length text && text.[close + 1] = '[' -> (
          match String.index_from_opt text (close + 2) ']' with
          | None -> index + 1
          | Some ref_close -> ref_close + 1)
      | _ -> index + 1)
  | '<' -> (
      match find_html_close text (index + 1) with
      | Some close when html_syntax_start text index close -> close + 1
      | _ -> index + 1)
  | _ -> index + 1

let find_delimiter text start delimiter =
  let len = String.length text and delimiter_len = String.length delimiter in
  let rec loop index =
    if index + delimiter_len > len then None
    else if starts_with_at text index delimiter && not (escaped_at text index) then
      Some index
    else loop (syntax_skip text index)
  in
  loop start

let find_math_close text start =
  let rec loop index =
    match find_delimiter text index "$" with
    | None -> None
    | Some close
      when String.exists
             (fun ch -> ch = '\n' || ch = '\r')
             (String.sub text start (close - start)) ->
        None
    | Some close when valid_math_close text close -> Some close
    | Some close -> loop (close + 1)
  in
  loop start

let is_alnum = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' -> true
  | _ -> false

let intraword_underscore text index width =
  let before = index > 0 && is_alnum text.[index - 1] in
  let after = index + width < String.length text && is_alnum text.[index + width] in
  before && after

let is_space = function
  | ' ' | '\t' | '\n' | '\r' -> true
  | _ -> false

let can_open_delimiter text index width =
  index + width < String.length text && not (is_space text.[index + width])

let can_close_delimiter text index =
  index > 0 && not (is_space text.[index - 1])

let is_escapable = function
  | '!' | '"' | '#' | '$' | '%' | '&' | '\'' | '(' | ')' | '*' | '+' | ','
  | '-' | '.' | '/' | ':' | ';' | '<' | '=' | '>' | '?' | '@' | '[' | '\\'
  | ']' | '^' | '_' | '`' | '{' | '|' | '}' | '~' ->
      true
  | _ -> false

let is_ascii_alpha = function 'A' .. 'Z' | 'a' .. 'z' -> true | _ -> false
let is_ascii_digit = function '0' .. '9' -> true | _ -> false
let is_ascii_alnum ch = is_ascii_alpha ch || is_ascii_digit ch

let is_control ch = Char.code ch <= 0x1f || Char.code ch = 0x7f

let is_uri_scheme_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '.' | '-' -> true
  | _ -> false

let is_commonmark_uri_autolink text =
  match String.index_opt text ':' with
  | None -> false
  | Some colon ->
      colon >= 2 && colon <= 32 && is_ascii_alpha text.[0]
      && String.for_all is_uri_scheme_char (String.sub text 1 (colon - 1))
      && String.for_all
           (fun ch ->
             (not (is_space ch)) && not (is_control ch) && ch <> '<' && ch <> '>')
           (String.sub text (colon + 1) (String.length text - colon - 1))

let is_email_local_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '!' | '#' | '$' | '%' | '&'
  | '\'' | '*' | '+' | '/' | '=' | '?' | '^' | '_' | '`' | '{' | '|'
  | '}' | '~' | '-' | '.' ->
      true
  | _ -> false

let is_email_domain_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> true
  | _ -> false

let valid_email_domain_label label =
  let len = String.length label in
  len > 0 && len <= 63 && is_ascii_alnum label.[0]
  && is_ascii_alnum label.[len - 1]
  && String.for_all is_email_domain_char label

let is_commonmark_email_autolink text =
  match String.index_opt text '@' with
  | None -> false
  | Some at ->
      at > 0 && at + 1 < String.length text
      && String.for_all is_email_local_char (String.sub text 0 at)
      && (String.split_on_char '.'
            (String.sub text (at + 1) (String.length text - at - 1))
         |> List.for_all valid_email_domain_label)

let is_autolink text =
  is_commonmark_uri_autolink text || is_commonmark_email_autolink text

let is_html_tag_name_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> true
  | _ -> false

let is_html_inline_start text index close =
  let len = String.length text in
  if starts_with_at text index "<!--" then true
  else if starts_with_at text index "<?" || starts_with_at text index "<!" then true
  else
    let start =
      if index + 1 < len && text.[index + 1] = '/' then index + 2 else index + 1
    in
    if start >= close || not (is_ascii_alpha text.[start]) then false
    else
      let rec name_end i =
        if i < close && is_html_tag_name_char text.[i] then name_end (i + 1)
        else i
      in
      let stop = name_end (start + 1) in
      if stop >= close then true
      else
        match text.[stop] with
        | ' ' | '\t' | '\n' | '\r' | '>' | '/' -> true
        | _ -> false

let is_extended_autolink_boundary text index =
  index = 0
  ||
  match text.[index - 1] with
  | ' ' | '\t' | '\n' | '\r' | '*' | '_' | '~' | '(' -> true
  | _ -> false

let is_domain_segment_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false

let valid_extended_domain text start =
  let len = String.length text in
  let rec segment i saw_dot segments =
    let seg_start = i in
    let rec chars j =
      if j < len && is_domain_segment_char text.[j] then chars (j + 1) else j
    in
    let seg_stop = chars i in
    if seg_stop = seg_start then None
    else if seg_stop < len && text.[seg_stop] = '.' then
      if seg_stop + 1 < len && is_domain_segment_char text.[seg_stop + 1] then
        segment (seg_stop + 1) true
          (String.sub text seg_start (seg_stop - seg_start) :: segments)
      else if saw_dot then Some seg_stop
      else None
    else
      let segments = String.sub text seg_start (seg_stop - seg_start) :: segments in
      if not saw_dot then None
      else
        match segments with
        | last :: penultimate :: _
          when String.contains last '_' || String.contains penultimate '_' ->
            None
        | _ -> Some seg_stop
  in
  segment start false []

let trim_extended_autolink_path text start stop =
  let rec trim_punctuation stop =
    if stop <= start then stop
    else
      match text.[stop - 1] with
      | '?' | '!' | '.' | ',' | ':' | '*' | '_' | '~' -> trim_punctuation (stop - 1)
      | _ -> stop
  in
  let rec trim_parens stop =
    if stop <= start || text.[stop - 1] <> ')' then stop
    else
      let opens = ref 0 and closes = ref 0 in
      for i = start to stop - 1 do
        if text.[i] = '(' then incr opens else if text.[i] = ')' then incr closes
      done;
      if !closes > !opens then trim_parens (stop - 1) else stop
  in
  stop |> trim_punctuation |> trim_parens |> trim_punctuation

let scan_extended_path text start =
  let len = String.length text in
  let rec loop i =
    if i >= len then i
    else
      match text.[i] with
      | ' ' | '\t' | '\n' | '\r' | '<' | '[' -> i
      | _ -> loop (i + 1)
  in
  trim_extended_autolink_path text start (loop start)

let scan_extended_email text start =
  let len = String.length text in
  let local_stop =
    let rec loop i =
      if i < len then
        match text.[i] with
        | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '.' | '-' | '_' | '+' -> loop (i + 1)
        | _ -> i
      else i
    in
    loop start
  in
  if local_stop = start || local_stop >= len || text.[local_stop] <> '@' then None
  else
    let domain_start = local_stop + 1 in
    let rec domain i =
      if i < len then
        match text.[i] with
        | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '.' | '-' | '_' -> domain (i + 1)
        | _ -> i
      else i
    in
    let stop = domain domain_start |> trim_extended_autolink_path text start in
    let candidate = String.sub text start (stop - start) in
    if String.contains candidate '@' then
      let domain =
        String.sub candidate (local_stop - start + 1)
          (String.length candidate - (local_stop - start + 1))
      in
      if String.contains domain '.'
         && String.length domain > 0
         && (match domain.[String.length domain - 1] with '-' | '_' -> false | _ -> true)
      then Some stop
      else None
    else None

let bare_autolink_at text index =
  let starts prefix = starts_with_at text index prefix in
  if is_extended_autolink_boundary text index && (starts "http://" || starts "https://")
  then
    let domain_start = index + if starts "http://" then 7 else 8 in
    match valid_extended_domain text domain_start with
    | None -> None
    | Some domain_stop ->
        let stop = scan_extended_path text domain_stop in
        if stop > index then Some (stop, String.sub text index (stop - index)) else None
  else if is_extended_autolink_boundary text index && starts "www." then
    match valid_extended_domain text index with
    | None -> None
    | Some domain_stop ->
        let stop = scan_extended_path text domain_stop in
        if stop > index then Some (stop, String.sub text index (stop - index)) else None
  else if starts "mailto:" || starts "xmpp:" then
    let prefix_len = if starts "mailto:" then 7 else 5 in
    (match scan_extended_email text (index + prefix_len) with
    | None -> None
    | Some stop -> Some (stop, String.sub text index (stop - index)))
  else
    match scan_extended_email text index with
    | Some stop when stop > index -> Some (stop, String.sub text index (stop - index))
    | _ -> None

(* Find the closing [==] for a highlight opened just before [start]. A nested
   [==] that can only open (whitespace before it) is treated as an inner pair
   and skipped, so the outer highlight wraps it as content rather than closing
   early -- matching CommonMark-style nesting for paired delimiters. *)
let rec find_highlight_close text start =
  let len = String.length text in
  let rec loop index =
    if index + 2 > len then None
    else if starts_with_at text index "==" && not (escaped_at text index) then
      if index = start then loop (index + 2)
      else if can_close_delimiter text index then Some index
      else
        match find_highlight_close text (index + 2) with
        | None -> loop (index + 2)
        | Some inner_close -> loop (inner_close + 2)
    else loop (syntax_skip text index)
  in
  loop start

type wikilink_parts = {
  target : string;
  heading : string option;
  block : string option;
  alias : string option;
}

let contains_line_break text =
  String.exists (function '\n' | '\r' -> true | _ -> false) text

let block_ref_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> true
  | _ -> false

let valid_block_ref text =
  text <> "" && String.for_all block_ref_char text

let contains_unescaped_substring text needle =
  let len = String.length text and needle_len = String.length needle in
  let rec loop index =
    if index + needle_len > len then false
    else if starts_with_at text index needle && not (escaped_before text index) then true
    else loop (index + 1)
  in
  loop 0

let valid_wikilink_target_source text =
  (not (contains_unescaped_substring text "[["))
  && not (contains_unescaped_substring text "]]")

let empty_to_none text =
  let text = String.trim text in
  if text = "" then None else Some text

let parse_wikilink_parts body =
  if contains_line_break body then None
  else
  let target_part, alias = split_once_unescaped body '|' in
  let alias = Option.bind alias (fun raw -> raw |> unescape_scalar |> empty_to_none) in
  let target_part = String.trim target_part in
  if not (valid_wikilink_target_source target_part) then None
  else
  let parts =
    match index_unescaped_opt target_part '#' with
    | None ->
        Some
          {
            target = target_part |> unescape_scalar |> String.trim;
            heading = None;
            block = None;
            alias;
          }
    | Some index -> (
        let target =
          String.sub target_part 0 index |> unescape_scalar |> String.trim
        in
        let fragment =
          String.sub target_part (index + 1) (String.length target_part - index - 1)
          |> String.trim
        in
        if String.starts_with ~prefix:"^" fragment then
          let block =
            String.sub fragment 1 (String.length fragment - 1)
            |> unescape_scalar |> String.trim
          in
          if valid_block_ref block then
            Some { target; heading = None; block = Some block; alias }
          else None
        else
          let heading = fragment |> unescape_scalar |> String.trim in
          if heading = "" then None
          else Some { target; heading = Some heading; block = None; alias })
  in
  parts

let is_block_id_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> true
  | _ -> false

let is_tag_unit_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
  | c -> Char.code c >= 0x80

let is_word_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | c -> Char.code c >= 0x80

let is_url_fragment text index =
  let rec scan i =
    if i < 2 then false
    else if is_space text.[i] || text.[i] = '<' || text.[i] = '>' then false
    else if text.[i - 2] = ':' && text.[i - 1] = '/' && text.[i] = '/' then true
    else scan (i - 1)
  in
  scan (index - 1)

let obsidian_tag_at text index =
  let len = String.length text in
  let buffer = Buffer.create 16 in
  let has_non_digit = ref false in
  let add_char c =
    Buffer.add_char buffer c;
    if not (is_ascii_digit c) then has_non_digit := true
  in
  let finish stop =
    if Buffer.length buffer > 0 && !has_non_digit then
      Some (stop, Buffer.contents buffer)
    else None
  in
  let rec loop i =
    if i >= len then finish i
    else
      match text.[i] with
      | '/' ->
          if Buffer.length buffer = 0 then None
          else if i + 1 >= len || text.[i + 1] = '/' then finish i
          else if text.[i + 1] = '\\' && i + 2 < len && is_escapable text.[i + 2]
                  && is_tag_unit_char text.[i + 2]
          then (
            add_char '/';
            loop (i + 1))
          else if is_tag_unit_char text.[i + 1] then (
            add_char '/';
            loop (i + 1))
          else finish i
      | '\\'
        when i + 1 < len && is_escapable text.[i + 1]
             && (is_tag_unit_char text.[i + 1] || text.[i + 1] = '/') ->
          if text.[i + 1] = '/' then
            if Buffer.length buffer = 0 then None
            else if i + 2 >= len || text.[i + 2] = '/' then finish i
            else if text.[i + 2] = '\\' && i + 3 < len && is_escapable text.[i + 3]
                    && is_tag_unit_char text.[i + 3]
            then (
              add_char '/';
              loop (i + 2))
            else if is_tag_unit_char text.[i + 2] then (
              add_char '/';
              loop (i + 2))
            else finish i
          else (
            add_char text.[i + 1];
            loop (i + 2))
      | c when is_tag_unit_char c ->
          add_char c;
          loop (i + 1)
      | _ -> finish i
  in
  loop (index + 1)

let dataview_key text =
  let key = String.trim text in
  if
    key = ""
    || String.exists
         (function ' ' | '\t' | '\n' | '[' | ']' -> true | _ -> false)
         key
  then
    None
  else Some key

let merge_text_inlines inlines =
  let rec loop acc = function
    | [] -> List.rev acc
    | (i1 : Ast.inline) :: (i2 : Ast.inline) :: rest
      when (match i1.value with Text _ -> true | _ -> false)
           && (match i2.value with Text _ -> true | _ -> false) ->
        let t1 = match i1.value with Text t -> t | _ -> "" in
        let t2 = match i2.value with Text t -> t | _ -> "" in
        let merged =
          inline
            (pos (Position.start_offset i1.position) (Position.end_offset i2.position))
            (Ast.Text (t1 ^ t2))
        in
        loop acc (merged :: rest)
    | item :: rest -> loop (item :: acc) rest
  in
  loop [] inlines

let rec parse_inlines ?(references = []) ?(allow_dataview = true)
    ?(allow_block_id = true) ?(allow_wikilinks = true)
    ?(allow_highlight = true) ~base text =
  let len = String.length text in
  let parse_wikilink_node ~bang ~base body parts =
    let alias =
      Option.map
        (fun alias ->
          let marker_len = if bang then 3 else 2 in
          parse_inlines ~references ~allow_dataview:false ~allow_block_id:false
            ~allow_wikilinks
            ~base:(base + marker_len + String.length body - String.length alias)
            alias)
        parts.alias
    in
    let link =
      { Ast.target = parts.target; heading = parts.heading; block = parts.block; alias }
    in
    if bang then inline (pos base (base + String.length body + 5)) (Embed link)
    else inline (pos base (base + String.length body + 4)) (Wikilink link)
  in
  let rec emit_text from until acc =
    if until <= from then acc
    else text_inline ~base:(base + from) (String.sub text from (until - from)) :: acc
  and emit_delimited index text_start acc ~width ~delimiter ~make =
    match find_delimiter text (index + width) delimiter with
    | None -> loop (index + 1) text_start acc
    | Some close ->
        let inner = String.sub text (index + width) (close - index - width) in
        let acc = emit_text text_start index acc in
        let item =
          inline (pos (base + index) (base + close + width))
            (make ~inner ~inner_base:(base + index + width) ~close)
        in
        loop (close + width) (close + width) (item :: acc)
  and emit_single_delimited index text_start acc ~delimiter ~invalid_close ~make =
    let rec find_close i =
      match find_delimiter text i delimiter with
      | None -> None
      | Some close when invalid_close close -> find_close (close + 1)
      | Some close -> Some close
    in
    match find_close (index + 1) with
    | None -> loop (index + 1) text_start acc
    | Some close ->
        let inner = String.sub text (index + 1) (close - index - 1) in
        let acc = emit_text text_start index acc in
        let item =
          inline (pos (base + index) (base + close + 1))
            (make ~inner ~inner_base:(base + index + 1))
        in
        loop (close + 1) (close + 1) (item :: acc)
  and loop index text_start acc =
    if index >= len then merge_text_inlines (List.rev (emit_text text_start len acc))
    else
      match bare_autolink_at text index with
      | Some (stop, destination) ->
          let acc = emit_text text_start index acc in
          let item =
            inline (pos (base + index) (base + stop)) (Ast.Autolink destination)
          in
          loop stop stop (item :: acc)
      | None ->
      match text.[index] with
      | '\\' when index + 1 < len && text.[index + 1] = '\n' ->
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + index + 2)) Ast.Hard_break in
          loop (index + 2) (index + 2) (item :: acc)
      | '\\'
        when index + 2 < len && text.[index + 1] = '\r' && text.[index + 2] = '\n'
        ->
          (* Backslash hard break before a CRLF line ending. *)
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + index + 3)) Ast.Hard_break in
          loop (index + 3) (index + 3) (item :: acc)
      | '\\' when index + 1 < len && is_escapable text.[index + 1] ->
          let acc = emit_text text_start index acc in
          let item =
            text_inline ~base:(base + index) (String.make 1 text.[index + 1])
          in
          loop (index + 2) (index + 2) (item :: acc)
      | '!' when allow_wikilinks && index + 2 < len && starts_with_at text (index + 1) "[[" -> (
          match find_wikilink_close text (index + 3) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let body = String.sub text (index + 3) (close - index - 3) in
              (match parse_wikilink_parts body with
              | Some parts when parts.target <> "" ->
                let acc = emit_text text_start index acc in
                loop (close + 2) (close + 2)
                  (parse_wikilink_node ~bang:true ~base:(base + index) body parts :: acc)
              | _ -> loop (close + 2) text_start acc))
      | '!' when index + 1 < len && text.[index + 1] = '[' -> (
          match find_closing_label text (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close when close + 1 < len && text.[close + 1] = '(' -> (
              match find_closing_destination text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some dest_close -> (
                  let alt_text = String.sub text (index + 2) (close - index - 2) in
                  match
                    String.sub text (close + 2) (dest_close - close - 2)
                    |> parse_link_target
                  with
                  | None -> loop (index + 1) text_start acc
                  | Some (destination, title) ->
                      let acc = emit_text text_start index acc in
                      let alt =
                        parse_inlines ~references ~allow_dataview
                          ~allow_block_id:false ~allow_wikilinks:false
                          ~base:(base + index + 2) alt_text
                      in
                      let item =
                        inline (pos (base + index) (base + dest_close + 1))
                          (Ast.Image { alt; destination; title })
                      in
                      loop (dest_close + 1) (dest_close + 1) (item :: acc)))
          | Some close when close + 1 < len && text.[close + 1] = '[' -> (
              match find_closing_label text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some ref_close -> (
                  let alt_text = String.sub text (index + 2) (close - index - 2) in
                  let reference_text =
                    String.sub text (close + 2) (ref_close - close - 2)
                  in
                  let reference_label =
                    if reference_text = "" then alt_text else reference_text
                  in
                  match lookup_reference references reference_label with
                  | None -> loop (index + 1) text_start acc
                  | Some (destination, title) ->
                      let acc = emit_text text_start index acc in
                      let alt =
                        parse_inlines ~references ~allow_dataview
                          ~allow_block_id:false ~allow_wikilinks:false
                          ~base:(base + index + 2) alt_text
                      in
                      let item =
                        inline (pos (base + index) (base + ref_close + 1))
                          (Ast.Image { alt; destination; title })
                      in
                      loop (ref_close + 1) (ref_close + 1) (item :: acc)))
          | Some close -> (
              let alt_text = String.sub text (index + 2) (close - index - 2) in
              match lookup_reference references alt_text with
              | None -> loop (index + 1) text_start acc
              | Some (destination, title) ->
                  let acc = emit_text text_start index acc in
                  let alt =
                    parse_inlines ~references ~allow_dataview
                      ~allow_block_id:false ~allow_wikilinks:false
                      ~base:(base + index + 2) alt_text
                  in
                  let item =
                    inline (pos (base + index) (base + close + 1))
                      (Ast.Image { alt; destination; title })
                  in
                  loop (close + 1) (close + 1) (item :: acc)))
      | '[' when allow_wikilinks && index + 1 < len && text.[index + 1] = '[' -> (
          match find_wikilink_close text (index + 2) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let body = String.sub text (index + 2) (close - index - 2) in
              (match parse_wikilink_parts body with
              | Some parts
                when parts.target <> "" || parts.heading <> None || parts.block <> None ->
                let acc = emit_text text_start index acc in
                loop (close + 2) (close + 2)
                  (parse_wikilink_node ~bang:false ~base:(base + index) body parts :: acc)
              | _ -> loop (close + 2) text_start acc))
      | '[' when index + 2 < len && text.[index + 1] = '^' -> (
          match find_unescaped text (index + 2) ']' with
          | Some close when close > index + 2 ->
              let label =
                String.sub text (index + 2) (close - index - 2)
                |> Parser_reference.normalize_label
              in
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Footnote_ref label) in
              loop (close + 1) (close + 1) (item :: acc)
          | _ -> loop (index + 1) text_start acc)
      | '[' when allow_dataview && (
          match find_closing_label text index with
          | Some close
            when close > index + 3
                 && (close + 1 >= len
                    || (text.[close + 1] <> '(' && text.[close + 1] <> '[')) ->
              let inner = String.sub text (index + 1) (close - index - 1) in
              find_from inner 0 "::" <> None
          | _ -> false) -> (
          match find_closing_label text index with
          | Some close ->
              let inner = String.sub text (index + 1) (close - index - 1) in
              (match find_from inner 0 "::" with
              | Some sep -> (
                  match dataview_key (String.sub inner 0 sep) with
                  | None -> loop (close + 1) text_start acc
                  | Some key ->
                      let raw_value =
                        String.sub inner (sep + 2) (String.length inner - sep - 2)
                      in
                      let value_text = String.trim raw_value in
                      let leading =
                        String.length raw_value - String.length (String.trim raw_value)
                      in
                      let acc = emit_text text_start index acc in
                      let item =
                        inline (pos (base + index) (base + close + 1))
                          (Dataview_field
                                 {
                                   key;
                                   value =
                                     parse_inlines ~references
                                       ~allow_dataview:false
                                       ~base:(base + index + 1 + sep + 2 + leading)
                                       value_text;
                                 })
                      in
                      loop (close + 1) (close + 1) (item :: acc))
              | None -> loop (index + 1) text_start acc)
          | None -> loop (index + 1) text_start acc)
      | '[' -> (
          match find_closing_label text index with
          | None -> loop (index + 1) text_start acc
          | Some close when close + 1 < len && text.[close + 1] = '(' -> (
              match find_closing_destination text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some dest_close -> (
                  let label_text = String.sub text (index + 1) (close - index - 1) in
                  match
                    String.sub text (close + 2) (dest_close - close - 2)
                    |> parse_link_target
                  with
                  | None -> loop (index + 1) text_start acc
                  | Some (destination, title) ->
                      let acc = emit_text text_start index acc in
                      let label =
                        parse_inlines ~references ~allow_dataview
                          ~base:(base + index + 1) label_text
                      in
                      let item =
                        inline (pos (base + index) (base + dest_close + 1))
                          (Markdown_link { label; destination; title })
                      in
                      loop (dest_close + 1) (dest_close + 1) (item :: acc)))
          | Some close when close + 1 < len && text.[close + 1] = '[' -> (
              match find_closing_label text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some ref_close -> (
                  let label_text = String.sub text (index + 1) (close - index - 1) in
                  let reference_text =
                    String.sub text (close + 2) (ref_close - close - 2)
                  in
                  let reference_label =
                    if reference_text = "" then label_text else reference_text
                  in
                  match lookup_reference references reference_label with
                  | None -> loop (index + 1) text_start acc
                  | Some (destination, title) ->
                      let acc = emit_text text_start index acc in
                      let label =
                        parse_inlines ~references ~allow_dataview
                          ~base:(base + index + 1) label_text
                      in
                      let item =
                        inline (pos (base + index) (base + ref_close + 1))
                          (Markdown_link { label; destination; title })
                      in
                      loop (ref_close + 1) (ref_close + 1) (item :: acc)))
          | Some close -> (
              let label_text = String.sub text (index + 1) (close - index - 1) in
              match lookup_reference references label_text with
              | None -> loop (index + 1) text_start acc
              | Some (destination, title) ->
                  let acc = emit_text text_start index acc in
                  let label =
                    parse_inlines ~references ~allow_dataview
                      ~base:(base + index + 1) label_text
                  in
                  let item =
                    inline (pos (base + index) (base + close + 1))
                      (Markdown_link { label; destination; title })
                  in
                  loop (close + 1) (close + 1) (item :: acc))
      )
      | '<' -> (
          (* CommonMark tries the autolink rule first: it closes at the first
             unescaped '>' and the body must be a valid URI (which may itself
             contain quotes). Only if that fails do we parse an HTML tag, whose
             scan treats quoted attribute values as opaque. *)
          let autolink =
            match String.index_from_opt text (index + 1) '>' with
            | Some close ->
                let contents =
                  String.sub text (index + 1) (close - index - 1)
                in
                if is_autolink contents then Some (close, contents) else None
            | None -> None
          in
          match autolink with
          | Some (close, contents) ->
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Ast.Autolink contents) in
              loop (close + 1) (close + 1) (item :: acc)
          | None -> (
              match find_html_close text (index + 1) with
              | Some close when is_html_inline_start text index close ->
                  let acc = emit_text text_start index acc in
                  let item =
                    inline (pos (base + index) (base + close + 1))
                      (Ast.Html_inline (String.sub text index (close - index + 1)))
                  in
                  loop (close + 1) (close + 1) (item :: acc)
              | _ -> loop (index + 1) text_start acc))
      | '\n' ->
          let hard = index >= 2 && text.[index - 1] = ' ' && text.[index - 2] = ' ' in
          let acc =
            if hard then emit_text text_start (index - 2) acc
            else emit_text text_start index acc
          in
          let item =
            inline (pos (base + if hard then index - 2 else index) (base + index + 1))
              (if hard then Ast.Hard_break else Ast.Soft_break)
          in
          loop (index + 1) (index + 1) (item :: acc)
      | '\r' when index + 1 < len && text.[index + 1] = '\n' ->
          (* CRLF line break: like the '\n' case but consume both bytes and keep
             the '\r' out of the surrounding text run so positions stay aligned
             with the original source. *)
          let hard = index >= 2 && text.[index - 1] = ' ' && text.[index - 2] = ' ' in
          let acc =
            if hard then emit_text text_start (index - 2) acc
            else emit_text text_start index acc
          in
          let item =
            inline (pos (base + if hard then index - 2 else index) (base + index + 2))
              (if hard then Ast.Hard_break else Ast.Soft_break)
          in
          loop (index + 2) (index + 2) (item :: acc)
      | '`' -> (
          match find_code_span_close text index with
          | None -> loop (index + 1) text_start acc
          | Some (close, width) ->
              let contents =
                String.sub text (index + width) (close - index - width)
                |> normalize_code_span
              in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + width))
                  (Code_span contents)
              in
              loop (close + width) (close + width) (item :: acc))
      | '*' when index + 2 < len && text.[index + 1] = '*' && text.[index + 2] = '*' -> (
          if not (can_open_delimiter text index 3) then loop (index + 1) text_start acc
          else emit_delimited index text_start acc ~width:3 ~delimiter:"***"
            ~make:(fun ~inner ~inner_base ~close ->
              Emphasis
                [
                  inline (pos (base + index + 2) (base + close + 1))
                    (Strong
                       (parse_inlines ~references ~allow_dataview
                          ~base:inner_base inner));
                ]))
      | '*' when index + 1 < len && text.[index + 1] = '*' -> (
          if not (can_open_delimiter text index 2) then loop (index + 1) text_start acc
          else emit_delimited index text_start acc ~width:2 ~delimiter:"**"
            ~make:(fun ~inner ~inner_base ~close:_ ->
              Strong
                (parse_inlines ~references ~allow_dataview ~base:inner_base
                   inner)))
      | '*' -> (
          if not (can_open_delimiter text index 1) then loop (index + 1) text_start acc
          else emit_single_delimited index text_start acc ~delimiter:"*"
            ~invalid_close:(fun close ->
              (close > 0 && text.[close - 1] = '*')
              || (close + 1 < len && text.[close + 1] = '*')
              || not (can_close_delimiter text close))
            ~make:(fun ~inner ~inner_base ->
              Emphasis
                (parse_inlines ~references ~allow_dataview ~base:inner_base
                   inner)))
      | '_' when index + 2 < len && text.[index + 1] = '_' && text.[index + 2] = '_' -> (
          if intraword_underscore text index 3 || not (can_open_delimiter text index 3)
          then loop (index + 1) text_start acc
          else
            emit_delimited index text_start acc ~width:3 ~delimiter:"___"
              ~make:(fun ~inner ~inner_base ~close ->
                Emphasis
                  [
                    inline (pos (base + index + 2) (base + close + 1))
                      (Strong
                         (parse_inlines ~references ~allow_dataview
                            ~base:inner_base inner));
                  ]))
      | '_' when index + 1 < len && text.[index + 1] = '_' -> (
          if intraword_underscore text index 2 || not (can_open_delimiter text index 2)
          then loop (index + 1) text_start acc
          else
            emit_delimited index text_start acc ~width:2 ~delimiter:"__"
              ~make:(fun ~inner ~inner_base ~close:_ ->
                Strong
                  (parse_inlines ~references ~allow_dataview ~base:inner_base
                     inner)))
      | '_' -> (
          if intraword_underscore text index 1 || not (can_open_delimiter text index 1)
          then loop (index + 1) text_start acc
          else
            emit_single_delimited index text_start acc ~delimiter:"_"
              ~invalid_close:(fun close ->
                (close > 0 && text.[close - 1] = '_')
                || (close + 1 < len && text.[close + 1] = '_')
                || intraword_underscore text close 1
                || not (can_close_delimiter text close))
              ~make:(fun ~inner ~inner_base ->
                Emphasis
                  (parse_inlines ~references ~allow_dataview ~base:inner_base
                     inner)))
      | '=' when allow_highlight && index + 1 < len && text.[index + 1] = '=' -> (
          if not (can_open_delimiter text index 2) then loop (index + 1) text_start acc
          else
          match find_highlight_close text (index + 2) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 2))
                  (Highlight
                     (parse_inlines ~references ~allow_dataview
                        ~allow_highlight:false
                        ~base:(base + index + 2) inner))
              in
              loop (close + 2) (close + 2) (item :: acc))
      | '$' when valid_math_open text index -> (
          match find_math_close text (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let contents =
                String.sub text (index + 1) (close - index - 1) |> unescape_scalar
              in
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Math_span contents) in
              loop (close + 1) (close + 1) (item :: acc))
      | '^' when allow_block_id && index + 1 < len
                 && is_block_id_char text.[index + 1]
                 && (index = 0 || is_space text.[index - 1]) ->
          let rec finish i =
            if i < len && is_block_id_char text.[i] then finish (i + 1) else i
          in
          let stop = finish (index + 1) in
          if String.trim (String.sub text stop (len - stop)) <> "" then
            loop (index + 1) text_start acc
          else
            let ident = String.sub text (index + 1) (stop - index - 1) in
            let acc = emit_text text_start index acc in
            let item = inline (pos (base + index) (base + stop)) (Block_id ident) in
            loop stop stop (item :: acc)
      | '#' when index + 1 < len
                 && (index = text_start || index = 0
                    || not (is_word_char text.[index - 1]))
                 && not (is_url_fragment text index) -> (
          match obsidian_tag_at text index with
          | None -> loop (index + 1) text_start acc
          | Some (stop, tag) ->
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + stop)) (Tag tag) in
              loop stop stop (item :: acc))
      | ':' when allow_dataview && index + 1 < len && text.[index + 1] = ':' ->
          let key = String.sub text text_start (index - text_start) |> dataview_key in
          (match key with
          | Some key ->
            let raw_value = String.sub text (index + 2) (len - index - 2) in
            let value_text = String.trim raw_value in
            let leading = String.length raw_value - String.length (String.trim raw_value) in
            let item =
              inline (pos (base + text_start) (base + len))
                (Dataview_field
                   {
                     key;
                     value =
                       parse_inlines ~references ~allow_dataview:false
                         ~base:(base + index + 2 + leading) value_text;
                   })
            in
            List.rev (item :: acc)
          | None -> loop (index + 1) text_start acc)
      | _ -> loop (index + 1) text_start acc
  in
  loop 0 0 []

let rec extract_trailing_block_id inlines =
  let rec right_trim text =
    let rec loop index =
      if index < 0 then ""
      else
        match text.[index] with
        | ' ' | '\t' | '\r' | '\n' -> loop (index - 1)
        | _ -> String.sub text 0 (index + 1)
    in
    loop (String.length text - 1)
  in
  let rec drop_reversed_trailing_space = function
    | ({ Ast.value = Text text; _ } : Ast.inline) :: rest when String.trim text = "" ->
        drop_reversed_trailing_space rest
    | rest -> rest
  in
  let trim_reversed_trailing_space = function
    | ({ Ast.value = Text text; position } : Ast.inline) :: rest ->
        let trimmed = right_trim text in
        if trimmed = "" then rest
        else if String.length trimmed < String.length text then
          let position =
            pos (Position.start_offset position)
              (Position.start_offset position + String.length trimmed)
          in
          { Ast.position; value = Text trimmed } :: rest
        else ({ Ast.value = Text text; position } : Ast.inline) :: rest
    | rest -> rest
  in
  let trim_container position rest make children =
    match extract_trailing_block_id children with
    | children, Some id ->
        let item = { Ast.position; value = make children } in
        (List.rev (item :: rest), Some id)
    | _, None -> (inlines, None)
  in
  match List.rev inlines |> drop_reversed_trailing_space with
  | ({ Ast.value = Block_id id; _ } : Ast.inline) :: rest ->
      (List.rev (trim_reversed_trailing_space rest), Some id)
  | ({ Ast.value = Dataview_field field; position } : Ast.inline) :: rest -> (
      match extract_trailing_block_id field.value with
      | value, Some id ->
          let item = { Ast.position; value = Dataview_field { field with value } } in
          (List.rev (item :: rest), Some id)
      | _, None -> (inlines, None))
  | ({ Ast.value = Emphasis children; position } : Ast.inline) :: rest ->
      trim_container position rest (fun children -> Ast.Emphasis children) children
  | ({ Ast.value = Strong children; position } : Ast.inline) :: rest ->
      trim_container position rest (fun children -> Ast.Strong children) children
  | ({ Ast.value = Highlight children; position } : Ast.inline) :: rest ->
      trim_container position rest (fun children -> Ast.Highlight children) children
  | ({ Ast.value = Markdown_link link; position } : Ast.inline) :: rest ->
      trim_container position rest
        (fun label -> Ast.Markdown_link { link with label })
        link.label
  | ({ Ast.value = Image image; position } : Ast.inline) :: rest ->
      trim_container position rest
        (fun alt -> Ast.Image { image with alt })
        image.alt
  | ({ Ast.value = Wikilink ({ alias = Some alias; _ } as link); position } : Ast.inline)
    :: rest ->
      trim_container position rest
        (fun alias -> Ast.Wikilink { link with alias = Some alias })
        alias
  | ({ Ast.value = Embed ({ alias = Some alias; _ } as link); position } : Ast.inline)
    :: rest ->
      trim_container position rest
        (fun alias -> Ast.Embed { link with alias = Some alias })
        alias
  | _ -> (inlines, None)

let parse ?references ~base text = parse_inlines ?references ~base text
