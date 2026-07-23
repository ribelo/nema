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

val link_destination : link_target -> string option
val link_title : link_target -> string option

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

val equal_yaml : yaml -> yaml -> bool
val equal_frontmatter : frontmatter -> frontmatter -> bool
val equal_inline : inline -> inline -> bool
val equal_block : block -> block -> bool
val equal_document : document -> document -> bool
