let normalize text =
  let n = Uunf.create `NFC in
  let buf = Buffer.create (String.length text) in
  let rec add v =
    match Uunf.add n v with
    | `Await -> ()
    | `Uchar u -> Uutf.Buffer.add_utf_8 buf u; add `Await
    | `End -> ()
  in
  Uutf.String.fold_utf_8
    (fun () _ -> function
      | `Uchar u -> add (`Uchar u)
      | `Malformed bytes -> Buffer.add_string buf bytes)
    () text;
  add `End;
  Buffer.contents buf

let display_width text =
  Uutf.String.fold_utf_8
    (fun acc _ -> function
      | `Uchar uchar -> (
          match Uucp.Break.tty_width_hint uchar with
          | -1 -> acc
          | 0 -> acc
          | 2 -> acc + 2
          | _ -> acc + 1)
      | `Malformed bytes -> acc + String.length bytes)
    0 text

let lowercase text =
  let buffer = Buffer.create (String.length text) in
  Uutf.String.fold_utf_8
    (fun () _ -> function
      | `Uchar uchar -> (
          match Uucp.Case.Map.to_lower uchar with
          | `Self -> Uutf.Buffer.add_utf_8 buffer uchar
          | `Uchars uchars ->
              List.iter (Uutf.Buffer.add_utf_8 buffer) uchars)
      | `Malformed bytes -> Buffer.add_string buffer bytes)
    () text;
  Buffer.contents buffer

let casefold text =
  let buffer = Buffer.create (String.length text) in
  Uutf.String.fold_utf_8
    (fun () _ -> function
      | `Uchar uchar -> (
          match Uucp.Case.Fold.fold uchar with
          | `Self -> Uutf.Buffer.add_utf_8 buffer uchar
          | `Uchars uchars ->
              List.iter (Uutf.Buffer.add_utf_8 buffer) uchars)
      | `Malformed bytes -> Buffer.add_string buffer bytes)
    () text;
  normalize (Buffer.contents buffer)
