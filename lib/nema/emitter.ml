let rec emit_inlines inlines =
  inlines |> List.map emit_inline |> String.concat ""

and escape_scalar specials text =
  let buffer = Buffer.create (String.length text) in
  String.iter
    (fun ch ->
      if ch = '\\' || List.mem ch specials then Buffer.add_char buffer '\\';
      Buffer.add_char buffer ch)
    text;
  Buffer.contents buffer

and emit_link_destination destination =
  if
    String.exists
      (function ' ' | '\t' | '(' | ')' -> true | _ -> false)
      destination
  then
    (* Escape '>' so the angle wrapper does not close early on reparsing. *)
    let buf = Buffer.create (String.length destination + 2) in
    Buffer.add_char buf '<';
    String.iter
      (fun ch ->
        if ch = '>' then Buffer.add_string buf "\\>"
        else Buffer.add_char buf ch)
      destination;
    Buffer.add_char buf '>';
    Buffer.contents buf
  else destination

and emit_inline (inline : Ast.inline) =
  match inline.Ast.value with
  | Text text ->
      let len = String.length text in
      let buffer = Buffer.create len in
      String.iteri
        (fun i ch ->
          match ch with
          | '\\' | '`' | '*' | '_' | '[' | ']' | '#' | '<' | '>' | '^' | '$' | '=' ->
              Buffer.add_char buffer '\\';
              Buffer.add_char buffer ch
          | ':'
            when (i + 1 < len && text.[i + 1] = ':') || (i > 0 && text.[i - 1] = ':') ->
              (* Escape '::' runs so re-parsing does not read a Dataview field
                 separator out of ordinary text. *)
              Buffer.add_char buffer '\\';
              Buffer.add_char buffer ':'
          | ch -> Buffer.add_char buffer ch)
        text;
      Buffer.contents buffer
  | Emphasis children -> "*" ^ emit_inlines children ^ "*"
  | Strong children -> "**" ^ emit_inlines children ^ "**"
  | Code_span contents ->
      let max_backticks =
        let rec loop index current best =
          if index >= String.length contents then max current best
          else if contents.[index] = '`' then loop (index + 1) (current + 1) best
          else loop (index + 1) 0 (max current best)
        in
        loop 0 0 0
      in
      let fence = String.make (max 1 (max_backticks + 1)) '`' in
      let needs_padding =
        String.length contents > 0
        && (contents.[0] = '`' || contents.[String.length contents - 1] = '`'
           || contents.[0] = ' '
           || contents.[String.length contents - 1] = ' ')
      in
      if needs_padding then fence ^ " " ^ contents ^ " " ^ fence
      else fence ^ contents ^ fence
  | Markdown_link { label; destination; title } ->
      let title =
        match title with
        | None -> ""
        | Some title -> " \"" ^ escape_scalar [ '"' ] title ^ "\""
      in
      "[" ^ emit_inlines label ^ "](" ^ emit_link_destination destination ^ title ^ ")"
  | Image { alt; destination; title } ->
      let title =
        match title with
        | None -> ""
        | Some title -> " \"" ^ escape_scalar [ '"' ] title ^ "\""
      in
      "![" ^ emit_inlines alt ^ "](" ^ emit_link_destination destination ^ title ^ ")"
  | Autolink link -> "<" ^ escape_scalar [ '>' ] link ^ ">"
  | Html_inline html -> html
  | Soft_break -> "\n"
  | Hard_break -> "  \n"
  | Wikilink { target; heading; block; alias } ->
      let anchor =
        match (heading, block) with
        | Some heading, _ -> "#" ^ heading
        | None, Some block -> "#^" ^ block
        | None, None -> ""
      in
      let alias =
        match alias with
        | None -> ""
        | Some alias -> "|" ^ emit_inlines alias
      in
      "[[" ^ target ^ anchor ^ alias ^ "]]"
  | Embed { target; heading; block; alias } ->
      let anchor =
        match (heading, block) with
        | Some heading, _ -> "#" ^ heading
        | None, Some block -> "#^" ^ block
        | None, None -> ""
      in
      let alias =
        match alias with
        | None -> ""
        | Some alias -> "|" ^ emit_inlines alias
      in
      "![[" ^ target ^ anchor ^ alias ^ "]]"
  | Tag tag -> "#" ^ tag
  | Block_id id -> "^" ^ id
  | Dataview_field { key; value } -> key ^ ":: " ^ emit_inlines value
  | Math_span contents -> "$" ^ escape_scalar ['$'] contents ^ "$"
  | Highlight children -> "==" ^ emit_inlines children ^ "=="
  | Footnote_ref label -> "[^" ^ escape_scalar [ ']' ] label ^ "]"

let rec emit_block block =
  match block.Ast.value with
  | Heading { level; content } ->
      let hashes = String.make level '#' in
      if content = [] then hashes ^ "\n" else hashes ^ " " ^ emit_inlines content ^ "\n"
  | Paragraph inlines -> emit_inlines inlines ^ "\n"
  | Thematic_break -> "---\n"
  | Code_block { fence; info; contents; kind = _ } ->
      let info =
        match info with
        | Some info -> info
        | None -> ""
      in
      let fence_char = if String.length fence > 0 then fence.[0] else '`' in
      let longest_run =
        let rec loop index current best =
          if index >= String.length contents then max current best
          else if contents.[index] = fence_char then loop (index + 1) (current + 1) best
          else loop (index + 1) 0 (max current best)
        in
        loop 0 0 0
      in
      let fence =
        String.make (max (String.length fence) (max 3 (longest_run + 1))) fence_char
      in
      let contents =
        if contents = "" || contents.[String.length contents - 1] = '\n' then contents
        else contents ^ "\n"
      in
      fence ^ info ^ "\n" ^ contents ^ fence ^ "\n"
  | Indented_code_block contents ->
      contents |> String.split_on_char '\n'
      |> List.map (fun line -> if line = "" then "" else "    " ^ line)
      |> String.concat "\n"
      |> fun text -> text ^ "\n"
  | Math_block contents ->
      let contents =
        if contents = "" || contents.[String.length contents - 1] = '\n' then contents
        else contents ^ "\n"
      in
      let max_inner_fence =
        contents
        |> String.split_on_char '\n'
        |> List.fold_left
             (fun best line ->
               let trimmed = String.trim line in
               let len = String.length trimmed in
               if len >= 2 && String.for_all (Char.equal '$') trimmed then
                 max best len
               else best)
             0
      in
      let fence_len = max 2 (max_inner_fence + 1) in
      let fence = String.make fence_len '$' in
      fence ^ "\n" ^ contents ^ fence ^ "\n"
  | Block_quote contents -> quote_text (emit_blocks contents)
  | Html_block contents -> contents ^ "\n"
  | Callout { kind; title; contents } ->
      let title = emit_inlines title in
      let first = "> [!" ^ kind ^ "]" ^ if title = "" then "" else " " ^ title in
      let body =
        match contents with
        | [] -> []
        | contents ->
            let lines = emit_blocks contents |> lines_without_final_blank in
            List.map (fun line -> "> " ^ line) lines
      in
      String.concat "\n" (first :: body) ^ "\n"
  | List items ->
      let rec emit_items indent items =
        items
        |> List.map (fun item ->
               let task =
                 match item.Ast.checked with
                 | None -> ""
                 | Some true -> "[x] "
                 | Some false -> "[ ] "
               in
               let block_id =
                 match item.block_id with
                 | None -> ""
                 | Some id -> " ^" ^ id
               in
               let line =
                 String.make indent ' ' ^ item.marker ^ " " ^ task
                 ^ emit_inlines item.content ^ block_id
               in
               let child_text =
                 match item.children with
                 | [] -> ""
                 | children -> "\n" ^ emit_items (indent + 2) children
               in
               let block_text =
                 match item.blocks with
                 | [] -> ""
                 | blocks ->
                     let block_indent = String.make (indent + 2) ' ' in
                     emit_blocks blocks
                     |> lines_without_final_blank
                     |> List.map (fun line -> block_indent ^ line)
                     |> String.concat "\n"
                     |> fun text -> "\n" ^ text
               in
               line ^ child_text ^ block_text)
        |> String.concat "\n"
      in
      emit_items 0 items ^ "\n"
  | Footnote_def { label; content } ->
      (match String.split_on_char '\n' (emit_inlines content) with
      | [] -> "[^" ^ label ^ "]:\n"
      | first :: rest ->
          "[^" ^ label ^ "]: " ^ first
          ^ (rest |> List.map (fun line -> "\n    " ^ line) |> String.concat "")
          ^ "\n")

and quote_text text =
  let lines = lines_without_final_blank text in
  lines |> List.map (fun line -> "> " ^ line) |> String.concat "\n" |> fun text -> text ^ "\n"

and lines_without_final_blank text =
  match String.split_on_char '\n' text |> List.rev with
  | "" :: rest -> List.rev rest
  | lines -> List.rev lines

and emit_blocks blocks =
  blocks |> List.map emit_block |> String.concat "\n"

let emit document =
  let frontmatter =
    match document.Document.frontmatter with
    | None -> ""
    | Some frontmatter -> "---\n" ^ frontmatter.raw ^ "---\n"
  in
  let references =
    document.references
    |> List.map (fun (definition : Ast.reference_definition) ->
           let title =
             match definition.title with
             | None -> ""
             | Some title -> " \"" ^ escape_scalar [ '"' ] title ^ "\""
           in
           "["
           ^ definition.label
           ^ "]: "
           ^ emit_link_destination definition.destination
           ^ title ^ "\n")
    |> String.concat ""
  in
  frontmatter
  ^ (document.blocks
    |> List.map (fun block ->
           let text = emit_block block in
           match block.Ast.block_id with
           | None -> text
           | Some id ->
               let len = String.length text in
               if len > 0 && text.[len - 1] = '\n' then
                 String.sub text 0 (len - 1) ^ " ^" ^ id ^ "\n"
               else text ^ " ^" ^ id)
    |> String.concat "\n")
  ^ if references = "" then "" else "\n" ^ references
