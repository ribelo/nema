type error = File_error of string

val pp_error : Format.formatter -> error -> unit

type file_snapshot = {
  source : string;
  mtime_ms : int64;
}

val read_snapshot : string -> (file_snapshot, error) result
val timestamp_of_mtime_ms : int64 -> string
