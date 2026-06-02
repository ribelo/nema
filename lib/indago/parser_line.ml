type t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

let text_without_newline text =
  let len = String.length text in
  if len > 0 && text.[len - 1] = '\n' then
    let len = if len > 1 && text.[len - 2] = '\r' then len - 2 else len - 1 in
    String.sub text 0 len
  else text

let split source =
  let len = String.length source in
  let rec loop offset acc =
    if offset >= len then List.rev acc
    else
      let next =
        match String.index_from_opt source offset '\n' with
        | None -> len
        | Some index -> index + 1
      in
      let text = String.sub source offset (next - offset) in
      loop next ({ text; start_offset = offset; end_offset = next } :: acc)
  in
  if len = 0 then [] else loop 0 []

let is_blank line = String.trim (text_without_newline line.text) = ""
