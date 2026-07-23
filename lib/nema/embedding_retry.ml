(** Embedding worker retry policy driven by Eta's exponential jitter schedule. *)

let scheduled_delay ~random attempts =
  let schedule =
    Eta.Schedule.exponential (Eta.Duration.seconds 2)
    |> Eta.Schedule.jittered ~min:0.5 ~max:1.0
  in
  let rec advance remaining driver last =
    if remaining <= 0 then last
    else
      match Eta.Schedule.next ~now_ms:0 ~input:() driver with
      | None -> last
      | Some (metadata, driver) ->
          let delay =
            float_of_int (Eta.Duration.to_ms metadata.delay) /. 1000.
          in
          advance (remaining - 1) driver delay
  in
  advance (max 1 attempts) (Eta.Schedule.start ~random schedule) 1.

(** [next_delay ~attempts ~retry_after_s] where [attempts] is the count
    after recording this failure (1-based for the first failure).
    Returns [(delay_seconds, attempts')]. Provider Retry-After failures keep
    the Sync running and saturate the durable counter at three. After three
    failures without Retry-After, delay is five minutes and the counter resets
    for the next automatic cycle. *)
let next_delay ~random ~attempts ~retry_after_s =
  match retry_after_s with
  | Some seconds when seconds > 0. -> (seconds, Int.min 3 attempts)
  | _ when attempts >= 3 -> (300., 0)
  | _ -> (Float.min 60. (scheduled_delay ~random attempts), attempts)
