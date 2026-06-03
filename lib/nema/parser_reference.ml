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

let unquote_title text =
  let text = String.trim text in
  let len = String.length text in
  if len >= 2 then
    match (text.[0], text.[len - 1]) with
    | '"', '"' | '\'', '\'' -> Some (String.sub text 1 (len - 2))
    | '(', ')' -> Some (String.sub text 1 (len - 2))
    | _ -> None
  else None

let parse_target text =
  let text = String.trim text in
  let len = String.length text in
  let title_start =
    if len >= 2 then
      match text.[len - 1] with
      | '"' -> String.rindex_from_opt text (len - 2) '"'
      | '\'' -> String.rindex_from_opt text (len - 2) '\''
      | ')' -> String.rindex_from_opt text (len - 2) '('
      | _ -> None
    else None
  in
  match title_start with
  | Some index when index > 0 && text.[index - 1] = ' ' ->
      let destination = String.sub text 0 (index - 1) |> String.trim in
      let title = String.sub text index (len - index) in
      (destination, unquote_title title)
  | _ -> (text, None)

let strip_angle_destination destination =
  let len = String.length destination in
  if len >= 2 && destination.[0] = '<' && destination.[len - 1] = '>' then
    String.sub destination 1 (len - 2)
  else destination

let definition line =
  let text = Parser_line.text_without_newline line.text in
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
