let inline_text inlines =
  let buffer = Buffer.create 64 in
  let rec inline ({ Ast.value; _ } : Ast.inline) =
    match value with
    | Text text | Code_span text | Autolink text | Html_inline text | Math_span text ->
        Buffer.add_string buffer text
    | Emphasis children | Strong children | Highlight children -> List.iter inline children
    | Markdown_link { label; _ } | Image { alt = label; _ } -> List.iter inline label
    | Soft_break | Hard_break -> Buffer.add_char buffer '\n'
    | Wikilink link | Embed link -> (
        match link.alias with
        | Some alias -> List.iter inline alias
        | None -> Buffer.add_string buffer link.target)
    | Tag tag -> Buffer.add_string buffer ("#" ^ tag)
    | Block_id id -> Buffer.add_string buffer ("^" ^ id)
    | Dataview_field { key; value } ->
        Buffer.add_string buffer key;
        Buffer.add_string buffer ":: ";
        List.iter inline value
    | Footnote_ref label -> Buffer.add_string buffer label
  in
  List.iter inline inlines;
  Buffer.contents buffer

type t = {
  links : Ast.wikilink list;
  embeds : Ast.wikilink list;
  tags : string list;
  block_ids : (string * Position.t) list;
  inline_fields : (string * string) list;
}

let empty =
  { links = []; embeds = []; tags = []; block_ids = []; inline_fields = [] }

let rec inline acc ({ Ast.value; _ } : Ast.inline) =
  match value with
  | Wikilink link ->
      let acc = { acc with links = link :: acc.links } in
      (match link.alias with None -> acc | Some alias -> List.fold_left inline acc alias)
  | Embed link ->
      let acc = { acc with embeds = link :: acc.embeds } in
      (match link.alias with None -> acc | Some alias -> List.fold_left inline acc alias)
  | Tag tag -> { acc with tags = tag :: acc.tags }
  | Emphasis children | Strong children | Highlight children
  | Markdown_link { label = children; _ } | Image { alt = children; _ } ->
      List.fold_left inline acc children
  | Dataview_field { key; value = children } ->
      let acc =
        { acc with inline_fields = (key, inline_text children) :: acc.inline_fields }
      in
      List.fold_left inline acc children
  | _ -> acc

and list_item acc (item : Ast.list_item) =
  let acc = List.fold_left inline acc item.content in
  let acc =
    match item.block_id with
    | None -> acc
    | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }
  in
  let acc = List.fold_left list_item acc item.children in
  List.fold_left block acc item.blocks

and block acc (item : Ast.block) =
  let acc =
    match item.value with
    | Heading { content; _ } | Paragraph content | Footnote_def { content; _ } ->
        List.fold_left inline acc content
    | Callout { title; contents; _ } ->
        let acc = List.fold_left inline acc title in
        List.fold_left block acc contents
    | Block_quote contents -> List.fold_left block acc contents
    | List items -> List.fold_left list_item acc items
    | _ -> acc
  in
  match item.block_id with
  | None -> acc
  | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }

let blocks blocks = List.fold_left block empty blocks
