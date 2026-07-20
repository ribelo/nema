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
            Some (Indexer_ast_collect.inline_text content)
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
    (function "title", Ast.Yaml_string value -> Some value | _ -> None)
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
  let rec values acc = function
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
    (Indexer_ast_collect.blocks document.blocks).tags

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
              heading = Indexer_ast_collect.inline_text content;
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
          | [] -> Some synthetic_id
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
  let sections = loop 1 [] [] [ synthetic ] seeds in
  List.map
    (fun (section : section) ->
      { section with content_hash = Ids.content_hash section.text })
    sections

let build_blocks ~path ~source (collected : Indexer_ast_collect.t) =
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
  | Some alias -> Some (Indexer_ast_collect.inline_text alias)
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
    origin;
    property_path;
    raw_target;
    display_text = display_of_link link;
    kind;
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
          make_reference ~path ~origin:"wikilink" ~kind:"link"
            ~byte_start:(Position.start_offset node.position)
            ~byte_end:(Position.end_offset node.position)
            ~link ()
          :: !refs;
        Option.iter (List.iter inline) link.alias
    | Embed link ->
        refs :=
          make_reference ~path ~origin:"wikilink" ~kind:"embed"
            ~byte_start:(Position.start_offset node.position)
            ~byte_end:(Position.end_offset node.position)
            ~link ()
          :: !refs;
        Option.iter (List.iter inline) link.alias
    | Markdown_link { label; destination; _ } -> (
        List.iter inline label;
        match markdown_link_target destination with
        | None -> ()
        | Some link ->
            refs :=
              make_reference ~path ~origin:"markdown_link" ~kind:"link"
                ~byte_start:(Position.start_offset node.position)
                ~byte_end:(Position.end_offset node.position)
                ~link ()
              :: !refs)
    | Emphasis children | Strong children | Highlight children
    | Image { alt = children; _ } ->
        List.iter inline children
    | _ -> ()
  and block (node : Ast.block) =
    match node.value with
    | Heading { content; _ } | Paragraph content | Footnote_def { content; _ }
      ->
        List.iter inline content
    | Callout { title; contents; _ } ->
        List.iter inline title;
        List.iter block contents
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

let property_references ~path ~source ~frontmatter_end properties =
  let pointer_tokens pointer =
    let unescape token =
      let buffer = Buffer.create (String.length token) in
      let rec loop index =
        if index < String.length token then
          if index + 1 < String.length token && token.[index] = '~' then (
            (match token.[index + 1] with
            | '0' -> Buffer.add_char buffer '~'
            | '1' -> Buffer.add_char buffer '/'
            | char ->
                Buffer.add_char buffer '~';
                Buffer.add_char buffer char);
            loop (index + 2))
          else (
            Buffer.add_char buffer token.[index];
            loop (index + 1))
      in
      loop 0;
      Buffer.contents buffer
    in
    match String.split_on_char '/' pointer with
    | [] | [ _ ] -> []
    | _ :: tokens -> List.map unescape tokens
  in
  let line_end start =
    let rec loop index =
      if index >= frontmatter_end || source.[index] = '\n' then index
      else loop (index + 1)
    in
    loop start
  in
  let indentation start finish =
    let rec loop index =
      if index < finish && source.[index] = ' ' then loop (index + 1)
      else index - start
    in
    loop start
  in
  let property_scope property_path =
    let key_indent start finish indent =
      let content = start + indent in
      if content < finish && source.[content] = '-' then
        let rec skip index =
          if index < finish && source.[index] = ' ' then skip (index + 1)
          else index - start
        in
        skip (content + 1)
      else indent
    in
    let key_matches start finish indent key =
      let indent = key_indent start finish indent in
      let key_start = start + indent in
      let candidates = [ key; "\"" ^ key ^ "\""; "'" ^ key ^ "'" ] in
      if
        List.exists
          (fun candidate ->
            let length = String.length candidate in
            key_start + length < finish
            && String.sub source key_start length = candidate
            && source.[key_start + length] = ':')
          candidates
      then Some indent
      else None
    in
    let find_key ~first ~last ~parent_indent ~root ~ordinal key =
      let rec find start count =
        if start >= last then None
        else
          let finish = line_end start in
          let indent = indentation start finish in
          let matched_indent = key_matches start finish indent key in
          let eligible =
            (if root then indent = 0 else indent > parent_indent)
            && Option.is_some matched_indent
          in
          if eligible && count = ordinal then
            let indent = Option.get matched_indent in
            let rec scope_end next =
              if next >= last then last
              else
                let next_finish = line_end next in
                let next_indent = indentation next next_finish in
                let content = next + next_indent in
                if
                  next_finish > content && next_indent <= indent
                  && source.[content] <> '#'
                then next
                else scope_end (min last (next_finish + 1))
            in
            Some
              ( start,
                scope_end (min last (finish + 1)),
                indent )
          else
            find (min last (finish + 1))
              (if eligible then count + 1 else count)
      in
      find first 0
    in
    let rec narrow (first, last, parent_indent) pending_index = function
      | [] ->
          Some
            ( first,
              last,
              Option.value ~default:0 pending_index )
      | token :: rest -> (
          match int_of_string_opt token with
          | Some index -> narrow (first, last, parent_indent) (Some index) rest
          | None -> (
              match
                find_key ~first ~last ~parent_indent ~root:false
                  ~ordinal:(Option.value ~default:0 pending_index)
                  token
              with
              | None -> None
              | Some scope -> narrow scope None rest))
    in
    match pointer_tokens property_path with
    | [] -> None
    | root :: rest -> (
        match
          find_key ~first:0 ~last:frontmatter_end ~parent_indent:(-1)
            ~root:true ~ordinal:0 root
        with
        | None -> None
        | Some scope -> narrow scope None rest)
  in
  let find_text ~first ~last ~ordinal needle =
    let length = String.length needle in
    let rec loop index count =
      if index + length > last then None
      else if String.sub source index length = needle then
        if count = ordinal then Some (index, index + length)
        else loop (index + length) (count + 1)
      else loop (index + 1) count
    in
    if length = 0 then None else loop first 0
  in
  let find_brackets ~first ~last ordinal =
    let rec open_bracket index count =
      if index + 1 >= last then None
      else if source.[index] = '[' && source.[index + 1] = '[' then
        if count = ordinal then close_bracket index (index + 2)
        else open_bracket (index + 2) (count + 1)
      else open_bracket (index + 1) count
    and close_bracket start index =
      if index + 1 >= last then None
      else if source.[index] = ']' && source.[index + 1] = ']' then
        Some (start, index + 2)
      else close_bracket start (index + 1)
    in
    open_bracket first 0
  in
  properties
  |> List.filter_map (fun (property : Property.t) ->
         match property.value with
         | Output.Json.String value -> (
             match parse_property_link_string value with
             | None -> None
             | Some link ->
                 let needle = String.trim value in
                 let byte_start, byte_end =
                   match property_scope property.path with
                   | None -> (0, frontmatter_end)
                   | Some (first, last, ordinal) -> (
                       match find_text ~first ~last ~ordinal needle with
                       | Some range -> range
                       | None ->
                           Option.value ~default:(0, frontmatter_end)
                             (find_brackets ~first ~last ordinal))
                 in
                 Some
                   (make_reference ~path
                      ~origin:
                        (match property.origin with
                        | "inline" -> "inline"
                        | _ -> "frontmatter")
                      ~kind:"property" ~byte_start ~byte_end ~link
                      ~property_path:(Some property.path)
                      ~property_ordinal:(Some property.ordinal) ()))
         | _ -> None)

let collect_opaque ~path ~source blocks =
  let opaque = ref [] in
  let add ~hint (node : Ast.block) contents =
    let byte_start = Position.start_offset node.position in
    let byte_end = Position.end_offset node.position in
    opaque :=
      {
        id = Ids.opaque_content ~document_path:path ~byte_start ~byte_end;
        byte_start;
        byte_end;
        syntax_hint = hint;
        raw_source =
          (match contents with
          | Some text -> text
          | None -> substring source byte_start byte_end);
      }
      :: !opaque
  in
  let rec block (node : Ast.block) =
    match node.value with
    | Code_block { kind = Mermaid; contents; _ } ->
        add ~hint:"mermaid" node (Some contents)
    | Code_block { kind = Math; contents; _ } | Math_block contents ->
        add ~hint:"math" node (Some contents)
    | Code_block { kind = Excalidraw; contents; _ } ->
        add ~hint:"excalidraw" node (Some contents)
    | Html_block contents -> add ~hint:"html" node (Some contents)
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
      let collected = Indexer_ast_collect.blocks document.blocks in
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
        @ property_references ~path ~source ~frontmatter_end:document.body_start
            properties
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
