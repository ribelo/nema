let now_unix () = Unix.gettimeofday ()

let to_rfc3339 t =
  let secs = floor t in
  let millis = int_of_float ((t -. secs) *. 1000.) in
  let tm = Unix.gmtime secs in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ" (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min
    tm.Unix.tm_sec millis

let of_rfc3339 text =
  try
    Scanf.sscanf text "%4d-%2d-%2dT%2d:%2d:%2d%1s"
      (fun year month day hour minute second rest ->
        let millis =
          match rest with
          | "." ->
              (* full form with millis handled below - fallback *)
              0
          | _ when String.starts_with ~prefix:"." rest ->
              (try
                 Scanf.sscanf rest ".%3dZ" (fun m -> m)
               with _ -> 0)
          | "Z" | "z" -> 0
          | _ -> 0
        in
        (* Parse again for millis if present *)
        let millis =
          try Scanf.sscanf text "%4d-%2d-%2dT%2d:%2d:%2d.%3dZ"
                (fun _ _ _ _ _ _ m -> m)
          with _ -> millis
        in
        (* Convert UTC civil time to epoch without local mktime. *)
        let is_leap y = (y mod 4 = 0 && y mod 100 <> 0) || y mod 400 = 0 in
        let days_in_month y m =
          match m with
          | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> 31
          | 4 | 6 | 9 | 11 -> 30
          | 2 -> if is_leap y then 29 else 28
          | _ -> 0
        in
        if month < 1 || month > 12 || day < 1 || day > days_in_month year month
        then Error ("invalid RFC 3339 timestamp: " ^ text)
        else
          let rec days_before y acc =
            if y <= 1970 then acc
            else
              days_before (y - 1) (acc + if is_leap (y - 1) then 366 else 365)
          in
          let day_of_year =
            let rec loop m acc =
              if m >= month then acc else loop (m + 1) (acc + days_in_month year m)
            in
            loop 1 0 + day
          in
          let days = days_before year 0 + day_of_year - 1 in
          let secs =
            (days * 86_400) + (hour * 3600) + (minute * 60) + second
          in
          Ok (float_of_int secs +. (float_of_int millis /. 1000.)))
  with Scanf.Scan_failure _ | End_of_file | Failure _ ->
    Error ("invalid RFC 3339 timestamp: " ^ text)
