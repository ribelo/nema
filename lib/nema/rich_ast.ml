type span = Position.t

type yaml = Ast.yaml = {
  position : Position.t;
  value : yaml_value;
}

and yaml_value = Ast.yaml_value =
  | Yaml_null
  | Yaml_bool of bool
  | Yaml_number of string
  | Yaml_date of string
  | Yaml_string of string
  | Yaml_list of yaml list
  | Yaml_object of (string * yaml) list

type frontmatter = Ast.frontmatter = {
  position : Position.t;
  raw : string;
  fields : (string * yaml) list;
}

type link_reference = {
  label : string option;
  destination : string option;
  title : string option;
}

type wikilink = {
  target : string;
  heading : string option;
  block : string option;
  alias : inline list option;
}

and link = {
  label : inline list;
  destination : string option;
  title : string option;
  reference_label : string option;
}

and inline = {
  span : span;
  value : inline_value;
}

and inline_value =
  | Text of string
  | Soft_break
  | Hard_break
  | Code_span of string
  | Emphasis of inline list
  | Strong of inline list
  | Link of link
  | Image of link
  | Autolink of { link : string; is_email : bool }
  | Html_inline of string
  | Strikethrough of inline list
  | Math_span of { display : bool; tex : string }
  | Wikilink of wikilink
  | Embed of wikilink
  | Tag of string
  | Block_id of string
  | Highlight of inline list
  | Footnote_ref of string

type list_kind =
  | Bullet of char
  | Ordered of { start : int; delimiter : char }

type task_status =
  | Checked
  | Unchecked
  | Cancelled
  | Other of Uchar.t

type table_align = Left | Center | Right

type table_cell = inline list

type table_row =
  | Header of table_cell list
  | Separator of table_align option list
  | Data of table_cell list

type block = {
  span : span;
  block_id : string option;
  value : block_value;
}

and list_item = {
  span : span;
  marker : string;
  task : task_status option;
  blocks : block list;
}

and code_block = {
  info : string option;
  contents : string;
  fenced : bool;
}

and block_value =
  | Blocks of block list
  | Paragraph of inline list
  | Heading of { level : int; content : inline list }
  | Thematic_break
  | Code_block of code_block
  | Math_block of code_block
  | Html_block of string
  | Block_quote of block list
  | Callout of { kind : string; title : inline list; contents : block list }
  | List of { kind : list_kind; tight : bool; items : list_item list }
  | Table of table_row list
  | Footnote_def of { label : string; contents : block list }
  | Link_reference_definition of link_reference

type document = {
  span : span;
  frontmatter : frontmatter option;
  body_start : int;
  blocks : block list;
}
