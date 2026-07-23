type positioned = { position : Position.t }

type yaml = {
  position : Position.t;
  value : yaml_value;
}

and yaml_value =
  | Yaml_null
  | Yaml_bool of bool
  | Yaml_number of string
  | Yaml_date of string
  | Yaml_string of string
  | Yaml_list of yaml list
  | Yaml_object of (string * yaml) list

type frontmatter = {
  position : Position.t;
  raw : string;
  fields : (string * yaml) list;
}

type reference_definition = {
  position : Position.t;
  label : string;
  destination : string;
  title : string option;
}

type wikilink = {
  target : string;
  heading : string option;
  block : string option;
  alias : inline list option;
}

and link_target =
  | Direct of { destination : string; title : string option }
  | Resolved_reference of {
      label : string;
      destination : string;
      title : string option;
    }
  | Unresolved_reference of string
  | Unresolved_inline

and inline = {
  position : Position.t;
  value : inline_value;
}

and inline_value =
  | Text of string
  | Emphasis of inline list
  | Strong of inline list
  | Strikethrough of inline list
  | Code_span of string
  | Markdown_link of { label : inline list; target : link_target }
  | Image of { alt : inline list; target : link_target }
  | Autolink of string
  | Html_inline of string
  | Soft_break
  | Hard_break
  | Wikilink of wikilink
  | Embed of wikilink
  | Tag of string
  | Block_id of string
  | Math_span of string
  | Highlight of inline list
  | Footnote_ref of string

type code_kind = Generic | Mermaid | Math | Excalidraw
type table_align = Left | Center | Right
type table_row = Header of inline list list | Separator of table_align option list | Data of inline list list
type task_status = Checked | Unchecked | Cancelled | Other of Uchar.t
type link_reference =
  | Defined_link_reference of {
      label : string;
      destination : string;
      title : string option;
    }
  | Malformed_link_reference

let link_destination = function
  | Direct { destination; _ } | Resolved_reference { destination; _ } ->
      Some destination
  | Unresolved_reference _ | Unresolved_inline -> None

let link_title = function
  | Direct { title; _ } | Resolved_reference { title; _ } -> title
  | Unresolved_reference _ | Unresolved_inline -> None


type list_item = {
  position : Position.t;
  marker : string;
  task : task_status option;
  block_id : string option;
  content : inline list;
  children : list_item list;
  blocks : block list;
}

and block = {
  position : Position.t;
  block_id : string option;
  value : block_value;
}

and block_value =
  | Heading of { level : int; content : inline list }
  | Paragraph of inline list
  | Thematic_break
  | Code_block of { fence : string; info : string option; contents : string; kind : code_kind }
  | Indented_code_block of string
  | Math_block of string
  | Block_quote of block list
  | Html_block of string
  | Callout of { kind : string; title : inline list; contents : block list }
  | List of list_item list
  | Footnote_def of { label : string; contents : block list }
  | Table of table_row list
  | Link_reference_definition of link_reference

type document = {
  position : Position.t;
  frontmatter : frontmatter option;
  body_start : int;
  references : reference_definition list;
  blocks : block list;
}

let rec equal_list equal left right =
  match (left, right) with
  | [], [] -> true
  | left :: left_rest, right :: right_rest ->
      equal left right && equal_list equal left_rest right_rest
  | _ -> false

let equal_pair equal_value (left_key, left_value) (right_key, right_value) =
  String.equal left_key right_key && equal_value left_value right_value

let rec equal_yaml (left : yaml) (right : yaml) =
  match (left.value, right.value) with
  | Yaml_null, Yaml_null -> true
  | Yaml_bool left, Yaml_bool right -> Bool.equal left right
  | Yaml_number left, Yaml_number right -> String.equal left right
  | Yaml_date left, Yaml_date right -> String.equal left right
  | Yaml_string left, Yaml_string right -> String.equal left right
  | Yaml_list left, Yaml_list right -> equal_list equal_yaml left right
  | Yaml_object left, Yaml_object right -> equal_list (equal_pair equal_yaml) left right
  | _ -> false

let equal_frontmatter left right =
  String.equal left.raw right.raw
  && equal_list (equal_pair equal_yaml) left.fields right.fields

let equal_option equal left right =
  match (left, right) with
  | None, None -> true
  | Some left, Some right -> equal left right
  | _ -> false

let equal_link_target left right =
  match (left, right) with
  | Direct left, Direct right ->
      String.equal left.destination right.destination
      && equal_option String.equal left.title right.title
  | Resolved_reference left, Resolved_reference right ->
      String.equal left.label right.label
      && String.equal left.destination right.destination
      && equal_option String.equal left.title right.title
  | Unresolved_reference left, Unresolved_reference right ->
      String.equal left right
  | Unresolved_inline, Unresolved_inline -> true
  | _ -> false

let equal_reference_definition (left : reference_definition)
    (right : reference_definition) =
  String.equal left.label right.label
  && String.equal left.destination right.destination
  && equal_option String.equal left.title right.title

let rec equal_wikilink left right =
  String.equal left.target right.target
  && equal_option String.equal left.heading right.heading
  && equal_option String.equal left.block right.block
  && equal_option (equal_list equal_inline) left.alias right.alias

and equal_inline (left : inline) (right : inline) =
  equal_inline_value left.value right.value

and equal_inline_value (left : inline_value) (right : inline_value) =
  match (left, right) with
  | Text left, Text right -> String.equal left right
  | Emphasis left, Emphasis right -> equal_list equal_inline left right
  | Strong left, Strong right -> equal_list equal_inline left right
  | Strikethrough left, Strikethrough right -> equal_list equal_inline left right
  | Code_span left, Code_span right -> String.equal left right
  | Markdown_link left, Markdown_link right ->
      equal_list equal_inline left.label right.label
      && equal_link_target left.target right.target
  | Image left, Image right ->
      equal_list equal_inline left.alt right.alt
      && equal_link_target left.target right.target
  | Autolink left, Autolink right -> String.equal left right
  | Html_inline left, Html_inline right -> String.equal left right
  | Soft_break, Soft_break | Hard_break, Hard_break -> true
  | Wikilink left, Wikilink right -> equal_wikilink left right
  | Embed left, Embed right -> equal_wikilink left right
  | Tag left, Tag right -> String.equal left right
  | Block_id left, Block_id right -> String.equal left right
  | Math_span left, Math_span right -> String.equal left right
  | Highlight left, Highlight right -> equal_list equal_inline left right
  | Footnote_ref left, Footnote_ref right -> String.equal left right
  | _ -> false

let equal_code_kind left right =
  match (left, right) with
  | Generic, Generic | Mermaid, Mermaid | Math, Math | Excalidraw, Excalidraw -> true
  | _ -> false

let rec equal_list_item left right =
  String.equal left.marker right.marker
  && equal_option equal_task_status left.task right.task
  && equal_option String.equal left.block_id right.block_id
  && equal_list equal_inline left.content right.content
  && equal_list equal_list_item left.children right.children
  && equal_list equal_block left.blocks right.blocks

and equal_block (left : block) (right : block) =
  equal_option String.equal left.block_id right.block_id
  && equal_block_value left.value right.value

and equal_block_value (left : block_value) (right : block_value) =
  match (left, right) with
  | Heading left, Heading right ->
      Int.equal left.level right.level && equal_list equal_inline left.content right.content
  | Paragraph left, Paragraph right -> equal_list equal_inline left right
  | Thematic_break, Thematic_break -> true
  | Code_block left, Code_block right ->
      String.equal left.fence right.fence
      && equal_option String.equal left.info right.info
      && String.equal left.contents right.contents
      && equal_code_kind left.kind right.kind
  | Indented_code_block left, Indented_code_block right -> String.equal left right
  | Math_block left, Math_block right -> String.equal left right
  | Block_quote left, Block_quote right -> equal_list equal_block left right
  | Html_block left, Html_block right -> String.equal left right
  | Callout left, Callout right ->
      String.equal left.kind right.kind
      && equal_list equal_inline left.title right.title
      && equal_list equal_block left.contents right.contents
  | List left, List right -> equal_list equal_list_item left right
  | Footnote_def left, Footnote_def right ->
      String.equal left.label right.label && equal_list equal_block left.contents right.contents
  | Table left, Table right -> equal_list equal_table_row left right
  | ( Link_reference_definition (Defined_link_reference left),
      Link_reference_definition (Defined_link_reference right) ) ->
      String.equal left.label right.label
      && String.equal left.destination right.destination
      && equal_option String.equal left.title right.title
  | ( Link_reference_definition Malformed_link_reference,
      Link_reference_definition Malformed_link_reference ) ->
      true
  | _ -> false

and equal_table_row left right =
  match (left, right) with
  | Header left, Header right | Data left, Data right ->
      equal_list (equal_list equal_inline) left right
  | Separator left, Separator right ->
      equal_list (equal_option equal_table_align) left right
  | _ -> false

and equal_table_align left right =
  match (left, right) with
  | Left, Left | Center, Center | Right, Right -> true
  | _ -> false

and equal_task_status left right =
  match (left, right) with
  | Checked, Checked | Unchecked, Unchecked | Cancelled, Cancelled -> true
  | Other left, Other right -> Uchar.equal left right
  | _ -> false

let equal_document left right =
  equal_option equal_frontmatter left.frontmatter right.frontmatter
  && Int.equal left.body_start right.body_start
  && equal_list equal_reference_definition left.references right.references
  && equal_list equal_block left.blocks right.blocks
