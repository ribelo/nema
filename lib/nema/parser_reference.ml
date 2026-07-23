type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

(* Find the first occurrence of [ch] in [text] from position [start], skipping
   backslash-escaped characters (\X). *) 
let find_unescaped text start ch : int option =
  let len = String.length text in
  let rec loop index =
    if index >= len then None
    else if text.[index] = '\\' && index + 1 < len then loop (index + 2)
    else if text.[index] = ch then Some index
    else loop (index + 1)
  in
  loop start

let find_label_close text open_index =
  let len = String.length text in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
      | '[' -> loop (depth + 1) (index + 1)
      | ']' when depth = 0 -> Some index
      | ']' -> loop (depth - 1) (index + 1)
      | _ -> loop depth (index + 1)
  in
  loop 0 (open_index + 1)

let unescape_scalar text =
  let len = String.length text in
  if not (String.contains text '\\') then text
  else
    let buffer = Buffer.create len in
    let rec loop index =
      if index >= len then Buffer.contents buffer
      else if text.[index] = '\\' && index + 1 < len then (
        Buffer.add_char buffer text.[index + 1];
        loop (index + 2))
      else (
        Buffer.add_char buffer text.[index];
        loop (index + 1))
    in
    loop 0

let normalize_label label =
  let label = label |> unescape_scalar |> String.trim in
  let len = String.length label in
  let buffer = Buffer.create len in
  let rec loop index in_space =
    if index >= len then Buffer.contents buffer
    else
      match label.[index] with
      | ' ' | '\t' | '\n' | '\r' ->
          if in_space then loop (index + 1) true
          else (
            Buffer.add_char buffer ' ';
            loop (index + 1) true)
      | ch ->
          Buffer.add_char buffer ch;
          loop (index + 1) false
  in
  loop 0 false |> Unicode_string.lowercase

let lookup definitions label =
  let label = normalize_label label in
  definitions
  |> List.find_map (fun (definition : Ast.reference_definition) ->
         if String.equal (normalize_label definition.label) label then
           Some (definition.destination, definition.title)
         else None)

(* Parse the title following a link destination. [text] must start with a title
   delimiter (double quote, single quote, or open paren). Returns the unescaped
   title content and the consumed length (index after the closing delimiter),
   handling backslash escapes and (for parenthesised titles) nested parens. *)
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
    else if text.[index] = closer then Some (Buffer.contents buffer, index + 1)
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
        match find_unescaped text 1 '>' with
        | Some close
          when not
                 (String.exists
                    (function '\n' | '\r' -> true | _ -> false)
                    (String.sub text 1 (close - 1))) ->
            close + 1
        | None -> len
        | Some _ -> len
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
          | Some (title, _consumed) -> (destination, Some title)
          | None -> (String.trim text, None))
      | _ -> (String.trim text, None)

(* Strict variant used by inline link parser: returns [None] when trailing
   garbage follows a valid destination/title, so the inline parser can fall
   back to literal text instead of silently dropping bytes. *)
let parse_target_strict text =
  let text = String.trim text in
  let len = String.length text in
  if len = 0 then Some ("", None)
  else if
    text.[0] = '<'
    &&
    match find_unescaped text 1 '>' with
    | Some close ->
        String.exists
          (function '\n' | '\r' -> true | _ -> false)
          (String.sub text 1 (close - 1))
    | None -> false
  then None
  else
    let dest_end =
      if text.[0] = '<' then
        match find_unescaped text 1 '>' with
        | Some close
          when not
                 (String.exists
                    (function '\n' | '\r' -> true | _ -> false)
                    (String.sub text 1 (close - 1))) ->
            close + 1
        | Some _ | None -> len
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
    if rest = "" then Some (destination, None)
    else
      match rest.[0] with
      | '"' | '\'' | '(' -> (
          match parse_title rest with
          | Some (title, consumed) when consumed = String.length rest ->
              Some (destination, Some title)
          | _ -> None)
      | _ -> None

let strip_angle_destination destination =
  let len = String.length destination in
  if len >= 2 && destination.[0] = '<' && destination.[len - 1] = '>' then
    String.sub destination 1 (len - 2) |> unescape_scalar
  else unescape_scalar destination

let count_indent text =
  let rec count i = if i < String.length text && text.[i] = ' ' then count (i + 1) else i in
  count 0

let is_title_continuation_line line =
  let raw = Parser_line.text_without_newline line.text in
  let indent = count_indent raw in
  if indent >= 1 && indent <= 3 then
    let trimmed =
      String.sub raw indent (String.length raw - indent) |> String.trim
    in
    if trimmed <> "" then
      match trimmed.[0] with
      | '"' | '\'' | '(' -> (
          match parse_title trimmed with
          | Some _ -> true
          | None -> false)
      | _ -> false
    else false
  else false

let definition line =
  let raw = Parser_line.text_without_newline line.text in
  (* A link reference definition may be indented up to three spaces; four or
     more leading spaces is an indented code block, not a definition. *)
  let indent = count_indent raw in
  if indent >= 4 then None
  else
    let text = String.sub raw indent (String.length raw - indent) in
    if String.length text >= 4 && text.[0] = '[' && text.[1] <> '^' then
      match (find_label_close text 0 : int option) with
      | Some close ->
          if close + 1 < String.length text && text.[close + 1] = ':' then
            let label =
              String.sub text 1 (close - 1) |> unescape_scalar |> String.trim
            in
            let rest =
              String.sub text (close + 2) (String.length text - close - 2)
              |> String.trim
            in
            if label = "" || rest = "" then None
            else
              match parse_target_strict rest with
              | None -> None
              | Some (destination, title) ->
                  Some
                    {
                      Ast.position =
                        Position.unsafe_make ~start_offset:line.start_offset
                          ~end_offset:line.end_offset;
                      label;
                      destination = strip_angle_destination destination;
                      title;
                    }
          else None
      | None -> None
    else None

let collect lines =
  let rec loop acc (pending_def : Ast.reference_definition option) = function
    | [] ->
        (match pending_def with
         | Some def -> List.rev (def :: acc)
         | None -> List.rev acc)
    | line :: rest ->
        (match pending_def with
         | Some def ->
             (* Try to attach a title continuation to the pending definition. *)
             if is_title_continuation_line line then
               let raw = Parser_line.text_without_newline line.text in
               let indent = count_indent raw in
               let trimmed =
                 String.sub raw indent (String.length raw - indent) |> String.trim
               in
               match parse_title trimmed with
               | Some (title, _consumed) ->
                   let def_with_title =
                     { def with Ast.title = Some title }
                   in
                   loop acc (Some def_with_title) rest
               | None ->
                   (* Not a valid title, commit pending and reprocess this line. *)
                   loop (def :: acc) (definition line) rest
             else
               (* Not a title continuation, commit pending def. *)
               loop (def :: acc) (definition line) rest
         | None ->
             match definition line with
             | None -> loop acc None rest
             | Some def when def.Ast.title <> None ->
                 (* Definition already has a title, commit immediately. *)
                 loop (def :: acc) None rest
             | Some def ->
                 (* Definition lacks a title; keep pending for possible continuation. *)
                 loop acc (Some def) rest)
  in
  loop [] None lines
