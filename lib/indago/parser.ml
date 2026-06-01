type line = { text : string; start_offset : int; end_offset : int }

let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let block ?block_id position value : Ast.block = { Ast.position; block_id; value }
let inline position value : Ast.inline = { Ast.position; value }

let line_text_without_newline text =
  let len = String.length text in
  if len > 0 && text.[len - 1] = '\n' then
    let len = if len > 1 && text.[len - 2] = '\r' then len - 2 else len - 1 in
    String.sub text 0 len
  else text

let lines source =
  let len = String.length source in
  let rec loop offset acc =
    if offset >= len then List.rev acc
    else
      let next =
        match String.index_from_opt source offset '\n' with
        | None -> len
        | Some index -> index + 1
      in
      let text = String.sub source offset (next - offset) in
      loop next ({ text; start_offset = offset; end_offset = next } :: acc)
  in
  if len = 0 then [] else loop 0 []

let is_blank line = String.trim (line_text_without_newline line.text) = ""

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

let text_inline ~base text = inline (pos base (base + String.length text)) (Ast.Text text)

let split_once text ch =
  match String.index_opt text ch with
  | None -> (text, None)
  | Some index ->
      ( String.sub text 0 index,
        Some (String.sub text (index + 1) (String.length text - index - 1)) )

let normalize_reference_label label = label |> String.trim |> String.lowercase_ascii

let lookup_reference references label =
  let label = normalize_reference_label label in
  references
  |> List.find_map (fun (definition : Ast.reference_definition) ->
         if String.equal (normalize_reference_label definition.label) label then
           Some (definition.destination, definition.title)
         else None)

let unquote_title text =
  let text = String.trim text in
  let len = String.length text in
  if len >= 2 then
    match (text.[0], text.[len - 1]) with
    | '"', '"' | '\'', '\'' -> Some (String.sub text 1 (len - 2))
    | '(', ')' -> Some (String.sub text 1 (len - 2))
    | _ -> None
  else None

let parse_link_target text =
  let text = String.trim text in
  let len = String.length text in
  let title_start =
    if len >= 2 then
      match text.[len - 1] with
      | '"' ->
          String.rindex_from_opt text (len - 2) '"'
      | '\'' ->
          String.rindex_from_opt text (len - 2) '\''
      | ')' ->
          String.rindex_from_opt text (len - 2) '('
      | _ -> None
    else None
  in
  match title_start with
  | Some index when index > 0 && text.[index - 1] = ' ' ->
      let destination = String.sub text 0 (index - 1) |> String.trim in
      let title = String.sub text index (len - index) in
      (destination, unquote_title title)
  | _ -> (text, None)

let strip_angle_destination destination =
  let len = String.length destination in
  if len >= 2 && destination.[0] = '<' && destination.[len - 1] = '>' then
    String.sub destination 1 (len - 2)
  else destination

let find_closing_label text open_index =
  let len = String.length text in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
      | '[' -> loop (depth + 1) (index + 1)
      | ']' when depth = 0 -> Some index
      | ']' -> loop (depth - 1) (index + 1)
      | _ -> loop depth (index + 1)
  in
  loop 0 (open_index + 1)

let find_closing_destination text open_index =
  let len = String.length text in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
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

let parse_wikilink ~base body =
  let target_part, alias = split_once body '|' in
  let target, heading, block =
    match String.index_opt target_part '#' with
    | None -> (target_part, None, None)
    | Some index ->
        let target = String.sub target_part 0 index in
        let fragment =
          String.sub target_part (index + 1) (String.length target_part - index - 1)
        in
        if String.starts_with ~prefix:"^" fragment then
          (target, None, Some (String.sub fragment 1 (String.length fragment - 1)))
        else (target, Some fragment, None)
  in
  ({ Ast.target = target; heading; block; alias }, pos base (base + String.length body + 4))

let parse_embed ~base body =
  let link, _ = parse_wikilink ~base body in
  inline (pos base (base + String.length body + 5)) (Embed link)

let parse_wikilink_inline ~base body =
  let link, position = parse_wikilink ~base body in
  inline position (Wikilink link)

let is_tag_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '/' -> true
  | _ -> false

let is_word_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _ -> false

let is_autolink text =
  (String.starts_with ~prefix:"http://" text
  || String.starts_with ~prefix:"https://" text
  || String.starts_with ~prefix:"mailto:" text)
  && not (String.contains text ' ')

let rec parse_inlines ?(references = []) ~base text =
  let len = String.length text in
  let rec emit_text from until acc =
    if until <= from then acc
    else text_inline ~base:(base + from) (String.sub text from (until - from)) :: acc
  and loop index text_start acc =
    if index >= len then List.rev (emit_text text_start len acc)
    else
      match text.[index] with
      | '!' when index + 2 < len && starts_with_at text (index + 1) "[[" -> (
          match find_from text (index + 3) "]]" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let body = String.sub text (index + 3) (close - index - 3) in
              let acc = emit_text text_start index acc in
              loop (close + 2) (close + 2)
                (parse_embed ~base:(base + index) body :: acc))
      | '!' when index + 1 < len && text.[index + 1] = '[' -> (
          match find_closing_label text (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close when close + 1 < len && text.[close + 1] = '(' -> (
              match find_closing_destination text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some dest_close ->
                  let alt_text = String.sub text (index + 2) (close - index - 2) in
                  let destination, title =
                    String.sub text (close + 2) (dest_close - close - 2)
                    |> parse_link_target
                  in
                  let destination = strip_angle_destination destination in
                  let acc = emit_text text_start index acc in
                  let alt = parse_inlines ~references ~base:(base + index + 2) alt_text in
                  let item =
                    inline (pos (base + index) (base + dest_close + 1))
                      (Ast.Image { alt; destination; title })
                  in
                  loop (dest_close + 1) (dest_close + 1) (item :: acc))
          | Some _ -> loop (index + 1) text_start acc)
      | '[' when index + 1 < len && text.[index + 1] = '[' -> (
          match find_from text (index + 2) "]]" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let body = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              loop (close + 2) (close + 2)
                (parse_wikilink_inline ~base:(base + index) body :: acc))
      | '[' when index + 2 < len && text.[index + 1] = '^' -> (
          match String.index_from_opt text (index + 2) ']' with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let label = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Footnote_ref label) in
              loop (close + 1) (close + 1) (item :: acc))
      | '[' -> (
          match find_closing_label text index with
          | None -> loop (index + 1) text_start acc
          | Some close when close + 1 < len && text.[close + 1] = '(' -> (
              match find_closing_destination text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some dest_close ->
                  let label_text = String.sub text (index + 1) (close - index - 1) in
                  let destination, title =
                    String.sub text (close + 2) (dest_close - close - 2)
                    |> parse_link_target
                  in
                  let destination = strip_angle_destination destination in
                  let acc = emit_text text_start index acc in
                  let label = parse_inlines ~references ~base:(base + index + 1) label_text in
                  let item =
                    inline (pos (base + index) (base + dest_close + 1))
                      (Markdown_link { label; destination; title })
                  in
                  loop (dest_close + 1) (dest_close + 1) (item :: acc))
          | Some close when close + 1 < len && text.[close + 1] = '[' -> (
              match String.index_from_opt text (close + 2) ']' with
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
                        parse_inlines ~references ~base:(base + index + 1) label_text
                      in
                      let item =
                        inline (pos (base + index) (base + ref_close + 1))
                          (Markdown_link { label; destination; title })
                      in
                      loop (ref_close + 1) (ref_close + 1) (item :: acc)))
          | Some _ -> loop (index + 1) text_start acc)
      | '<' -> (
          match String.index_from_opt text (index + 1) '>' with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let contents = String.sub text (index + 1) (close - index - 1) in
              let acc = emit_text text_start index acc in
              let value =
                if is_autolink contents then Ast.Autolink contents
                else Ast.Html_inline (String.sub text index (close - index + 1))
              in
              let item = inline (pos (base + index) (base + close + 1)) value in
              loop (close + 1) (close + 1) (item :: acc))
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
      | '\\' when index + 1 < len && text.[index + 1] = '\n' ->
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + index + 2)) Ast.Hard_break in
          loop (index + 2) (index + 2) (item :: acc)
      | '`' -> (
          match find_code_span_close text index with
          | None -> loop (index + 1) text_start acc
          | Some (close, width) ->
              let contents =
                String.sub text (index + width) (close - index - width)
              in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + width))
                  (Code_span contents)
              in
              loop (close + width) (close + width) (item :: acc))
      | '*' when index + 2 < len && text.[index + 1] = '*' && text.[index + 2] = '*' -> (
          match find_from text (index + 3) "***" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 3) (close - index - 3) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 3))
                  (Strong
                     [
                       inline (pos (base + index + 2) (base + close + 1))
                         (Emphasis
                            (parse_inlines ~references ~base:(base + index + 3) inner));
                     ])
              in
              loop (close + 3) (close + 3) (item :: acc))
      | '*' when index + 1 < len && text.[index + 1] = '*' -> (
          match find_from text (index + 2) "**" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 2))
                  (Strong (parse_inlines ~references ~base:(base + index + 2) inner))
              in
              loop (close + 2) (close + 2) (item :: acc))
      | '*' -> (
          let rec find_close i =
            match String.index_from_opt text i '*' with
            | None -> None
            | Some close
              when (close > 0 && text.[close - 1] = '*')
                   || (close + 1 < len && text.[close + 1] = '*') ->
                find_close (close + 1)
            | Some close -> Some close
          in
          match find_close (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 1) (close - index - 1) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 1))
                  (Emphasis (parse_inlines ~references ~base:(base + index + 1) inner))
              in
              loop (close + 1) (close + 1) (item :: acc))
      | '_' when index + 2 < len && text.[index + 1] = '_' && text.[index + 2] = '_' -> (
          match find_from text (index + 3) "___" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 3) (close - index - 3) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 3))
                  (Strong
                     [
                       inline (pos (base + index + 2) (base + close + 1))
                         (Emphasis
                            (parse_inlines ~references ~base:(base + index + 3) inner));
                     ])
              in
              loop (close + 3) (close + 3) (item :: acc))
      | '_' when index + 1 < len && text.[index + 1] = '_' -> (
          match find_from text (index + 2) "__" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 2))
                  (Strong (parse_inlines ~references ~base:(base + index + 2) inner))
              in
              loop (close + 2) (close + 2) (item :: acc))
      | '_' -> (
          let rec find_close i =
            match String.index_from_opt text i '_' with
            | None -> None
            | Some close
              when (close > 0 && text.[close - 1] = '_')
                   || (close + 1 < len && text.[close + 1] = '_') ->
                find_close (close + 1)
            | Some close -> Some close
          in
          match find_close (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 1) (close - index - 1) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 1))
                  (Emphasis (parse_inlines ~references ~base:(base + index + 1) inner))
              in
              loop (close + 1) (close + 1) (item :: acc))
      | '=' when index + 1 < len && text.[index + 1] = '=' -> (
          match find_from text (index + 2) "==" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let inner = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + 2))
                  (Highlight (parse_inlines ~references ~base:(base + index + 2) inner))
              in
              loop (close + 2) (close + 2) (item :: acc))
      | '$' -> (
          match String.index_from_opt text (index + 1) '$' with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let contents = String.sub text (index + 1) (close - index - 1) in
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Math_span contents) in
              loop (close + 1) (close + 1) (item :: acc))
      | '^' when index + 1 < len && is_tag_char text.[index + 1] ->
          let rec finish i = if i < len && is_tag_char text.[i] then finish (i + 1) else i in
          let stop = finish (index + 1) in
          let ident = String.sub text (index + 1) (stop - index - 1) in
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + stop)) (Block_id ident) in
          loop stop stop (item :: acc)
      | '#' when index + 1 < len && is_tag_char text.[index + 1]
                 && (index = 0 || not (is_word_char text.[index - 1])) ->
          let rec finish i = if i < len && is_tag_char text.[i] then finish (i + 1) else i in
          let stop = finish (index + 1) in
          let tag = String.sub text (index + 1) (stop - index - 1) in
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + stop)) (Tag tag) in
          loop stop stop (item :: acc)
      | ':' when index + 1 < len && text.[index + 1] = ':' ->
          let key = String.sub text text_start (index - text_start) |> String.trim in
          if key <> "" then
            let raw_value = String.sub text (index + 2) (len - index - 2) in
            let value_text = String.trim raw_value in
            let leading = String.length raw_value - String.length (String.trim raw_value) in
            let item =
              inline (pos (base + text_start) (base + len))
                (Dataview_field
                   { key; value = parse_inlines ~references ~base:(base + index + 2 + leading) value_text })
            in
            List.rev (item :: acc)
          else loop (index + 1) text_start acc
      | _ -> loop (index + 1) text_start acc
  in
  loop 0 0 []

let rec extract_trailing_block_id inlines =
  let trim_reversed_trailing_space = function
    | ({ Ast.value = Text text; position } : Ast.inline) :: rest ->
        let trimmed = String.trim text in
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
  match List.rev inlines with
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
  | _ -> (inlines, None)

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
        if stop < len && (text.[stop] = ' ' || text.[stop] = '\t') then stop + 1 else stop
      in
      let raw_content = String.sub text content_start (len - content_start) in
      let rec strip_closing_hashes text =
        let trimmed = String.trim text in
        let len = String.length trimmed in
        let rec hashes i =
          if i >= 0 && trimmed.[i] = '#' then hashes (i - 1) else i
        in
        let before_hashes = hashes (len - 1) in
        if before_hashes >= 0 && before_hashes + 1 < len
           && (trimmed.[before_hashes] = ' ' || trimmed.[before_hashes] = '\t')
        then String.sub trimmed 0 before_hashes |> String.trim
        else trimmed
      in
      let content = strip_closing_hashes raw_content in
      Some (level, content_start, content)

let is_thematic line =
  let text = line_text_without_newline line.text |> String.trim in
  let len = String.length text in
  len >= 3
  &&
  let ch = text.[0] in
  (ch = '-' || ch = '*' || ch = '_')
  && String.for_all (fun c -> c = ch || c = ' ') text

let setext_marker line =
  let text = line_text_without_newline line.text |> String.trim in
  let len = String.length text in
  if len = 0 then None
  else
    let ch = text.[0] in
    if (ch = '=' || ch = '-') && String.for_all (fun c -> c = ch || c = ' ') text
    then Some (if ch = '=' then 1 else 2)
    else None

let fence_marker text =
  let text = line_text_without_newline text |> String.trim in
  if String.length text >= 3 then
    let ch = text.[0] in
    if ch = '`' || ch = '~' then
      let rec finish index =
        if index < String.length text && Char.equal text.[index] ch then
          finish (index + 1)
        else index
      in
      let stop = finish 0 in
      if stop >= 3 then
        Some
          ( String.sub text 0 stop,
            String.sub text stop (String.length text - stop) |> String.trim )
      else None
    else None
  else None

let contains_substring text substring =
  match find_from text 0 substring with
  | None -> false
  | Some _ -> true

let code_kind info contents =
  let info = Option.value ~default:"" info |> String.lowercase_ascii in
  let lower_contents = String.lowercase_ascii contents in
  if String.starts_with ~prefix:"mermaid" info then Ast.Mermaid
  else if String.starts_with ~prefix:"math" info then Math
  else if contains_substring info "excalidraw" || contains_substring lower_contents "excalidraw"
  then Excalidraw
  else Generic

let strip_quote text =
  let text = line_text_without_newline text in
  if String.starts_with ~prefix:"> " text then String.sub text 2 (String.length text - 2)
  else if text = ">" then ""
  else text

let html_block_closer opening =
  let opening = String.trim opening |> String.lowercase_ascii in
  if String.starts_with ~prefix:"<!--" opening then Some "-->"
  else if String.starts_with ~prefix:"<?" opening then Some "?>"
  else if String.starts_with ~prefix:"<!" opening then Some ">"
  else
    let paired =
      [ "script"; "pre"; "style"; "div"; "table"; "section"; "article"; "nav" ]
    in
    paired
    |> List.find_map (fun tag ->
           if String.starts_with ~prefix:("<" ^ tag) opening then Some ("</" ^ tag ^ ">")
           else None)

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
      && text.[indent + 1] = ' '
    then Some (indent, String.make 1 marker, indent + 2)
    else
      let rec digits index =
        if index < String.length text then
          match text.[index] with
          | '0' .. '9' -> digits (index + 1)
          | _ -> index
        else index
      in
      let stop = digits indent in
      if stop > indent && stop + 1 < String.length text
         && (text.[stop] = '.' || text.[stop] = ')')
         && text.[stop + 1] = ' '
      then Some (indent, String.sub text indent (stop - indent + 1), stop + 2)
      else None
  else None

let indented_code_line line =
  let text = line_text_without_newline line.text in
  if String.length text >= 4 && String.sub text 0 4 = "    " then
    Some (String.sub text 4 (String.length text - 4))
  else None

let task_prefix text =
  if String.length text >= 4 && text.[0] = '[' && text.[2] = ']' && text.[3] = ' ' then
    match text.[1] with
    | ' ' -> (Some false, String.sub text 4 (String.length text - 4), 4)
    | 'x' | 'X' -> (Some true, String.sub text 4 (String.length text - 4), 4)
    | _ -> (None, text, 0)
  else (None, text, 0)

let reference_definition line =
  let text = line_text_without_newline line.text in
  if String.starts_with ~prefix:"[" text then
    match String.index_opt text ']' with
    | Some close when close + 1 < String.length text && text.[close + 1] = ':' ->
        let label = String.sub text 1 (close - 1) |> String.trim in
        let destination, title =
          String.sub text (close + 2) (String.length text - close - 2)
          |> parse_link_target
        in
        let destination = strip_angle_destination destination in
        if label = "" || destination = "" || String.starts_with ~prefix:"^" label then None
        else
          Some
            {
              Ast.position = pos line.start_offset line.end_offset;
              label;
              destination;
              title;
            }
    | _ -> None
  else None

let collect_references lines =
  lines |> List.filter_map reference_definition

let rec parse_blocks ~references acc = function
  | [] -> List.rev acc
  | line :: rest when is_blank line -> parse_blocks ~references acc rest
  | line :: rest when reference_definition line <> None ->
      parse_blocks ~references acc rest
  | line :: marker :: rest
    when fence_marker line.text = None && setext_marker marker <> None ->
      (match setext_marker marker with
      | None -> parse_non_heading ~references acc line (marker :: rest)
      | Some level ->
          let text = line_text_without_newline line.text in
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
  match fence_marker line.text with
  | Some (fence, info_text) ->
      let rec collect contents = function
        | [] ->
            let end_offset =
              match contents with last :: _ -> last.end_offset | [] -> line.end_offset
            in
            (List.rev contents, [], end_offset)
        | next :: rest -> (
            match fence_marker next.text with
            | Some (closing, _) when closing = fence -> (List.rev contents, rest, next.end_offset)
            | _ -> collect (next :: contents) rest)
      in
      let content_lines, rest, end_offset = collect [] rest in
      let contents = String.concat "" (List.map (fun line -> line.text) content_lines) in
      let info = if info_text = "" then None else Some info_text in
      let value = Ast.Code_block { fence; info; contents; kind = code_kind info contents } in
      parse_blocks ~references (block (pos line.start_offset end_offset) value :: acc) rest
  | None when indented_code_line line <> None -> parse_indented_code ~references acc line rest
  | None when String.trim text = "$$" ->
      let rec collect contents = function
        | [] ->
            let end_offset =
              match contents with last :: _ -> last.end_offset | [] -> line.end_offset
            in
            (List.rev contents, [], end_offset)
        | next :: rest ->
            if String.trim (line_text_without_newline next.text) = "$$" then
              (List.rev contents, rest, next.end_offset)
            else collect (next :: contents) rest
      in
      let content_lines, rest, end_offset = collect [] rest in
      let contents = String.concat "" (List.map (fun line -> line.text) content_lines) in
      parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Math_block contents) :: acc) rest
  | None when String.starts_with ~prefix:"> [!" text -> parse_callout ~references acc line rest
  | None when String.starts_with ~prefix:">" text -> parse_block_quote ~references acc line rest
  | None when String.starts_with ~prefix:"<" (String.trim text) ->
      parse_html_block ~references acc line rest
  | None when String.starts_with ~prefix:"[^" text -> parse_footnote_or_paragraph ~references acc line rest
  | None -> (
      match list_marker line.text with
      | Some _ -> parse_list ~references acc line rest
      | None -> parse_paragraph ~references acc line rest)

and collect_quoted first rest =
  let rec collect quoted = function
    | next :: rest when String.starts_with ~prefix:">" (String.trim next.text) ->
        collect (next :: quoted) rest
    | rest -> (List.rev quoted, rest)
  in
  collect [ first ] rest

and parse_callout ~references acc line rest =
  let quoted, rest = collect_quoted line rest in
  let first = strip_quote line.text in
  let close = Option.value ~default:(String.length first) (String.index_opt first ']') in
  let kind =
    if close > 2 then String.sub first 2 (close - 2) |> String.lowercase_ascii else ""
  in
  let title =
    if close + 1 < String.length first then
      String.sub first (close + 1) (String.length first - close - 1) |> String.trim
    else ""
  in
    let contents =
      match quoted with
      | _first :: rest ->
          rest |> List.map (fun line -> strip_quote line.text) |> String.concat "\n"
      | [] -> ""
    in
    let end_offset =
      match List.rev quoted with last :: _ -> last.end_offset | [] -> line.end_offset
    in
  let value =
    Ast.Callout
      { kind; title = parse_inlines ~references ~base:(line.start_offset + close + 3) title; contents }
  in
  parse_blocks ~references (block (pos line.start_offset end_offset) value :: acc) rest

and parse_block_quote ~references acc line rest =
  let quoted, rest = collect_quoted line rest in
  let contents = quoted |> List.map (fun line -> strip_quote line.text) |> String.concat "\n" in
  let end_offset =
    match List.rev quoted with last :: _ -> last.end_offset | [] -> line.end_offset
  in
  parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Block_quote contents) :: acc) rest

and parse_html_block ~references acc line rest =
  let first_text = line_text_without_newline line.text in
  let closer = html_block_closer first_text in
  let rec collect_until_close lines = function
    | [] -> (List.rev lines, [])
    | next :: tail ->
        let text = line_text_without_newline next.text |> String.lowercase_ascii in
        let lines = next :: lines in
        if
          match closer with
          | None -> false
          | Some closer -> contains_substring text closer
        then (List.rev lines, tail)
        else collect_until_close lines tail
  in
  let rec collect_until_blank lines = function
    | next :: tail when not (is_blank next) -> collect_until_blank (next :: lines) tail
    | rest -> (List.rev lines, rest)
  in
  let html_lines, rest =
    if
      match closer with
      | Some closer -> contains_substring (String.lowercase_ascii first_text) closer
      | None -> false
    then ([ line ], rest)
    else
      match closer with
      | Some _ -> collect_until_close [ line ] rest
      | None -> collect_until_blank [ line ] rest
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
  match String.index_opt text ']' with
  | Some close when close + 1 < String.length text && text.[close + 1] = ':' ->
      let label = String.sub text 2 (close - 2) in
      let content_start = close + 2 in
      let content = String.sub text content_start (String.length text - content_start) |> String.trim in
      let value =
        Ast.Footnote_def
          { label; content = parse_inlines ~references ~base:(line.start_offset + content_start) content }
      in
      parse_blocks ~references (block (pos line.start_offset line.end_offset) value :: acc) rest
  | _ -> parse_paragraph ~references acc line rest

and parse_indented_code ~references acc line rest =
  let rec collect lines = function
    | next :: tail when indented_code_line next <> None -> collect (next :: lines) tail
    | rest -> (List.rev lines, rest)
  in
  let code_lines, rest = collect [ line ] rest in
  let contents =
    code_lines
    |> List.filter_map indented_code_line
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev code_lines with last :: _ -> last.end_offset | [] -> line.end_offset
  in
  parse_blocks ~references
    (block (pos line.start_offset end_offset) (Ast.Indented_code_block contents) :: acc)
    rest

and parse_list ~references acc line rest =
  let rec item_end item =
    match List.rev item.Ast.children with
    | [] -> Position.end_offset item.position
    | child :: _ -> item_end child
  in
  let rec parse_items indent items = function
    | next :: rest -> (
        match list_marker next.text with
        | Some (item_indent, _, _) when item_indent < indent ->
            (List.rev items, next :: rest)
        | Some (item_indent, _, _) when item_indent > indent -> (
            match items with
            | [] -> (List.rev items, next :: rest)
            | (parent : Ast.list_item) :: parents ->
                let children, rest = parse_items item_indent [] (next :: rest) in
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
                parse_items indent (parent :: parents) rest)
        | Some (item_indent, marker, content_start) when item_indent = indent ->
            let line_text = line_text_without_newline next.text in
            let raw = String.sub line_text content_start (String.length line_text - content_start) in
            let checked, content, task_len = task_prefix raw in
            let content, block_id =
              parse_inlines ~references ~base:(next.start_offset + content_start + task_len) content
              |> extract_trailing_block_id
            in
            let item =
              {
                Ast.position = pos next.start_offset next.end_offset;
                marker;
                checked;
                block_id;
                content;
                children = [];
              }
            in
            parse_items indent (item :: items) rest
        | Some (_, _, _) -> (List.rev items, next :: rest)
        | None -> (List.rev items, next :: rest))
    | [] -> (List.rev items, [])
  in
  let initial_indent =
    match list_marker line.text with
    | Some (indent, _, _) -> indent
    | None -> 0
  in
  let items, rest = parse_items initial_indent [] (line :: rest) in
  let position =
    match (items, List.rev items) with
    | first :: _, last :: _ ->
        pos (Position.start_offset first.position) (item_end last)
    | _ -> pos line.start_offset line.end_offset
  in
  parse_blocks ~references (block position (Ast.List items) :: acc) rest

and parse_paragraph ~references acc first rest =
  let rec collect paragraph_lines = function
    | next :: tail
      when (not (is_blank next))
           && atx_heading next = None
           && (not (is_thematic next))
           && setext_marker next = None
           && fence_marker next.text = None
           && (not (String.starts_with ~prefix:">" (line_text_without_newline next.text)))
           && list_marker next.text = None ->
        collect (next :: paragraph_lines) tail
    | rest -> (List.rev paragraph_lines, rest)
  in
  let paragraph_lines, rest = collect [ first ] rest in
  let text =
    paragraph_lines
    |> List.map (fun line -> line_text_without_newline line.text)
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev paragraph_lines with last :: _ -> last.end_offset | [] -> first.end_offset
  in
  let inlines, block_id =
    parse_inlines ~references ~base:first.start_offset text |> extract_trailing_block_id
  in
  let value = Ast.Paragraph inlines in
  parse_blocks ~references (block ?block_id (pos first.start_offset end_offset) value :: acc) rest

let parse_frontmatter source source_lines =
  match source_lines with
  | first :: rest when line_text_without_newline first.text = "---" ->
      let rec find_close raw_lines = function
        | [] ->
            Error
              (Parse_error.make
                 ~position:(pos first.start_offset first.end_offset)
                 ~message:"unterminated frontmatter")
        | line :: tail when line_text_without_newline line.text = "---" ->
            let raw = String.concat "" (List.map (fun line -> line.text) (List.rev raw_lines)) in
            let start_offset = first.end_offset in
            Frontmatter.parse ~source ~start_offset ~raw
            |> Result.map (fun frontmatter -> (Some frontmatter, tail))
        | line :: tail -> find_close (line :: raw_lines) tail
      in
      find_close [] rest
  | _ -> Ok (None, source_lines)

let parse source =
  let source_lines = lines source in
  match parse_frontmatter source source_lines with
  | Error _ as error -> error
  | Ok (frontmatter, body_lines) ->
      let references = collect_references body_lines in
      let blocks = parse_blocks ~references [] body_lines in
      Ok { Ast.position = pos 0 (String.length source); frontmatter; references; blocks }
