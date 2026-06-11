type error = File_error of string

let pp_error ppf = function
  | File_error message -> Format.pp_print_string ppf message

type file_snapshot = {
  source : string;
  mtime_ms : int64;
}

let file_stat path =
  try Ok (Unix.stat path)
  with Unix.Unix_error (_, _, message) -> Error (File_error message)

let mtime_ms_of_stat stat = Int64.of_float (stat.Unix.st_mtime *. 1000.)

let read_snapshot path =
  let ( let* ) = Result.bind in
  let* before = file_stat path in
  let source =
    try Ok (In_channel.with_open_bin path In_channel.input_all)
    with Sys_error message -> Error (File_error message)
  in
  let* source = source in
  let* after = file_stat path in
  let metadata_changed =
    before.Unix.st_size <> after.Unix.st_size
    || before.Unix.st_mtime <> after.Unix.st_mtime
    || before.Unix.st_ctime <> after.Unix.st_ctime
  in
  if metadata_changed then
    Error
      (File_error
         "file changed while it was being indexed; rerun indexing after writes finish")
  else
    (* Metadata matches, but on filesystems with coarse timestamp resolution
       a same-size rewrite within the same tick can go undetected.  Re-read
       and compare contents for defense in depth. *)
    let re_read =
      try Ok (In_channel.with_open_bin path In_channel.input_all)
      with Sys_error message -> Error (File_error message)
    in
    match re_read with
    | Error _ as error -> error
    | Ok content when String.equal source content ->
        Ok { source; mtime_ms = mtime_ms_of_stat after }
    | Ok _ ->
        Error
          (File_error
             "file content changed while it was being indexed; rerun indexing after writes finish")

let timestamp_of_mtime_ms mtime_ms =
  let time = Int64.to_float mtime_ms /. 1000. in
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d"
    (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday tm.tm_hour tm.tm_min tm.tm_sec
