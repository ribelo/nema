let now_unix () = Unix.gettimeofday ()

let to_rfc3339 t =
  let thousand = 1_000L in
  let total_millis = Int64.of_float (floor (t *. 1000.)) in
  let seconds = Int64.div total_millis thousand in
  let remainder = Int64.rem total_millis thousand in
  let seconds, millis =
    if remainder < 0L then
      (Int64.sub seconds 1L, Int64.add remainder thousand)
    else (seconds, remainder)
  in
  let tm = Unix.gmtime (Int64.to_float seconds) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ" (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min
    tm.Unix.tm_sec (Int64.to_int millis)

let to_rfc3339_micros micros =
  let million = 1_000_000L in
  let seconds = Int64.div micros million in
  let remainder = Int64.rem micros million in
  let seconds, remainder =
    if remainder < 0L then
      (Int64.sub seconds 1L, Int64.add remainder million)
    else (seconds, remainder)
  in
  let tm = Unix.gmtime (Int64.to_float seconds) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%06LdZ"
    (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
    tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec remainder

let of_rfc3339 text =
  let invalid () = Error ("invalid RFC 3339 timestamp: " ^ text) in
  let length = String.length text in
  if length < 20 then invalid ()
  else
    let digit i =
      let char = text.[i] in
      if char >= '0' && char <= '9' then Some (Char.code char - Char.code '0')
      else None
    in
    let number start count =
      let rec loop index value =
        if index = start + count then Some value
        else
          match digit index with
          | None -> None
          | Some value_at_index -> loop (index + 1) ((value * 10) + value_at_index)
      in
      loop start 0
    in
    let zone_start =
      if text.[length - 1] = 'Z' || text.[length - 1] = 'z' then Some (length - 1)
      else if
        length >= 25 && String.sub text (length - 6) 6 = "+00:00"
      then Some (length - 6)
      else None
    in
    let punctuation_valid zone_start =
      text.[4] = '-'
      && text.[7] = '-'
      && (text.[10] = 'T' || text.[10] = 't')
      && text.[13] = ':'
      && text.[16] = ':'
      && (zone_start = 19 || (zone_start > 20 && text.[19] = '.'))
    in
    match zone_start with
    | None -> invalid ()
    | Some zone_start when not (punctuation_valid zone_start) -> invalid ()
    | Some zone_start ->
      let fraction =
        if zone_start = 19 then Some 0.
        else
          let rec loop index scale value =
            if index = zone_start then Some value
            else
              match digit index with
              | None -> None
              | Some digit ->
                  loop (index + 1) (scale /. 10.)
                    (value +. (float_of_int digit *. scale))
          in
          loop 20 0.1 0.
      in
      match
        ( number 0 4,
          number 5 2,
          number 8 2,
          number 11 2,
          number 14 2,
          number 17 2,
          fraction )
      with
      | Some year, Some month, Some day, Some hour, Some minute, Some second,
        Some fraction ->
          let is_leap y =
            (y mod 4 = 0 && y mod 100 <> 0) || y mod 400 = 0
          in
          let days_in_month y m =
            match m with
            | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> 31
            | 4 | 6 | 9 | 11 -> 30
            | 2 -> if is_leap y then 29 else 28
            | _ -> 0
          in
          if
            month < 1
            || month > 12
            || day < 1
            || day > days_in_month year month
            || hour > 23
            || minute > 59
            || second > 60
            ||
            (second = 60
            &&
            (hour <> 23 || minute <> 59 || day <> days_in_month year month))
          then invalid ()
          else
            let rec years_forward current acc =
              if current >= year then acc
              else
                years_forward (current + 1)
                  (acc + if is_leap current then 366 else 365)
            in
            let rec years_backward current acc =
              if current < year then acc
              else
                years_backward (current - 1)
                  (acc - if is_leap current then 366 else 365)
            in
            let days_before_year =
              if year >= 1970 then years_forward 1970 0
              else years_backward 1969 0
            in
            let rec months_before current acc =
              if current >= month then acc
              else months_before (current + 1) (acc + days_in_month year current)
            in
            let days = days_before_year + months_before 1 0 + day - 1 in
            let seconds =
              (days * 86_400) + (hour * 3600) + (minute * 60) + second
            in
            Ok (float_of_int seconds +. fraction)
      | _ -> invalid ()
