type section = {
  id : string;
  level : int;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  text : string;
  content_hash : string;
  parent_id : string option;
}

type block = {
  id : string;
  block_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
}

type reference = {
  id : string;
  byte_start : int;
  byte_end : int;
  origin : string;
  property_path : string option;
  raw_target : string;
  display_text : string option;
  kind : string;
  fragment_kind : string;
  fragment : string option;
  resolve_target : string;
  resolve_heading : string option;
  resolve_block : string option;
}

type opaque = {
  id : string;
  byte_start : int;
  byte_end : int;
  syntax_hint : string;
  raw_source : string;
}

type search_chunk = {
  id : string;
  section_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  search_text : string;
  embedding_key : string;
}

type tag = {
  key : string;
  display : string;
  origin : string;
}

type t = {
  path : string;
  title : string;
  source : string;
  content_hash : string;
  frontmatter_json : Output.Json.t;
  sections : section list;
  blocks : block list;
  properties : Property.t list;
  references : reference list;
  opaque : opaque list;
  tags : tag list;
  search_chunks : search_chunk list;
}

let inline_text inlines =
  let buffer = Buffer.create 64 in
  let rec inline ({ Ast.value; _ } : Ast.inline) =
    match value with
    | Text text | Code_span text | Autolink text | Html_inline text | Math_span text ->
        Buffer.add_string buffer text
    | Emphasis children | Strong children | Strikethrough children
    | Highlight children ->
        List.iter inline children
    | Markdown_link { label; _ } | Image { alt = label; _ } ->
        List.iter inline label
    | Soft_break | Hard_break -> Buffer.add_char buffer '\n'
    | Wikilink link | Embed link -> (
        match link.alias with
        | Some alias -> List.iter inline alias
        | None -> Buffer.add_string buffer link.target)
    | Tag tag -> Buffer.add_string buffer ("#" ^ tag)
    | Block_id id -> Buffer.add_string buffer ("^" ^ id)
    | Footnote_ref label -> Buffer.add_string buffer label
  in
  List.iter inline inlines;
  Buffer.contents buffer

type ast_collection = {
  tags : string list;
  block_ids : (string * Position.t) list;
}

let empty_collection = { tags = []; block_ids = [] }

let rec collect_inline acc ({ Ast.value; _ } : Ast.inline) =
  match value with
  | Wikilink link | Embed link -> (
      match link.alias with
      | None -> acc
      | Some alias -> List.fold_left collect_inline acc alias)
  | Tag tag -> { acc with tags = tag :: acc.tags }
  | Markdown_link { label = children; _ } ->
      List.fold_left collect_inline acc children
  | Emphasis children | Strong children | Strikethrough children
  | Highlight children
  | Image { alt = children; _ } ->
      List.fold_left collect_inline acc children
  | _ -> acc

and collect_list_item acc (item : Ast.list_item) =
  let acc = List.fold_left collect_inline acc item.content in
  let acc =
    match item.block_id with
    | None -> acc
    | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }
  in
  let acc = List.fold_left collect_list_item acc item.children in
  List.fold_left collect_block acc item.blocks

and collect_block acc (item : Ast.block) =
  let acc =
    match item.value with
    | Heading { content; _ } | Paragraph content ->
        List.fold_left collect_inline acc content
    | Footnote_def { contents; _ } -> List.fold_left collect_block acc contents
    | Callout { title; contents; _ } ->
        let acc = List.fold_left collect_inline acc title in
        List.fold_left collect_block acc contents
    | Block_quote contents -> List.fold_left collect_block acc contents
    | List items -> List.fold_left collect_list_item acc items
    | Table rows ->
        List.fold_left
          (fun acc -> function
            | Ast.Header cells | Data cells ->
                List.fold_left (List.fold_left collect_inline) acc cells
            | Separator _ -> acc)
          acc rows
    | _ -> acc
  in
  match item.block_id with
  | None -> acc
  | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }

let collect_blocks blocks = List.fold_left collect_block empty_collection blocks

let substring source start stop =
  String.sub source start (max 0 (stop - start))

let filename_stem path =
  path |> Filename.basename |> Filename.remove_extension

let first_h1_title blocks =
  let rec loop = function
    | [] -> None
    | (block : Ast.block) :: rest -> (
        match block.value with
        | Heading { level = 1; content } ->
            Some (inline_text content)
        | Block_quote contents | Callout { contents; _ } -> (
            match loop contents with
            | Some _ as title -> title
            | None -> loop rest)
        | List items ->
            let nested =
              List.find_map
                (fun (item : Ast.list_item) -> loop item.blocks)
                items
            in
            (match nested with Some _ as title -> title | None -> loop rest)
        | _ -> loop rest)
  in
  loop blocks

let frontmatter_title fields =
  List.find_map
    (fun (key, (yaml : Ast.yaml)) ->
      match (key, yaml.value) with
      | "title", Ast.Yaml_string value -> Some value
      | _ -> None)
    fields

let title_of ~path ~frontmatter ~blocks =
  match frontmatter with
  | Some fm -> (
      match frontmatter_title fm.Ast.fields with
      | Some title -> title
      | None -> (
          match first_h1_title blocks with
          | Some title -> title
          | None -> filename_stem path))
  | None -> (
      match first_h1_title blocks with
      | Some title -> title
      | None -> filename_stem path)

let casefold = Unicode_string.casefold

let tag_ancestors display =
  let parts = String.split_on_char '/' display in
  let rec loop prefix acc = function
    | [] -> List.rev acc
    | part :: rest ->
        let display = if prefix = "" then part else prefix ^ "/" ^ part in
        loop display
          ({ key = casefold display; display; origin = "inline" } :: acc)
          rest
  in
  loop "" [] parts

let frontmatter_tags fields =
  let rec values acc (yaml : Ast.yaml) =
    match yaml.value with
    | Ast.Yaml_string value -> value :: acc
    | Yaml_list items -> List.fold_left values acc items
    | _ -> acc
  in
  fields
  |> List.find_map (function
       | "tags", value -> Some (List.rev (values [] value))
       | _ -> None)
  |> Option.value ~default:[]
  |> List.concat_map (fun display ->
         tag_ancestors display
         |> List.map (fun tag -> { tag with origin = "frontmatter" }))

let tags_of_parts frontmatter_fields inline_values =
  let inline_tags =
    inline_values |> List.rev |> List.concat_map tag_ancestors
    |> List.map (fun tag -> { tag with origin = "inline" })
  in
  frontmatter_tags frontmatter_fields @ inline_tags

let tags_of_document (document : Ast.document) =
  let frontmatter_fields =
    match document.frontmatter with None -> [] | Some fm -> fm.fields
  in
  tags_of_parts frontmatter_fields
    (collect_blocks document.blocks).tags

let tags_of_source source =
  match Parser.parse source with
  | Error _ as error -> error
  | Ok document -> Ok (tags_of_document document)

type heading_seed = {
  level : int;
  heading : string;
  byte_start : int;
}

let rec section_seeds_from_blocks blocks =
  List.concat_map
    (fun (block : Ast.block) ->
      match block.value with
      | Heading { level; content } ->
          [
            {
              level;
              heading = inline_text content;
              byte_start = Position.start_offset block.position;
            };
          ]
      | Block_quote blocks | Callout { contents = blocks; _ } ->
          section_seeds_from_blocks blocks
      | List items ->
          List.concat_map
            (fun (item : Ast.list_item) -> section_seeds_from_blocks item.blocks)
            items
      | _ -> [])
    blocks

let build_sections ~path ~source ~body_start blocks =
  let seeds = section_seeds_from_blocks blocks in
  let first_heading_start =
    match seeds with [] -> String.length source | seed :: _ -> seed.byte_start
  in
  let synthetic_id = Ids.section ~document_path:path ~ordinal:0 in
  let synthetic =
    {
      id = synthetic_id;
      level = 0;
      heading = "";
      heading_breadcrumb = "";
      byte_start = body_start;
      byte_end = first_heading_start;
      text = substring source body_start first_heading_start;
      content_hash = "";
      parent_id = None;
    }
  in
  let include_synthetic = seeds = [] || String.trim synthetic.text <> "" in
  let root_parent_id = if include_synthetic then Some synthetic_id else None in
  let rec loop index stack breadcrumb_stack acc = function
    | [] -> List.rev acc
    | seed :: rest ->
        let byte_end =
          match rest with
          | [] -> String.length source
          | next :: _ -> next.byte_start
        in
        let stack =
          List.filter (fun (parent : section) -> parent.level < seed.level) stack
        in
        let breadcrumb_stack =
          List.filter (fun (level, _) -> level < seed.level) breadcrumb_stack
        in
        let parent_id =
          match stack with
          | parent :: _ -> Some parent.id
          | [] -> root_parent_id
        in
        let heading_breadcrumb =
          let parts =
            List.rev_map snd breadcrumb_stack
            |> fun parents -> parents @ [ seed.heading ]
          in
          String.concat " > " (List.filter (( <> ) "") parts)
        in
        let section =
          {
            id = Ids.section ~document_path:path ~ordinal:index;
            level = seed.level;
            heading = seed.heading;
            heading_breadcrumb;
            byte_start = seed.byte_start;
            byte_end;
            text = substring source seed.byte_start byte_end;
            content_hash = "";
            parent_id;
          }
        in
        loop (index + 1) (section :: stack)
          ((seed.level, seed.heading) :: breadcrumb_stack)
          (section :: acc) rest
  in
  let sections =
    loop 1 [] [] (if include_synthetic then [ synthetic ] else []) seeds
  in
  List.map
    (fun (section : section) ->
      { section with content_hash = Ids.content_hash section.text })
    sections

let build_blocks ~path ~source (collected : ast_collection) =
  collected.block_ids
  |> List.rev
  |> List.map (fun (block_id, position) ->
         let byte_start = Position.start_offset position in
         let byte_end = Position.end_offset position in
         {
           id = Ids.block ~document_path:path ~block_id;
           block_id;
           byte_start;
           byte_end;
           text = substring source byte_start byte_end;
         })

let raw_target_of_link (link : Ast.wikilink) =
  match (link.heading, link.block) with
  | Some heading, _ -> link.target ^ "#" ^ heading
  | None, Some block -> link.target ^ "#^" ^ block
  | None, None -> link.target

let fragment_of_link (link : Ast.wikilink) =
  match (link.heading, link.block) with
  | Some heading, _ -> ("heading", Some heading)
  | None, Some block -> ("block", Some block)
  | None, None -> ("none", None)

let display_of_link (link : Ast.wikilink) =
  match link.alias with
  | Some alias -> Some (inline_text alias)
  | None -> None

let make_reference ~path ~origin ~kind ~byte_start ~byte_end ~link
    ?(property_path = None) ?(property_ordinal = None) () =
  let fragment_kind, fragment = fragment_of_link link in
  let raw_target = raw_target_of_link link in
  {
    id =
      Ids.reference ~document_path:path ~byte_start ~byte_end ~origin ~kind
        ~property_path ~property_ordinal ~raw_target;
    byte_start;
    byte_end;
    origin = Ids.reference_origin_to_string origin;
    property_path;
    raw_target;
    display_text = display_of_link link;
    kind = Ids.reference_kind_to_string kind;
    fragment_kind;
    fragment;
    resolve_target = link.target;
    resolve_heading = link.heading;
    resolve_block = link.block;
  }

let markdown_link_target destination =
  let has_markdown_suffix path =
    Filename.check_suffix path ".md" || Filename.check_suffix path ".markdown"
  in
  let uri_scheme destination =
    match String.index_opt destination ':' with
    | None | Some 0 -> false
    | Some colon ->
        String.for_all
          (function
            | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '-' | '.' -> true
            | _ -> false)
          (String.sub destination 0 colon)
  in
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
  in
  let hex_value = function
    | '0' .. '9' as char -> Some (Char.code char - Char.code '0')
    | 'a' .. 'f' as char -> Some (10 + Char.code char - Char.code 'a')
    | 'A' .. 'F' as char -> Some (10 + Char.code char - Char.code 'A')
    | _ -> None
  in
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
  in
  if
    destination = "" || uri_scheme destination
    || String.starts_with ~prefix:"//" destination
  then None
  else
    let path, fragment = split_fragment destination in
    let path = percent_decode path in
    let fragment = Option.map percent_decode fragment in
    let is_same_note_fragment = path = "" && Option.is_some fragment in
    let is_markdown_path =
      path <> ""
      && (not (uri_scheme path))
      && (not (String.starts_with ~prefix:"//" path))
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

let collect_inline_references ~path blocks =
  let refs = ref [] in
  let rec inline (node : Ast.inline) =
    match node.value with
    | Wikilink link ->
        refs :=
          make_reference ~path ~origin:Ids.Wikilink ~kind:Ids.Link
            ~byte_start:(Position.start_offset node.position)
            ~byte_end:(Position.end_offset node.position)
            ~link ()
          :: !refs;
        Option.iter (List.iter inline) link.alias
    | Embed link ->
        refs :=
          make_reference ~path ~origin:Ids.Wikilink ~kind:Ids.Embed
            ~byte_start:(Position.start_offset node.position)
            ~byte_end:(Position.end_offset node.position)
            ~link ()
          :: !refs;
        Option.iter (List.iter inline) link.alias
    | Markdown_link { label; target } -> (
        List.iter inline label;
        match Option.bind (Ast.link_destination target) markdown_link_target with
        | None -> ()
        | Some link ->
            refs :=
              make_reference ~path ~origin:Ids.Markdown_link ~kind:Ids.Link
                ~byte_start:(Position.start_offset node.position)
                ~byte_end:(Position.end_offset node.position)
                ~link ()
              :: !refs)
    | Emphasis children | Strong children | Strikethrough children
    | Highlight children
    | Image { alt = children; _ } ->
        List.iter inline children
    | _ -> ()
  and block (node : Ast.block) =
    match node.value with
    | Heading { content; _ } | Paragraph content ->
        List.iter inline content
    | Footnote_def { contents; _ } -> List.iter block contents
    | Callout { title; contents; _ } ->
        List.iter inline title;
        List.iter block contents
    | Table rows ->
        List.iter
          (function
            | Ast.Header cells | Data cells ->
                List.iter (List.iter inline) cells
            | Separator _ -> ())
          rows
    | Block_quote contents -> List.iter block contents
    | List items -> List.iter list_item items
    | _ -> ()
  and list_item (item : Ast.list_item) =
    List.iter inline item.content;
    List.iter list_item item.children;
    List.iter block item.blocks
  in
  List.iter block blocks;
  List.rev !refs

let parse_property_link_string value =
  let value = String.trim value in
  (* Only Obsidian wikilink-shaped property values become References. *)
  if String.starts_with ~prefix:"[[" value && String.ends_with ~suffix:"]]" value
  then
    let inner = String.sub value 2 (String.length value - 4) in
    let target_part, _alias =
      match String.index_opt inner '|' with
      | None -> (inner, None)
      | Some i ->
          ( String.sub inner 0 i,
            Some (String.sub inner (i + 1) (String.length inner - i - 1)) )
    in
    let target, heading, block =
      match String.index_opt target_part '#' with
      | None -> (target_part, None, None)
      | Some index ->
          let target = String.sub target_part 0 index in
          let fragment =
            String.sub target_part (index + 1)
              (String.length target_part - index - 1)
          in
          if String.starts_with ~prefix:"^" fragment then
            ( target,
              None,
              Some (String.sub fragment 1 (String.length fragment - 1)) )
          else (target, Some fragment, None)
    in
    Some { Ast.target; heading; block; alias = None }
  else None

let property_references ~path ~source fields =
  let reference_position (position : Position.t) =
    let first = Position.start_offset position in
    let last = Position.end_offset position in
    let rec find_open index =
      if index + 1 >= last then None
      else if source.[index] = '[' && source.[index + 1] = '[' then
        find_close index (index + 2)
      else find_open (index + 1)
    and find_close first index =
      if index + 1 >= last then None
      else if source.[index] = ']' && source.[index + 1] = ']' then
        Some (first, index + 2)
      else find_close first (index + 1)
    in
    match find_open first with
    | Some range -> range
    | None -> (first, last)
  in
  let ordinal = ref 0 in
  let rec walk tokens (yaml : Ast.yaml) =
    let current_ordinal = !ordinal in
    incr ordinal;
    match yaml.value with
    | Ast.Yaml_object fields ->
        List.concat_map
          (fun (key, child) -> walk (tokens @ [ key ]) child)
          fields
    | Yaml_list values ->
        values
        |> List.mapi (fun index child ->
               walk (tokens @ [ string_of_int index ]) child)
        |> List.concat
    | Yaml_string value -> (
        match parse_property_link_string value with
        | None -> []
        | Some link ->
            let byte_start, byte_end = reference_position yaml.position in
            [
              make_reference ~path ~origin:Ids.Frontmatter ~kind:Ids.Property_reference
                ~byte_start ~byte_end ~link
                ~property_path:(Some (Property.path_of_tokens tokens))
                ~property_ordinal:(Some current_ordinal) ();
            ])
    | Yaml_null | Yaml_bool _ | Yaml_number _ | Yaml_date _ -> []
  in
  List.concat_map (fun (key, value) -> walk [ key ] value) fields

let collect_opaque ~path ~source blocks =
  let opaque = ref [] in
  let add ~hint (node : Ast.block) =
    let byte_start = Position.start_offset node.position in
    let byte_end = Position.end_offset node.position in
    opaque :=
      {
        id = Ids.opaque_content ~document_path:path ~byte_start ~byte_end;
        byte_start;
        byte_end;
        syntax_hint = hint;
        raw_source = substring source byte_start byte_end;
      }
      :: !opaque
  in
  let rec block (node : Ast.block) =
    match node.value with
    | Code_block { kind = Mermaid; _ } -> add ~hint:"mermaid" node
    | Code_block { kind = Math; _ } | Math_block _ -> add ~hint:"math" node
    | Code_block { kind = Excalidraw; _ } -> add ~hint:"excalidraw" node
    | Html_block _ -> add ~hint:"html" node
    | Block_quote contents | Callout { contents; _ } -> List.iter block contents
    | List items ->
        List.iter
          (fun (item : Ast.list_item) -> List.iter block item.blocks)
          items
    | _ -> ()
  in
  List.iter block blocks;
  List.rev !opaque

let build_search_chunks ~title ~(embedding_config : Embedding_config.t) ~blocks
    sections =
  sections
  |> List.concat_map (fun (section : section) ->
         let block_boundaries =
           blocks
           |> List.filter_map (fun (block : Ast.block) ->
                  let stop = Position.end_offset block.position in
                  if stop > section.byte_start && stop < section.byte_end then
                    Some (stop - section.byte_start)
                  else None)
         in
         Search_payload.chunk_section ~section_id:section.id ~title
           ~breadcrumb:section.heading_breadcrumb ~text:section.text ~block_boundaries
           ~byte_start:section.byte_start ()
         |> List.map (fun (id, byte_start, byte_end, text, search_text) ->
                let embedding_key =
                  Ids.embedding_key
                    ~embedding_config_hash:embedding_config.hash
                    ~payload_version:embedding_config.payload_version
                    ~search_text
                in
                {
                  id;
                  section_id = section.id;
                  byte_start;
                  byte_end;
                  text;
                  search_text;
                  embedding_key;
                }))

let of_source ~path ~source ~embedding_config =
  match Parser.parse source with
  | Error _ as error -> error
  | Ok document ->
      let title =
        title_of ~path ~frontmatter:document.frontmatter ~blocks:document.blocks
      in
      let collected = collect_blocks document.blocks in
      let sections =
        build_sections ~path ~source ~body_start:document.body_start
          document.blocks
      in
      let blocks = build_blocks ~path ~source collected in
      let frontmatter_fields =
        match document.frontmatter with None -> [] | Some fm -> fm.fields
      in
      let properties =
        Property.project_frontmatter ~document_path:path frontmatter_fields
      in
      let references =
        collect_inline_references ~path document.blocks
        @ property_references ~path ~source frontmatter_fields
      in
      let opaque = collect_opaque ~path ~source document.blocks in
      let tags = tags_of_parts frontmatter_fields collected.tags in
      let search_chunks =
        build_search_chunks ~title ~embedding_config ~blocks:document.blocks sections
      in
      let frontmatter_json =
        match document.frontmatter with
        | None -> Output.Json.Null
        | Some fm ->
            Output.Json.Object
              (List.map
                 (fun (key, value) -> (key, Property.yaml_to_json value))
                 fm.fields)
      in
      Ok
        {
          path;
          title;
          source;
          content_hash = Ids.content_hash source;
          frontmatter_json;
          sections;
          blocks;
          properties;
          references;
          opaque;
          tags;
          search_chunks;
        }
