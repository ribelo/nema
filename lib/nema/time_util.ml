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
    Scanf.sscanf text "%4d-%2d-%2dT%2d:%2d:%2d.%3dZ"
      (fun year month day hour minute second millis ->
        let tm =
          {
            Unix.tm_sec = second;
            tm_min = minute;
            tm_hour = hour;
            tm_mday = day;
            tm_mon = month - 1;
            tm_year = year - 1900;
            tm_wday = 0;
            tm_yday = 0;
            tm_isdst = false;
          }
        in
        Ok (fst (Unix.mktime tm) +. (float_of_int millis /. 1000.)))
  with Scanf.Scan_failure _ | End_of_file | Failure _ ->
    Error ("invalid RFC 3339 timestamp: " ^ text)
