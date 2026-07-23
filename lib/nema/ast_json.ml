module Json = Output.Json
open Json

let position position =
  Json.Object
    [
      ("start", Json.Int (Position.start_offset position));
      ("end", Int (Position.end_offset position));
    ]

let string_option = function
  | None -> Json.Null
  | Some value -> String value

let task_status = function
  | None -> Json.Null
  | Some Ast.Checked -> String "checked"
  | Some Unchecked -> String "unchecked"
  | Some Cancelled -> String "cancelled"
  | Some (Other marker) -> String (Uchar.to_int marker |> Printf.sprintf "U+%04X")

let rec yaml (node : Ast.yaml) =
  match node.value with
  | Ast.Yaml_null -> Json.Null
  | Yaml_bool value -> Bool value
  | Yaml_number value -> Number value
  | Yaml_date value -> String value
  | Yaml_string value -> String value
  | Yaml_list values -> List (List.map yaml values)
  | Yaml_object fields -> Object (List.map (fun (key, value) -> (key, yaml value)) fields)

let of_frontmatter (frontmatter : Ast.frontmatter) =
  Json.Object
    [
      ("position", position frontmatter.position);
      ("raw", String frontmatter.raw);
      ("fields", Object (List.map (fun (key, value) -> (key, yaml value)) frontmatter.fields));
    ]

let reference (reference : Ast.reference_definition) =
  Json.Object
    [
      ("position", position reference.position);
      ("label", String reference.label);
      ("destination", String reference.destination);
      ("title", string_option reference.title);
    ]

let rec wikilink link =
  Json.Object
    [
      ("target", String link.Ast.target);
      ("heading", string_option link.heading);
      ("block", string_option link.block);
      ( "alias",
        match link.alias with
        | None -> Null
        | Some alias -> List (List.map of_inline alias) );
    ]

and of_inline (inline : Ast.inline) =
  let fields =
    match inline.value with
    | Text text -> [ ("kind", Json.String "text"); ("text", String text) ]
    | Emphasis children ->
        [ ("kind", String "emphasis"); ("children", List (List.map of_inline children)) ]
    | Strong children ->
        [ ("kind", String "strong"); ("children", List (List.map of_inline children)) ]
    | Strikethrough children ->
        [
          ("kind", String "strikethrough");
          ("children", List (List.map of_inline children));
        ]
    | Code_span contents -> [ ("kind", String "code_span"); ("contents", String contents) ]
    | Markdown_link { label; target } ->
        [
          ("kind", String "markdown_link");
          ("label", List (List.map of_inline label));
          ("destination", string_option (Ast.link_destination target));
          ("title", string_option (Ast.link_title target));
        ]
    | Image { alt; target } ->
        [
          ("kind", String "image");
          ("alt", List (List.map of_inline alt));
          ("destination", string_option (Ast.link_destination target));
          ("title", string_option (Ast.link_title target));
        ]
    | Autolink url -> [ ("kind", String "autolink"); ("url", String url) ]
    | Html_inline html -> [ ("kind", String "html_inline"); ("html", String html) ]
    | Soft_break -> [ ("kind", String "soft_break") ]
    | Hard_break -> [ ("kind", String "hard_break") ]
    | Wikilink link -> [ ("kind", String "wikilink"); ("link", wikilink link) ]
    | Embed link -> [ ("kind", String "embed"); ("link", wikilink link) ]
    | Tag tag -> [ ("kind", String "tag"); ("tag", String tag) ]
    | Block_id block_id -> [ ("kind", String "block_id"); ("block_id", String block_id) ]
    | Math_span contents -> [ ("kind", String "math_span"); ("contents", String contents) ]
    | Highlight children ->
        [ ("kind", String "highlight"); ("children", List (List.map of_inline children)) ]
    | Footnote_ref label -> [ ("kind", String "footnote_ref"); ("label", String label) ]
  in
  Object (("position", position inline.position) :: fields)

let code_kind = function
  | Ast.Generic -> "generic"
  | Mermaid -> "mermaid"
  | Math -> "math"
  | Excalidraw -> "excalidraw"

let table_align = function
  | None -> Null
  | Some Ast.Left -> String "left"
  | Some Center -> String "center"
  | Some Right -> String "right"

let table_row = function
  | Ast.Header cells ->
      Object
        [
          ("kind", String "header");
          ("cells", List (List.map (fun cell -> List (List.map of_inline cell)) cells));
        ]
  | Separator alignments ->
      Object
        [
          ("kind", String "separator");
          ("alignments", List (List.map table_align alignments));
        ]
  | Data cells ->
      Object
        [
          ("kind", String "data");
          ("cells", List (List.map (fun cell -> List (List.map of_inline cell)) cells));
        ]

let rec list_item (item : Ast.list_item) =
  Json.Object
    [
      ("position", position item.position);
      ("marker", String item.marker);
      ("task", task_status item.task);
      ("block_id", string_option item.block_id);
      ("content", List (List.map of_inline item.content));
      ("children", List (List.map list_item item.children));
      ("blocks", List (List.map of_block item.blocks));
    ]

and of_block (block : Ast.block) =
  let fields =
    match block.value with
    | Heading { level; content } ->
        [
          ("kind", Json.String "heading");
          ("level", Int level);
          ("content", List (List.map of_inline content));
        ]
    | Paragraph content ->
        [ ("kind", String "paragraph"); ("content", List (List.map of_inline content)) ]
    | Thematic_break -> [ ("kind", String "thematic_break") ]
    | Code_block { fence; info; contents; kind } ->
        [
          ("kind", String "code_fence");
          ("fence", String fence);
          ("info", string_option info);
          ("contents", String contents);
          ("code_kind", String (code_kind kind));
        ]
    | Indented_code_block contents ->
        [ ("kind", String "indented_code"); ("contents", String contents) ]
    | Math_block contents -> [ ("kind", String "math_block"); ("contents", String contents) ]
    | Block_quote contents ->
        [
          ("kind", String "blockquote");
          ("contents", Json.List (List.map of_block contents));
        ]
    | Html_block html -> [ ("kind", String "html_block"); ("html", String html) ]
    | Callout { kind; title; contents } ->
        [
          ("kind", String "callout");
          ("callout_kind", String kind);
          ("title", List (List.map of_inline title));
          ("contents", Json.List (List.map of_block contents));
        ]
    | List items -> [ ("kind", String "list"); ("items", Json.List (List.map list_item items)) ]
    | Footnote_def { label; contents } ->
        [
          ("kind", String "footnote_def");
          ("label", String label);
          ("contents", List (List.map of_block contents));
        ]
    | Table rows ->
        [ ("kind", String "table"); ("rows", List (List.map table_row rows)) ]
    | Link_reference_definition
        (Defined_link_reference { label; destination; title }) ->
        [
          ("kind", String "link_reference_definition");
          ("label", String label);
          ("destination", String destination);
          ("title", string_option title);
        ]
    | Link_reference_definition Malformed_link_reference ->
        [
          ("kind", String "link_reference_definition");
          ("label", Null);
          ("destination", Null);
          ("title", Null);
        ]
  in
  Object
    ([
       ("position", position block.position);
       ("block_id", string_option block.block_id);
     ]
    @ fields)

let of_document (document : Ast.document) =
  Json.Object
    [
      ("position", position document.position);
      ("body_start", Int document.body_start);
      ( "frontmatter",
        match document.frontmatter with None -> Null | Some frontmatter -> of_frontmatter frontmatter
      );
      ("references", List (List.map reference document.references));
      ("blocks", List (List.map of_block document.blocks));
      ("diagnostics", List []);
    ]
