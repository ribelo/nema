(** Pure embedding worker retry policy (bounded attempts + Retry-After). *)

let parse_retry_after message =
  let lower = String.lowercase_ascii message in
  let needle = "retry-after" in
  if not (String_util.contains_substring ~needle lower) then None
  else
    match String.index_opt lower ':' with
    | None -> None
    | Some colon ->
        let rest =
          String.sub lower (colon + 1) (String.length lower - colon - 1)
          |> String.trim
        in
        let token =
          match String.split_on_char ' ' rest with t :: _ -> t | [] -> rest
        in
        float_of_string_opt token

(** [next_delay ~attempts message ~jitter] where [attempts] is the count
    after recording this failure (1-based for the first failure).
    Returns [(delay_seconds, attempts')]. Provider Retry-After failures keep
    the Sync running and saturate the durable counter at three. After three
    failures without Retry-After, delay is five minutes and the counter resets
    for the next automatic cycle. *)
let next_delay ~attempts message ~jitter =
  let jitter = Float.max 0. (Float.min 1. jitter) in
  match parse_retry_after message with
  | Some seconds when seconds > 0. -> (seconds, Int.min 3 attempts)
  | _ when attempts >= 3 -> (300., 0)
  | _ ->
      let exp = Float.pow 2. (float_of_int attempts) in
      let base = Float.min 60. exp in
      (base *. (0.5 +. (0.5 *. jitter)), attempts)
