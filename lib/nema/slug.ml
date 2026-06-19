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

(* inv-n9xe: a leading Zettelkasten timestamp (`YYYYMMDDHHMM-`, per inv-n1go) is
   filesystem-only ordering, not note identity. `clean_stem` strips it from a
   filename stem so a note stored as `202606191451-nbis.md` has the canonical id
   `nbis` and resolves `[[nbis]]`. Any `-<n>` disambiguation suffix survives. *)
let is_zettel_timestamp_prefix name =
  String.length name >= 13
  &&
  let rec digits i =
    if i >= 12 then true
    else match name.[i] with '0' .. '9' -> digits (i + 1) | _ -> false
  in
  digits 0 && name.[12] = '-'

let clean_stem name =
  if is_zettel_timestamp_prefix name then
    String.sub name 13 (String.length name - 13)
  else name
