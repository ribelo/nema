module R = Rich_ast

let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let source_span source = pos 0 (String.length source)

let span_of_textloc ~base textloc =
  if Cmarkit.Textloc.is_none textloc then pos base base
  else
    let first = base + Cmarkit.Textloc.first_byte textloc in
    let last = base + Cmarkit.Textloc.last_byte textloc + 1 in
    pos first last

let span_of_meta ~base meta = span_of_textloc ~base (Cmarkit.Meta.textloc meta)
let inline span value : R.inline = { span; value }
let block ?block_id span value : R.block = { span; block_id; value }

let source_slice source span =
  let start = Position.start_offset span in
  let stop = Position.end_offset span in
  if start < 0 || stop < start || stop > String.length source then ""
  else String.sub source start (stop - start)

let tight_lines_to_string lines =
  lines |> List.map Cmarkit.Block_line.tight_to_string |> String.concat "\n"

let block_lines_to_string lines =
  lines |> List.map Cmarkit.Block_line.to_string |> String.concat "\n"

let link_title = Option.map tight_lines_to_string

let link_definition def =
  let label =
    def |> Cmarkit.Link_definition.label |> Option.map Cmarkit.Label.text_to_string
  in
  let destination = def |> Cmarkit.Link_definition.dest |> Option.map fst in
  let title = def |> Cmarkit.Link_definition.title |> link_title in
  { R.label; destination; title }

let rec inline_of_legacy (inline : Ast.inline) : R.inline =
  let value =
    match inline.value with
    | Text text -> R.Text text
    | Soft_break -> Soft_break
    | Hard_break -> Hard_break
    | Code_span text -> Code_span text
    | Emphasis children -> Emphasis (List.map inline_of_legacy children)
    | Strong children -> Strong (List.map inline_of_legacy children)
    | Strikethrough children ->
        Strikethrough (List.map inline_of_legacy children)
    | Markdown_link { label; destination; title } ->
        Link
          {
            label = List.map inline_of_legacy label;
            destination;
            title;
            reference_label = None;
          }
    | Image { alt; destination; title } ->
        Image
          {
            label = List.map inline_of_legacy alt;
            destination;
            title;
            reference_label = None;
          }
    | Autolink link -> Autolink { link; is_email = false }
    | Html_inline html -> Html_inline html
    | Wikilink link ->
        Wikilink
          {
            target = link.target;
            heading = link.heading;
            block = link.block;
            alias = Option.map (List.map inline_of_legacy) link.alias;
          }
    | Embed link ->
        Embed
          {
            target = link.target;
            heading = link.heading;
            block = link.block;
            alias = Option.map (List.map inline_of_legacy) link.alias;
          }
    | Tag tag -> Tag tag
    | Block_id id -> Block_id id
    | Math_span tex -> Math_span { display = false; tex }
    | Highlight children -> Highlight (List.map inline_of_legacy children)
    | Footnote_ref label -> Footnote_ref label
  in
  { R.span = inline.position; value }

let obsidian_text_inlines ~base text =
  Parser_inline.parse ~base text |> List.map inline_of_legacy

let rec link_from_cmarkit ~source ~base defs label reference =
  let destination, title, reference_label =
    match reference with
    | `Inline (def, _) ->
        let def = link_definition def in
        (def.destination, def.title, None)
    | `Ref (_layout, _label, referenced) ->
        let reference_label = Cmarkit.Label.text_to_string referenced in
        let destination, title =
          match Cmarkit.Label.Map.find_opt (Cmarkit.Label.key referenced) defs with
          | Some (Cmarkit.Link_definition.Def (def, _)) ->
              let def = link_definition def in
              (def.destination, def.title)
          | _ -> (None, None)
        in
        (destination, title, Some reference_label)
  in
  {
    R.label = inlines_from_cmarkit ~source ~base defs label;
    destination;
    title;
    reference_label;
  }

and inlines_from_cmarkit ~source ~base defs inline_node =
  match inline_node with
  | Cmarkit.Inline.Inlines (children, _meta) ->
      List.concat_map (fun child -> inlines_from_cmarkit ~source ~base defs child) children
  | Cmarkit.Inline.Text (text, meta) ->
      let span = span_of_meta ~base meta in
      let raw = source_slice source span in
      let text = if raw = "" then text else raw in
      obsidian_text_inlines ~base:(Position.start_offset span) text
  | inline_node -> [ inline_from_cmarkit ~source ~base defs inline_node ]

and inline_from_cmarkit ~source ~base defs inline_node =
  let span = span_of_meta ~base (Cmarkit.Inline.meta inline_node) in
  match inline_node with
  | Cmarkit.Inline.Text (text, meta) -> inline (span_of_meta ~base meta) (R.Text text)
  | Cmarkit.Inline.Break (break, meta) ->
      let value =
        match Cmarkit.Inline.Break.type' break with
        | `Hard -> R.Hard_break
        | `Soft -> R.Soft_break
      in
      inline (span_of_meta ~base meta) value
  | Cmarkit.Inline.Code_span (code, meta) ->
      inline (span_of_meta ~base meta) (R.Code_span (Cmarkit.Inline.Code_span.code code))
  | Cmarkit.Inline.Emphasis (emph, meta) ->
      let children =
        inlines_from_cmarkit ~source ~base defs (Cmarkit.Inline.Emphasis.inline emph)
      in
      inline (span_of_meta ~base meta) (R.Emphasis children)
  | Cmarkit.Inline.Strong_emphasis (emph, meta) ->
      let children =
        inlines_from_cmarkit ~source ~base defs (Cmarkit.Inline.Emphasis.inline emph)
      in
      inline (span_of_meta ~base meta) (R.Strong children)
  | Cmarkit.Inline.Link (link, meta) ->
      let value =
        link_from_cmarkit ~source ~base defs
          (Cmarkit.Inline.Link.text link)
          (Cmarkit.Inline.Link.reference link)
      in
      inline (span_of_meta ~base meta) (R.Link value)
  | Cmarkit.Inline.Image (link, meta) ->
      let value =
        link_from_cmarkit ~source ~base defs
          (Cmarkit.Inline.Link.text link)
          (Cmarkit.Inline.Link.reference link)
      in
      inline (span_of_meta ~base meta) (R.Image value)
  | Cmarkit.Inline.Autolink (autolink, meta) ->
      let link = Cmarkit.Inline.Autolink.link autolink |> fst in
      let is_email = Cmarkit.Inline.Autolink.is_email autolink in
      inline (span_of_meta ~base meta) (R.Autolink { link; is_email })
  | Cmarkit.Inline.Raw_html (html, meta) ->
      inline (span_of_meta ~base meta) (R.Html_inline (tight_lines_to_string html))
  | Cmarkit.Inline.Ext_strikethrough (strike, meta) ->
      let children =
        inlines_from_cmarkit ~source ~base defs (Cmarkit.Inline.Strikethrough.inline strike)
      in
      inline (span_of_meta ~base meta) (R.Strikethrough children)
  | Cmarkit.Inline.Ext_math_span (math, meta) ->
      inline (span_of_meta ~base meta)
        (R.Math_span
           {
             display = Cmarkit.Inline.Math_span.display math;
             tex = Cmarkit.Inline.Math_span.tex math;
           })
  | _ -> inline span (R.Text "")

let rec extract_trailing_block_id inlines =
  let trim_trailing_text (items : R.inline list) =
    match List.rev items with
    | { R.value = R.Text text; span } :: rest ->
        let trimmed = String.trim text in
        if trimmed = "" then List.rev rest
        else List.rev ({ R.value = R.Text trimmed; span } :: rest)
    | _ -> items
  in
  let rec split_rev acc = function
    | [] -> (List.rev acc, None)
    | ({ R.value = R.Block_id id; _ } : R.inline) :: rest when rest = [] ->
        (trim_trailing_text (List.rev acc), Some id)
    | item :: rest -> split_rev (item :: acc) rest
  in
  split_rev [] inlines

let callout_marker text =
  let len = String.length text in
  if len >= 4 && text.[0] = '[' && text.[1] = '!' then
    match String.index_opt text ']' with
    | Some close when close > 2 ->
        let kind = String.sub text 2 (close - 2) in
        let rest =
          String.sub text (close + 1) (len - close - 1) |> String.trim
        in
        Some (kind, rest)
    | _ -> None
  else None

let split_inlines_at_soft_break (inlines : R.inline list) =
  let rec loop acc = function
    | [] -> (List.rev acc, [])
    | ({ R.value = R.Soft_break; _ } : R.inline) :: rest -> (List.rev acc, rest)
    | item :: rest -> loop (item :: acc) rest
  in
  loop [] inlines

let rec transform_obsidian_block (block : R.block) =
  let block_id, value =
    match block.value with
    | R.Paragraph inlines ->
        let inlines, block_id = extract_trailing_block_id inlines in
        (block_id, R.Paragraph inlines)
    | Heading { level; content } ->
        let content, block_id = extract_trailing_block_id content in
        (block_id, Heading { level; content })
    | Block_quote ({ R.value = Paragraph ({ value = Text marker_text; span = marker_span } :: tail); _ } :: contents) -> (
        match callout_marker marker_text with
        | Some (kind, title_text) ->
            let title_tail, body_tail = split_inlines_at_soft_break tail in
            let title =
              let title_head =
                if title_text = "" then []
                else [ { R.span = marker_span; value = R.Text title_text } ]
              in
              title_head @ title_tail
            in
            let contents =
              let contents = List.map transform_obsidian_block contents in
              match body_tail with
              | [] -> contents
              | body_tail ->
                  { R.span = marker_span; block_id = None; value = R.Paragraph body_tail }
                  :: contents
            in
            ( None,
              R.Callout
                {
                  kind;
                  title;
                  contents = List.map transform_obsidian_block contents;
                } )
        | None ->
            ( None,
              R.Block_quote
                (List.map transform_obsidian_block
                   ({ block with value = R.Paragraph ({ value = Text marker_text; span = marker_span } :: tail) }
                    :: contents)) ))
    | Block_quote blocks ->
        (None, Block_quote (List.map transform_obsidian_block blocks))
    | Callout { kind; title; contents } ->
        (None, Callout { kind; title; contents = List.map transform_obsidian_block contents })
    | List { kind; tight; items } ->
        let items =
          List.map
            (fun (item : R.list_item) ->
              let blocks = List.map transform_obsidian_block item.blocks in
              { item with R.blocks })
            items
        in
        (None, List { kind; tight; items })
    | Blocks blocks -> (None, Blocks (List.map transform_obsidian_block blocks))
    | _ -> (None, block.value)
  in
  let block_id =
    match block.block_id with
    | Some _ as existing -> existing
    | None -> block_id
  in
  { block with R.block_id = block_id; value }

let code_block_from_cmarkit code =
  let info = code |> Cmarkit.Block.Code_block.info_string |> Option.map fst in
  let fenced =
    match Cmarkit.Block.Code_block.layout code with
    | `Fenced _ -> true
    | `Indented -> false
  in
  { R.info; contents = block_lines_to_string (Cmarkit.Block.Code_block.code code); fenced }

let table_align = function
  | `Left -> R.Left
  | `Center -> R.Center
  | `Right -> R.Right

let table_row ~source ~base defs (row, _meta) =
  match row with
  | `Header cells ->
      R.Header
        (List.map
           (fun (inline, _layout) -> inlines_from_cmarkit ~source ~base defs inline)
           cells)
  | `Data cells ->
      R.Data
        (List.map
           (fun (inline, _layout) -> inlines_from_cmarkit ~source ~base defs inline)
           cells)
  | `Sep seps ->
      R.Separator (List.map (fun ((align, _count), _meta) -> Option.map table_align align) seps)

let task_status item =
  item |> Cmarkit.Block.List_item.ext_task_marker
  |> Option.map (fun (marker, _meta) ->
         match Cmarkit.Block.List_item.task_status_of_task_marker marker with
         | `Checked -> R.Checked
         | `Unchecked -> R.Unchecked
         | `Cancelled -> R.Cancelled
         | `Other uchar -> R.Other uchar)

let rec blocks_from_cmarkit ~source ~base defs block_node =
  let keep_semantic_block = function
    | { R.value = R.Blocks []; _ } -> false
    | _ -> true
  in
  match block_node with
  | Cmarkit.Block.Blocks (children, _meta) ->
      List.concat_map (fun child -> blocks_from_cmarkit ~source ~base defs child) children
      |> List.filter keep_semantic_block
  | block_node ->
      let block = block_from_cmarkit ~source ~base defs block_node in
      if keep_semantic_block block then [ block ] else []

and block_from_cmarkit ~source ~base defs block_node =
  let span = span_of_meta ~base (Cmarkit.Block.meta block_node) in
  match block_node with
  | Cmarkit.Block.Blank_line _ -> block span (R.Blocks [])
  | Cmarkit.Block.Paragraph (paragraph, meta) ->
      let inlines =
        inlines_from_cmarkit ~source ~base defs (Cmarkit.Block.Paragraph.inline paragraph)
      in
      block (span_of_meta ~base meta) (R.Paragraph inlines)
  | Cmarkit.Block.Heading (heading, meta) ->
      let content =
        inlines_from_cmarkit ~source ~base defs (Cmarkit.Block.Heading.inline heading)
      in
      block (span_of_meta ~base meta)
        (R.Heading { level = Cmarkit.Block.Heading.level heading; content })
  | Cmarkit.Block.Thematic_break (_break, meta) ->
      block (span_of_meta ~base meta) R.Thematic_break
  | Cmarkit.Block.Code_block (code, meta) ->
      block (span_of_meta ~base meta) (R.Code_block (code_block_from_cmarkit code))
  | Cmarkit.Block.Ext_math_block (code, meta) ->
      block (span_of_meta ~base meta) (R.Math_block (code_block_from_cmarkit code))
  | Cmarkit.Block.Html_block (html, meta) ->
      block (span_of_meta ~base meta) (R.Html_block (block_lines_to_string html))
  | Cmarkit.Block.Block_quote (quote, meta) ->
      let blocks =
        blocks_from_cmarkit ~source ~base defs (Cmarkit.Block.Block_quote.block quote)
      in
      block (span_of_meta ~base meta) (R.Block_quote blocks)
  | Cmarkit.Block.List (list, meta) ->
      let kind =
        match Cmarkit.Block.List'.type' list with
        | `Unordered marker -> R.Bullet marker
        | `Ordered (start, delimiter) -> R.Ordered { start; delimiter }
      in
      let items =
        Cmarkit.Block.List'.items list
        |> List.map (fun (item, item_meta) ->
               let marker = Cmarkit.Block.List_item.marker item |> fst in
               let blocks =
                 blocks_from_cmarkit ~source ~base defs (Cmarkit.Block.List_item.block item)
               in
               {
                 R.span = span_of_meta ~base item_meta;
                 marker;
                 task = task_status item;
                 blocks;
               })
      in
      block (span_of_meta ~base meta)
        (R.List { kind; tight = Cmarkit.Block.List'.tight list; items })
  | Cmarkit.Block.Ext_table (table, meta) ->
      let rows =
        Cmarkit.Block.Table.rows table
        |> List.map (fun (row, _blanks) -> table_row ~source ~base defs row)
      in
      block (span_of_meta ~base meta) (R.Table rows)
  | Cmarkit.Block.Ext_footnote_definition (footnote, meta) ->
      let label = Cmarkit.Block.Footnote.label footnote |> Cmarkit.Label.text_to_string in
      let contents =
        blocks_from_cmarkit ~source ~base defs (Cmarkit.Block.Footnote.block footnote)
      in
      block (span_of_meta ~base meta) (R.Footnote_def { label; contents })
  | Cmarkit.Block.Link_reference_definition (definition, meta) ->
      block (span_of_meta ~base meta)
        (R.Link_reference_definition (link_definition definition))
  | _ -> block span (R.Blocks [])

let line_text_without_newline = Parser_line.text_without_newline

let parse_frontmatter source source_lines =
  match source_lines with
  | first :: rest when line_text_without_newline first.Parser_line.text = "---" ->
      let rec find_close raw_lines = function
        | [] ->
            if raw_lines = [] then Ok (None, 0)
            else
              Error
                (Parse_error.make
                   ~position:(pos first.start_offset first.end_offset)
                   ~message:"frontmatter closing delimiter is missing")
        | line :: tail when line_text_without_newline line.Parser_line.text = "---" ->
            let raw =
              raw_lines |> List.rev |> List.map (fun line -> line.Parser_line.text)
              |> String.concat ""
            in
            Frontmatter.parse ~source ~start_offset:first.end_offset ~raw
            |> Result.map (fun frontmatter -> (Some frontmatter, line.Parser_line.end_offset))
        | line :: tail -> find_close (line :: raw_lines) tail
      in
      find_close [] rest
  | _ -> Ok (None, 0)

let parse source =
  let source_lines = Parser_line.split source in
  match parse_frontmatter source source_lines with
  | Error _ as error -> error
  | Ok (frontmatter, body_start) ->
      let body = String.sub source body_start (String.length source - body_start) in
      let cmarkit = Cmarkit.Doc.of_string ~strict:false ~layout:true ~locs:true body in
      let blocks =
        blocks_from_cmarkit ~source ~base:body_start (Cmarkit.Doc.defs cmarkit)
        (Cmarkit.Doc.block cmarkit)
        |> List.map transform_obsidian_block
      in
      Ok { R.span = source_span source; frontmatter; body_start; blocks }

let rec legacy_inline (inline : R.inline) : Ast.inline =
  let value =
    match inline.value with
    | Text text -> Ast.Text text
    | Soft_break -> Soft_break
    | Hard_break -> Hard_break
    | Code_span text -> Code_span text
    | Emphasis children -> Emphasis (List.map legacy_inline children)
    | Strong children -> Strong (List.map legacy_inline children)
    | Link { label; destination; title; _ } ->
        Markdown_link
          {
            label = List.map legacy_inline label;
            destination;
            title;
          }
    | Image { label; destination; title; _ } ->
        Image
          {
            alt = List.map legacy_inline label;
            destination;
            title;
          }
    | Autolink { link; _ } -> Autolink link
    | Html_inline html -> Html_inline html
    | Math_span { tex; _ } -> Math_span tex
    | Wikilink link ->
        Wikilink
          {
            target = link.target;
            heading = link.heading;
            block = link.block;
            alias = Option.map (List.map legacy_inline) link.alias;
          }
    | Embed link ->
        Embed
          {
            target = link.target;
            heading = link.heading;
            block = link.block;
            alias = Option.map (List.map legacy_inline) link.alias;
          }
    | Tag tag -> Tag tag
    | Block_id id -> Block_id id
    | Highlight children -> Highlight (List.map legacy_inline children)
    | Footnote_ref label -> Footnote_ref label
    | Strikethrough children -> Ast.Strikethrough (List.map legacy_inline children)
  in
  { Ast.position = inline.span; value }

let rec legacy_list_children blocks =
  blocks
  |> List.concat_map (fun (block : R.block) ->
         match block.value with
         | R.List { items; _ } -> List.map legacy_list_item items
         | _ -> [])

and legacy_list_item (item : R.list_item) : Ast.list_item =
  let legacy_blocks = List.filter_map legacy_block item.blocks in
  let content, blocks =
    match legacy_blocks with
    | { Ast.value = Paragraph content; _ } :: rest -> (content, rest)
    | blocks -> ([], blocks)
  in
  {
    Ast.position = item.span;
    marker = item.marker;
    task =
      (match item.task with
      | Some Checked -> Some Ast.Checked
      | Some Unchecked -> Some Ast.Unchecked
      | Some Cancelled -> Some Ast.Cancelled
      | Some (Other marker) -> Some (Ast.Other marker)
      | None -> None);
    block_id = None;
    content;
    children = legacy_list_children item.blocks;
    blocks =
      List.filter
        (function { Ast.value = Ast.List _; _ } -> false | _ -> true)
        blocks;
  }

and legacy_table_align = function
  | R.Left -> Ast.Left
  | Center -> Center
  | Right -> Right

and legacy_table_row = function
  | R.Header cells -> Ast.Header (List.map (List.map legacy_inline) cells)
  | Separator alignments ->
      Ast.Separator (List.map (Option.map legacy_table_align) alignments)
  | Data cells -> Ast.Data (List.map (List.map legacy_inline) cells)

and legacy_block (block : R.block) : Ast.block option =
  let value =
    match block.value with
    | Blocks blocks -> (
        match List.filter_map legacy_block blocks with
        | [] -> None
        | [ one ] -> Some one.value
        | blocks -> Some (Ast.Block_quote blocks))
    | Paragraph inlines -> Some (Ast.Paragraph (List.map legacy_inline inlines))
    | Heading { level; content } ->
        Some (Heading { level; content = List.map legacy_inline content })
    | Thematic_break -> Some Thematic_break
    | Code_block { info; contents; fenced } ->
        let fence = if fenced then String.make 3 (Char.chr 96) else "" in
        let kind =
          match Option.map String.lowercase_ascii info with
          | Some info when String.starts_with ~prefix:"mermaid" info -> Ast.Mermaid
          | Some info when String.starts_with ~prefix:"math" info -> Math
          | _ -> Generic
        in
        Some (Code_block { fence; info; contents; kind })
    | Math_block { contents; _ } -> Some (Math_block contents)
    | Html_block html -> Some (Html_block html)
    | Block_quote blocks -> Some (Block_quote (List.filter_map legacy_block blocks))
    | Callout { kind; title; contents } ->
        Some
          (Callout
             {
               kind;
               title = List.map legacy_inline title;
               contents = List.filter_map legacy_block contents;
             })
    | List { items; _ } ->
        Some (List (List.map legacy_list_item items))
    | Footnote_def { label; contents } ->
        Some (Footnote_def { label; contents = List.filter_map legacy_block contents })
    | Table rows -> Some (Ast.Table (List.map legacy_table_row rows))
    | Link_reference_definition { label; destination; title } ->
        Some (Ast.Link_reference_definition { label; destination; title })
  in
  Option.map
    (fun value -> { Ast.position = block.span; block_id = block.block_id; value })
    value

let rec legacy_references_from_block (block : R.block) =
  match block.value with
  | R.Link_reference_definition { label = Some label; destination = Some destination; title } ->
      [
        {
          Ast.position = block.span;
          label;
          destination;
          title;
        };
      ]
  | Blocks blocks | Block_quote blocks -> List.concat_map legacy_references_from_block blocks
  | Callout { contents; _ } -> List.concat_map legacy_references_from_block contents
  | List { items; _ } ->
      items
      |> List.concat_map (fun (item : R.list_item) ->
             List.concat_map legacy_references_from_block item.blocks)
  | _ -> []

let to_document (document : R.document) =
  let blocks = List.filter_map legacy_block document.blocks in
  {
    Ast.position = document.span;
    frontmatter = document.frontmatter;
    body_start = document.body_start;
    references = List.concat_map legacy_references_from_block document.blocks;
    blocks;
  }
