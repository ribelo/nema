let rec emit_inlines inlines =
  inlines |> List.map emit_inline |> String.concat ""

and emit_inline (inline : Ast.inline) =
  match inline.Ast.value with
  | Text text -> text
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
      fence ^ contents ^ fence
  | Markdown_link { label; destination; title } ->
      let title =
        match title with
        | None -> ""
        | Some title -> " \"" ^ title ^ "\""
      in
      "[" ^ emit_inlines label ^ "](" ^ destination ^ title ^ ")"
  | Image { alt; destination; title } ->
      let title =
        match title with
        | None -> ""
        | Some title -> " \"" ^ title ^ "\""
      in
      "![" ^ emit_inlines alt ^ "](" ^ destination ^ title ^ ")"
  | Autolink link -> "<" ^ link ^ ">"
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
        | Some alias -> "|" ^ alias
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
        | Some alias -> "|" ^ alias
      in
      "![[" ^ target ^ anchor ^ alias ^ "]]"
  | Tag tag -> "#" ^ tag
  | Block_id id -> "^" ^ id
  | Dataview_field { key; value } -> key ^ ":: " ^ emit_inlines value
  | Math_span contents -> "$" ^ contents ^ "$"
  | Highlight children -> "==" ^ emit_inlines children ^ "=="
  | Footnote_ref label -> "[^" ^ label ^ "]"

let emit_code_kind = function
  | Ast.Mermaid -> Some "mermaid"
  | Math -> Some "math"
  | Excalidraw -> Some "excalidraw"
  | Generic -> None

let emit_block block =
  match block.Ast.value with
  | Heading { level; content } ->
      String.make level '#' ^ " " ^ emit_inlines content ^ "\n"
  | Paragraph inlines -> emit_inlines inlines ^ "\n"
  | Thematic_break -> "---\n"
  | Code_block { fence; info; contents; kind } ->
      let info =
        match info with
        | Some info -> info
        | None -> Option.value ~default:"" (emit_code_kind kind)
      in
      fence ^ info ^ "\n" ^ contents ^ fence ^ "\n"
  | Indented_code_block contents ->
      contents |> String.split_on_char '\n'
      |> List.map (fun line -> if line = "" then "" else "    " ^ line)
      |> String.concat "\n"
      |> fun text -> text ^ "\n"
  | Math_block contents -> "$$\n" ^ contents ^ "$$\n"
  | Block_quote contents ->
      contents |> String.split_on_char '\n'
      |> List.map (fun line -> "> " ^ line)
      |> String.concat "\n"
      |> fun text -> text ^ "\n"
  | Html_block contents -> contents ^ "\n"
  | Callout { kind; title; contents } ->
      let title = emit_inlines title in
      let first = "> [!" ^ kind ^ "]" ^ if title = "" then "" else " " ^ title in
      let body =
        if contents = "" then []
        else contents |> String.split_on_char '\n' |> List.map (fun line -> "> " ^ line)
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
               match item.children with
               | [] -> line
               | children -> line ^ "\n" ^ emit_items (indent + 2) children)
        |> String.concat "\n"
      in
      emit_items 0 items ^ "\n"
  | Footnote_def { label; content } ->
      "[^" ^ label ^ "]: " ^ emit_inlines content ^ "\n"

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
             | Some title -> " \"" ^ title ^ "\""
           in
           "[" ^ definition.label ^ "]: " ^ definition.destination ^ title ^ "\n")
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
