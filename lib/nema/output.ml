module Json = struct
  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | Number of string
    | String of string
    | List of t list
    | Object of (string * t) list

  let rec to_yojson : t -> Yojson.Raw.t = function
    | Null -> `Null
    | Bool value -> `Bool value
    | Int value -> `Intlit (string_of_int value)
    | Float value ->
        `Floatlit (Yojson.Safe.to_string (`Float value))
    | Number value ->
        (match Json_number.canonical value with
        | Error message -> invalid_arg message
        | Ok _ ->
            if String.exists (function '.' | 'e' | 'E' -> true | _ -> false) value
            then `Floatlit value
            else `Intlit value)
    | String value ->
        `Stringlit (Yojson.Safe.to_string (`String value))
    | List values -> `List (List.map to_yojson values)
    | Object fields ->
        `Assoc (List.map (fun (key, value) -> (key, to_yojson value)) fields)

  let to_string ?(pretty = false) value =
    if pretty then Yojson.Raw.pretty_to_string (to_yojson value)
    else Yojson.Raw.to_string (to_yojson value)

  let rec of_yojson = function
    | `Null -> Null
    | `Bool value -> Bool value
    | `Intlit value -> (
        match int_of_string_opt value with
        | Some value -> Int value
        | None -> (
            match Json_number.canonical value with
            | Ok _ -> Number value
            | Error message -> raise (Yojson.Json_error message)))
    | `Floatlit value -> (
        match Json_number.canonical value with
        | Ok _ -> Number value
        | Error message -> raise (Yojson.Json_error message))
    | `Stringlit literal -> (
        match Yojson.Basic.from_string literal with
        | `String value -> String value
        | _ -> failwith "invalid JSON string literal")
    | `List values -> List (List.map of_yojson values)
    | `Assoc fields ->
        Object (List.map (fun (key, value) -> (key, of_yojson value)) fields)
    | `Tuple values -> List (List.map of_yojson values)
    | `Variant (name, value) ->
        let fields =
          match value with
          | None -> [ ("tag", String name) ]
          | Some value -> [ ("tag", String name); ("value", of_yojson value) ]
        in
        Object fields

  let parse text =
    try Ok (Yojson.Raw.from_string text |> of_yojson)
    with Yojson.Json_error message | Invalid_argument message -> Error message

  let rec equal left right =
    let canonical = function
      | Int value -> Json_number.canonical (string_of_int value)
      | Float value when Float.is_finite value ->
          Json_number.canonical (Yojson.Safe.to_string (`Float value))
      | Number value -> Json_number.canonical value
      | _ -> Error "not a number"
    in
    match (left, right) with
    | Null, Null -> true
    | Bool left, Bool right -> Bool.equal left right
    | (Int _ | Float _ | Number _), (Int _ | Float _ | Number _) ->
        canonical left = canonical right
    | String left, String right -> String.equal left right
    | List left, List right ->
        List.length left = List.length right && List.for_all2 equal left right
    | Object left, Object right ->
        List.length left = List.length right
        && List.for_all2
             (fun (left_key, left_value) (right_key, right_value) ->
               String.equal left_key right_key && equal left_value right_value)
             left right
    | _ -> false
end

module Tty = struct
  let stdout_is_tty () = Unix.isatty Unix.stdout
  let stderr_is_tty () = Unix.isatty Unix.stderr
end

module Mode = struct
  type t = Pretty | Compact

  let resolve ~json ~pretty () =
    match (json, pretty) with
    | Some true, Some true -> Pretty
    | Some true, _ -> Compact
    | _, Some true -> Pretty
    | Some false, Some false | Some false, None | None, Some false | None, None
      ->
        if Tty.stdout_is_tty () then Pretty else Compact
end

module Stderr = struct
  let is_tty = ref Tty.stderr_is_tty

  let timestamp () =
    let open Unix in
    let tm = gettimeofday () in
    let secs = floor tm in
    let millis = int_of_float ((tm -. secs) *. 1000.) in
    let time = gmtime secs in
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ" (time.tm_year + 1900)
      (time.tm_mon + 1) time.tm_mday time.tm_hour time.tm_min time.tm_sec millis

  let json level message =
    Json.Object
      [
        ("level", String level);
        ("message", String message);
        ("timestamp", String (timestamp ()));
      ]
    |> Json.to_string

  let plain level message =
    let prefix =
      if String.equal level "error" then "nema: " else "nema: warning: "
    in
    prefix ^ message

  let emit level message =
    if !is_tty () then prerr_endline (plain level message)
    else prerr_endline (json level message)

  let warn message = emit "warn" message
  let error message = emit "error" message

  let with_tty_check check fn =
    let old = !is_tty in
    Fun.protect ~finally:(fun () -> is_tty := old) (fun () ->
        is_tty := check;
        fn ())
end

module Exit = struct
  type t =
    | Ok
    | Usage_error
    | State_error
    | Unavailable
    | Internal_error
    | Connection_error

  let code = function
    | Ok -> 0
    | Usage_error -> 64
    | State_error -> 65
    | Unavailable | Connection_error -> 69
    | Internal_error -> 70

  let exit_with status = Stdlib.exit (code status)
end
