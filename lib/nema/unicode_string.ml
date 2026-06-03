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
