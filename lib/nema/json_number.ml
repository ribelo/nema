let trim_leading_zeroes value =
  let rec first index =
    if index >= String.length value then String.length value
    else if value.[index] = '0' then first (index + 1)
    else index
  in
  let index = first 0 in
  if index = String.length value then "0"
  else String.sub value index (String.length value - index)

let compare_magnitude left right =
  let left = trim_leading_zeroes left in
  let right = trim_leading_zeroes right in
  let by_length = Int.compare (String.length left) (String.length right) in
  if by_length <> 0 then by_length else String.compare left right

let add_magnitude left right =
  let left_index = ref (String.length left - 1) in
  let right_index = ref (String.length right - 1) in
  let carry = ref 0 in
  let out = Buffer.create (max (String.length left) (String.length right) + 1) in
  while !left_index >= 0 || !right_index >= 0 || !carry <> 0 do
    let digit text index =
      if index < 0 then 0 else Char.code text.[index] - Char.code '0'
    in
    let sum = digit left !left_index + digit right !right_index + !carry in
    Buffer.add_char out (Char.chr (Char.code '0' + (sum mod 10)));
    carry := sum / 10;
    decr left_index;
    decr right_index
  done;
  Buffer.contents out |> String.to_seq |> List.of_seq |> List.rev
  |> List.to_seq |> String.of_seq

let subtract_magnitude left right =
  let left_index = ref (String.length left - 1) in
  let right_index = ref (String.length right - 1) in
  let borrow = ref 0 in
  let out = Buffer.create (String.length left) in
  while !left_index >= 0 do
    let left_digit = Char.code left.[!left_index] - Char.code '0' - !borrow in
    let right_digit =
      if !right_index < 0 then 0
      else Char.code right.[!right_index] - Char.code '0'
    in
    let digit, next_borrow =
      if left_digit < right_digit then (left_digit + 10 - right_digit, 1)
      else (left_digit - right_digit, 0)
    in
    Buffer.add_char out (Char.chr (Char.code '0' + digit));
    borrow := next_borrow;
    decr left_index;
    decr right_index
  done;
  Buffer.contents out |> String.to_seq |> List.of_seq |> List.rev
  |> List.to_seq |> String.of_seq |> trim_leading_zeroes

let signed_decimal text =
  let negative, magnitude =
    if String.starts_with ~prefix:"-" text then
      (true, String.sub text 1 (String.length text - 1))
    else if String.starts_with ~prefix:"+" text then
      (false, String.sub text 1 (String.length text - 1))
    else (false, text)
  in
  if
    magnitude = ""
    || not (String.for_all (function '0' .. '9' -> true | _ -> false) magnitude)
  then Error "invalid JSON number exponent"
  else
    let magnitude = trim_leading_zeroes magnitude in
    Ok ((if magnitude = "0" then false else negative), magnitude)

let add_signed_small (negative, magnitude) delta =
  if delta = 0 then (negative, magnitude)
  else
    let delta_negative = delta < 0 in
    let delta_magnitude = string_of_int (abs delta) in
    if negative = delta_negative then
      (negative, add_magnitude magnitude delta_magnitude)
    else
      match compare_magnitude magnitude delta_magnitude with
      | 0 -> (false, "0")
      | value when value > 0 ->
          (negative, subtract_magnitude magnitude delta_magnitude)
      | _ ->
          (delta_negative, subtract_magnitude delta_magnitude magnitude)

let canonical text =
  let mantissa, exponent =
    match String.index_opt text 'e' with
    | Some index ->
        ( String.sub text 0 index,
          String.sub text (index + 1) (String.length text - index - 1) )
    | None -> (
        match String.index_opt text 'E' with
        | Some index ->
            ( String.sub text 0 index,
              String.sub text (index + 1) (String.length text - index - 1) )
        | None -> (text, "0"))
  in
  let negative, mantissa =
    if String.starts_with ~prefix:"-" mantissa then
      (true, String.sub mantissa 1 (String.length mantissa - 1))
    else (false, mantissa)
  in
  let integer, fraction =
    match String.split_on_char '.' mantissa with
    | [ integer ] -> (integer, "")
    | [ integer; fraction ] -> (integer, fraction)
    | _ -> ("", "")
  in
  let valid_integer =
    integer = "0"
    || (integer <> "" && integer.[0] >= '1' && integer.[0] <= '9'
       && String.for_all (function '0' .. '9' -> true | _ -> false) integer)
  in
  let has_decimal_point = String.contains mantissa '.' in
  if
    not valid_integer
    || (has_decimal_point && fraction = "")
    || not
         (String.for_all (function '0' .. '9' -> true | _ -> false) fraction)
  then Error "invalid JSON number"
  else
    match signed_decimal exponent with
    | Error _ as error -> error
    | Ok exponent ->
        let digits = trim_leading_zeroes (integer ^ fraction) in
        if digits = "0" then Ok "0"
        else
          let rec trim_trailing digits count =
            let last = String.length digits - 1 in
            if last >= 0 && digits.[last] = '0' then
              trim_trailing (String.sub digits 0 last) (count + 1)
            else (digits, count)
          in
          let digits, trailing = trim_trailing digits 0 in
          let adjustment = trailing - String.length fraction in
          let exponent_negative, exponent_magnitude =
            add_signed_small exponent adjustment
          in
          let sign = if negative then "-" else "" in
          if exponent_magnitude = "0" then Ok (sign ^ digits)
          else
            Ok
              (sign ^ digits ^ "e"
             ^ (if exponent_negative then "-" else "")
             ^ exponent_magnitude)
