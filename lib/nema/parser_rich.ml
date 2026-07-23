module R = Ast

let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let source_span source = pos 0 (String.length source)

let span_of_textloc ~base textloc =
  if Cmarkit.Textloc.is_none textloc then pos base base
  else
    let first = base + Cmarkit.Textloc.first_byte textloc in
    let last = base + Cmarkit.Textloc.last_byte textloc + 1 in
    pos first last

let span_of_meta ~base meta = span_of_textloc ~base (Cmarkit.Meta.textloc meta)
let inline position value : R.inline = { position; value }
let block ?block_id position value : R.block = { position; block_id; value }

let source_slice source position =
  let start = Position.start_offset position in
  let stop = Position.end_offset position in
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
  (label, destination, title)

let obsidian_text_inlines ~base text = Parser_inline.parse ~base text

let rec link_from_cmarkit ~source ~base defs label reference =
  let target =
    match reference with
    | `Inline (def, _) ->
        let _, destination, title = link_definition def in
        (match destination with
        | Some destination -> R.Direct { destination; title }
        | None -> R.Unresolved_inline)
    | `Ref (_layout, _label, referenced) ->
        let label = Cmarkit.Label.text_to_string referenced in
        (match Cmarkit.Label.Map.find_opt (Cmarkit.Label.key referenced) defs with
        | Some (Cmarkit.Link_definition.Def (def, _)) ->
            let _, destination, title = link_definition def in
            (match destination with
            | Some destination ->
                R.Resolved_reference
                  { label; destination; title }
            | None -> R.Unresolved_reference label)
        | _ -> R.Unresolved_reference label)
  in
  (inlines_from_cmarkit ~source ~base defs label, target)

and inlines_from_cmarkit ~source ~base defs inline_node =
  match inline_node with
  | Cmarkit.Inline.Inlines (children, _meta) ->
      List.concat_map (fun child -> inlines_from_cmarkit ~source ~base defs child) children
  | Cmarkit.Inline.Text (text, meta) ->
      let position = span_of_meta ~base meta in
      let raw = source_slice source position in
      let text = if raw = "" then text else raw in
      obsidian_text_inlines ~base:(Position.start_offset position) text
  | inline_node -> [ inline_from_cmarkit ~source ~base defs inline_node ]

and inline_from_cmarkit ~source ~base defs inline_node =
  let position = span_of_meta ~base (Cmarkit.Inline.meta inline_node) in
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
      let label, target =
        link_from_cmarkit ~source ~base defs
          (Cmarkit.Inline.Link.text link)
          (Cmarkit.Inline.Link.reference link)
      in
      inline (span_of_meta ~base meta) (R.Markdown_link { label; target })
  | Cmarkit.Inline.Image (link, meta) ->
      let alt, target =
        link_from_cmarkit ~source ~base defs
          (Cmarkit.Inline.Link.text link)
          (Cmarkit.Inline.Link.reference link)
      in
      inline (span_of_meta ~base meta) (R.Image { alt; target })
  | Cmarkit.Inline.Autolink (autolink, meta) ->
      let link = Cmarkit.Inline.Autolink.link autolink |> fst in
      inline (span_of_meta ~base meta) (R.Autolink link)
  | Cmarkit.Inline.Raw_html (html, meta) ->
      inline (span_of_meta ~base meta) (R.Html_inline (tight_lines_to_string html))
  | Cmarkit.Inline.Ext_strikethrough (strike, meta) ->
      let children =
        inlines_from_cmarkit ~source ~base defs (Cmarkit.Inline.Strikethrough.inline strike)
      in
      inline (span_of_meta ~base meta) (R.Strikethrough children)
  | Cmarkit.Inline.Ext_math_span (math, meta) ->
      inline (span_of_meta ~base meta)
        (R.Math_span (Cmarkit.Inline.Math_span.tex math))
  | _ -> inline position (R.Text "")

let rec extract_trailing_block_id inlines =
  let trim_trailing_text (items : R.inline list) =
    match List.rev items with
    | { R.value = R.Text text; position } :: rest ->
        let trimmed = String.trim text in
        if trimmed = "" then List.rev rest
        else List.rev ({ R.value = R.Text trimmed; position } :: rest)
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
    | Block_quote ({ R.value = Paragraph ({ value = Text marker_text; position = marker_span } :: tail); _ } :: contents) -> (
        match callout_marker marker_text with
        | Some (kind, title_text) ->
            let title_tail, body_tail = split_inlines_at_soft_break tail in
            let title =
              let title_head =
                if title_text = "" then []
                else [ { R.position = marker_span; value = R.Text title_text } ]
              in
              title_head @ title_tail
            in
            let contents =
              let contents = List.map transform_obsidian_block contents in
              match body_tail with
              | [] -> contents
              | body_tail ->
                  { R.position = marker_span; block_id = None; value = R.Paragraph body_tail }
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
                   ({ block with value = R.Paragraph ({ value = Text marker_text; position = marker_span } :: tail) }
                    :: contents)) ))
    | Block_quote blocks ->
        (None, Block_quote (List.map transform_obsidian_block blocks))
    | Callout { kind; title; contents } ->
        (None, Callout { kind; title; contents = List.map transform_obsidian_block contents })
    | List items ->
        let items =
          List.map
            (fun (item : R.list_item) ->
              let blocks = List.map transform_obsidian_block item.blocks in
              let content, blocks =
                match blocks with
                | { R.value = R.Paragraph content; _ } :: rest ->
                    (content, rest)
                | blocks -> ([], blocks)
              in
              let children =
                List.concat_map
                  (fun (block : R.block) ->
                    match block.value with R.List items -> items | _ -> [])
                  blocks
              in
              let blocks =
                List.filter
                  (fun (block : R.block) ->
                    match block.value with R.List _ -> false | _ -> true)
                  blocks
              in
              { item with R.content; children; blocks })
            items
        in
        (None, List items)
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
  (info, block_lines_to_string (Cmarkit.Block.Code_block.code code), fenced)

let code_kind = function
  | Some info when String.starts_with ~prefix:"mermaid" (String.lowercase_ascii info) ->
      R.Mermaid
  | Some info when String.starts_with ~prefix:"math" (String.lowercase_ascii info) ->
      R.Math
  | _ -> R.Generic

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
    | { R.value = R.Paragraph []; _ } -> false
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
  let position = span_of_meta ~base (Cmarkit.Block.meta block_node) in
  match block_node with
  | Cmarkit.Block.Blank_line _ -> block position (R.Paragraph [])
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
      let info, contents, fenced = code_block_from_cmarkit code in
      let fence = if fenced then String.make 3 '`' else "" in
      block (span_of_meta ~base meta)
        (R.Code_block { fence; info; contents; kind = code_kind info })
  | Cmarkit.Block.Ext_math_block (code, meta) ->
      let _, contents, _ = code_block_from_cmarkit code in
      block (span_of_meta ~base meta) (R.Math_block contents)
  | Cmarkit.Block.Html_block (html, meta) ->
      block (span_of_meta ~base meta) (R.Html_block (block_lines_to_string html))
  | Cmarkit.Block.Block_quote (quote, meta) ->
      let blocks =
        blocks_from_cmarkit ~source ~base defs (Cmarkit.Block.Block_quote.block quote)
      in
      block (span_of_meta ~base meta) (R.Block_quote blocks)
  | Cmarkit.Block.List (list, meta) ->
      let items =
        Cmarkit.Block.List'.items list
        |> List.map (fun (item, item_meta) ->
               let marker = Cmarkit.Block.List_item.marker item |> fst in
               let blocks =
                 blocks_from_cmarkit ~source ~base defs (Cmarkit.Block.List_item.block item)
               in
               {
                 R.position = span_of_meta ~base item_meta;
                 marker;
                 task = task_status item;
                 block_id = None;
                 content = [];
                 children = [];
                 blocks;
               })
      in
      block (span_of_meta ~base meta) (R.List items)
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
      let label, destination, title = link_definition definition in
      let definition =
        match (label, destination) with
        | Some label, Some destination ->
            R.Defined_link_reference { label; destination; title }
        | _ -> R.Malformed_link_reference
      in
      block (span_of_meta ~base meta)
        (R.Link_reference_definition definition)
  | _ -> block position (R.Paragraph [])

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

let rec references_from_block (block : R.block) =
  match block.value with
  | R.Link_reference_definition
      (Defined_link_reference { label; destination; title }) ->
      [ { R.position = block.position; label; destination; title } ]
  | Block_quote blocks -> List.concat_map references_from_block blocks
  | Callout { contents; _ } -> List.concat_map references_from_block contents
  | List items ->
      let rec from_item (item : R.list_item) =
        List.concat_map references_from_block item.blocks
        @ List.concat_map from_item item.children
      in
      List.concat_map from_item items
  | _ -> []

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
      Ok
        {
          R.position = source_span source;
          frontmatter;
          body_start;
          references = List.concat_map references_from_block blocks;
          blocks;
        }
