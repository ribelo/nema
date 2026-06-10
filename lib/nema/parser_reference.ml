type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

let normalize_label label = label |> String.trim |> Unicode_string.lowercase

let lookup definitions label =
  let label = normalize_label label in
  definitions
  |> List.find_map (fun (definition : Ast.reference_definition) ->
         if String.equal (normalize_label definition.label) label then
           Some (definition.destination, definition.title)
         else None)

(* Parse the title following a link destination. [text] must start with a title
   delimiter (double quote, single quote, or open paren). Returns the unescaped
   title content, handling backslash escapes and (for parenthesised titles)
   nested parens. *)
let parse_title text =
  let len = String.length text in
  let opener = text.[0] in
  let closer = match opener with '(' -> ')' | other -> other in
  let buffer = Buffer.create len in
  let rec loop index depth =
    if index >= len then None
    else if text.[index] = '\\' && index + 1 < len then (
      Buffer.add_char buffer text.[index + 1];
      loop (index + 2) depth)
    else if opener = '(' && text.[index] = '(' then (
      Buffer.add_char buffer '(';
      loop (index + 1) (depth + 1))
    else if opener = '(' && text.[index] = ')' && depth > 0 then (
      Buffer.add_char buffer ')';
      loop (index + 1) (depth - 1))
    else if text.[index] = closer then Some (Buffer.contents buffer)
    else (
      Buffer.add_char buffer text.[index];
      loop (index + 1) depth)
  in
  loop 1 0

let parse_target text =
  let text = String.trim text in
  let len = String.length text in
  if len = 0 then ("", None)
  else
    let dest_end =
      if text.[0] = '<' then
        match String.index_opt text '>' with
        | Some close -> close + 1
        | None -> len
      else
        let rec scan index =
          if index >= len then len
          else
            match text.[index] with
            | ' ' | '\t' -> index
            | '\\' when index + 1 < len -> scan (index + 2)
            | _ -> scan (index + 1)
        in
        scan 0
    in
    let destination = String.sub text 0 dest_end in
    let rest = String.sub text dest_end (len - dest_end) |> String.trim in
    if rest = "" then (destination, None)
    else
      match rest.[0] with
      | '"' | '\'' | '(' -> (
          match parse_title rest with
          | Some title -> (destination, Some title)
          | None -> (String.trim text, None))
      | _ -> (String.trim text, None)

let strip_angle_destination destination =
  let len = String.length destination in
  if len >= 2 && destination.[0] = '<' && destination.[len - 1] = '>' then
    String.sub destination 1 (len - 2)
  else destination

let definition line =
  let raw = Parser_line.text_without_newline line.text in
  (* A link reference definition may be indented up to three spaces; four or
     more leading spaces is an indented code block, not a definition. *)
  let indent =
    let rec count i = if i < String.length raw && raw.[i] = ' ' then count (i + 1) else i in
    count 0
  in
  if indent >= 4 then None
  else
    let text = String.sub raw indent (String.length raw - indent) in
    if String.length text >= 4 && text.[0] = '[' && text.[1] <> '^' then
      match String.index_opt text ']' with
      | Some close when close + 1 < String.length text && text.[close + 1] = ':' ->
          let label = String.sub text 1 (close - 1) |> String.trim in
          let rest =
            String.sub text (close + 2) (String.length text - close - 2)
            |> String.trim
          in
          if label = "" || rest = "" then None
          else
            let destination, title = parse_target rest in
            Some
              {
                Ast.position =
                  Position.unsafe_make ~start_offset:line.start_offset
                    ~end_offset:line.end_offset;
                label;
                destination = strip_angle_destination destination;
                title;
              }
      | _ -> None
    else None

let collect lines = List.filter_map definition lines
