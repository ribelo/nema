let word_slug text =
  let text = Unicode_string.lowercase text in
  let buffer = Buffer.create (String.length text) in
  let add_dash () =
    if Buffer.length buffer > 0 then
      let last = Buffer.nth buffer (Buffer.length buffer - 1) in
      if last <> '-' then Buffer.add_char buffer '-'
  in
  Uutf.String.fold_utf_8
    (fun () _ -> function
      | `Uchar uchar ->
          (match Uucp.Gc.general_category uchar with
           | `Ll | `Lu | `Lt | `Lm | `Lo  (* letters *)
           | `Nd | `Nl | `No                (* numbers *)
           | `Mn | `Mc | `Me ->              (* combining marks *)
               Uutf.Buffer.add_utf_8 buffer uchar
           | _ -> add_dash ())
      | `Malformed _ -> add_dash ())
    () text;
  let text = Buffer.contents buffer in
  let len = String.length text in
  if len > 0 && text.[len - 1] = '-' then String.sub text 0 (len - 1)
  else text

let filename text =
  match word_slug text with
  | "" -> "note"
  | slug -> slug

let heading text = word_slug text
