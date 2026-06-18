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
  markdown_links : Ast.wikilink list;
  tags : string list;
  block_ids : (string * Position.t) list;
  inline_fields : (string * string) list;
}

let empty =
  {
    links = [];
    embeds = [];
    markdown_links = [];
    tags = [];
    block_ids = [];
    inline_fields = [];
  }

let has_markdown_suffix path =
  Filename.check_suffix path ".md" || Filename.check_suffix path ".markdown"

let uri_scheme destination =
  match String.index_opt destination ':' with
  | None -> false
  | Some 0 -> false
  | Some colon ->
      String.for_all
        (function
          | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '-' | '.' -> true
          | _ -> false)
        (String.sub destination 0 colon)

let split_fragment destination =
  match String.index_opt destination '#' with
  | None -> (destination, None)
  | Some index ->
      let path = String.sub destination 0 index in
      let fragment =
        String.sub destination (index + 1)
          (String.length destination - index - 1)
      in
      (path, if fragment = "" then None else Some fragment)

let hex_value = function
  | '0' .. '9' as char -> Some (Char.code char - Char.code '0')
  | 'a' .. 'f' as char -> Some (10 + Char.code char - Char.code 'a')
  | 'A' .. 'F' as char -> Some (10 + Char.code char - Char.code 'A')
  | _ -> None

let percent_decode text =
  let len = String.length text in
  let buffer = Buffer.create len in
  let rec loop index =
    if index >= len then Buffer.contents buffer
    else
      match text.[index] with
      | '%' when index + 2 < len -> (
          match (hex_value text.[index + 1], hex_value text.[index + 2]) with
          | Some hi, Some lo ->
              Buffer.add_char buffer (Char.chr ((hi lsl 4) + lo));
              loop (index + 3)
          | _ ->
              Buffer.add_char buffer text.[index];
              loop (index + 1))
      | char ->
          Buffer.add_char buffer char;
          loop (index + 1)
  in
  loop 0

let markdown_link_target destination =
  if destination = "" || uri_scheme destination
     || String.starts_with ~prefix:"//" destination
  then None
  else
    let path, fragment = split_fragment destination in
    let path = percent_decode path in
    let fragment = Option.map percent_decode fragment in
    let is_same_note_fragment = path = "" && Option.is_some fragment in
    let is_markdown_path =
      path <> "" && (not (uri_scheme path))
      && not (String.starts_with ~prefix:"//" path)
      && has_markdown_suffix path
    in
    if not (is_same_note_fragment || is_markdown_path) then None
    else
      let heading, block =
        match fragment with
        | Some fragment
          when String.starts_with ~prefix:"^" fragment
               && String.length fragment > 1 ->
            (None, Some (String.sub fragment 1 (String.length fragment - 1)))
        | Some fragment -> (Some fragment, None)
        | None -> (None, None)
      in
      Some { Ast.target = path; heading; block; alias = None }

let rec inline acc ({ Ast.value; _ } : Ast.inline) =
  match value with
  | Wikilink link ->
      let acc = { acc with links = link :: acc.links } in
      (match link.alias with None -> acc | Some alias -> List.fold_left inline acc alias)
  | Embed link ->
      let acc = { acc with embeds = link :: acc.embeds } in
      (match link.alias with None -> acc | Some alias -> List.fold_left inline acc alias)
  | Tag tag -> { acc with tags = tag :: acc.tags }
  | Markdown_link { label = children; destination; _ } ->
      let acc =
        match markdown_link_target destination with
        | None -> acc
        | Some link -> { acc with markdown_links = link :: acc.markdown_links }
      in
      List.fold_left inline acc children
  | Emphasis children | Strong children | Highlight children
  | Image { alt = children; _ } ->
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
