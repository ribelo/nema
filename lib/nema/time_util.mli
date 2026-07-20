val now_unix : unit -> float
val to_rfc3339 : float -> string
val to_rfc3339_micros : int64 -> string
val of_rfc3339 : string -> (float, string) result
