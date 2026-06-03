type indexed_section = {
  section_id : string;
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  parent_id : string option;
}

val build :
  ?body_start:int -> note_id:string -> source:string -> Ast.block list -> indexed_section list
