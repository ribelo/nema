let word_slug text =
  let text = Unicode_string.lowercase text in
  let buffer = Buffer.create (String.length text) in
  let add_dash () =
    if Buffer.length buffer > 0 then
      let last = Buffer.nth buffer (Buffer.length buffer - 1) in
      if last <> '-' then Buffer.add_char buffer '-'
  in
  String.iter
    (function
      | 'A' .. 'Z' as ch -> Buffer.add_char buffer (Char.lowercase_ascii ch)
      | 'a' .. 'z' | '0' .. '9' as ch -> Buffer.add_char buffer ch
      | ch when Char.code ch >= 0x80 -> Buffer.add_char buffer ch
      | _ -> add_dash ())
    text;
  let text = Buffer.contents buffer in
  let len = String.length text in
  if len > 0 && text.[len - 1] = '-' then String.sub text 0 (len - 1)
  else text

let filename text =
  match word_slug text with
  | "" -> "note"
  | slug -> slug

let heading text = word_slug text
