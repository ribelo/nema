module Json = struct
  (* Nema keeps this small JSON type as an output boundary so parser, indexer,
     and CLI code do not expose Yojson constructors as public API. *)
  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | String of string
    | List of t list
    | Object of (string * t) list

  let rec to_yojson = function
    | Null -> `Null
    | Bool value -> `Bool value
    | Int value -> `Int value
    | Float value -> `Float value
    | String value -> `String value
    | List values -> `List (List.map to_yojson values)
    | Object fields ->
        `Assoc (List.map (fun (key, value) -> (key, to_yojson value)) fields)

  let to_string ?(pretty = false) value =
    if pretty then Yojson.Safe.pretty_to_string (to_yojson value)
    else Yojson.Safe.to_string (to_yojson value)

  let rec of_yojson = function
    | `Null -> Null
    | `Bool value -> Bool value
    | `Int value -> Int value
    | `Intlit value | `String value -> String value
    | `Float value -> Float value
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
    try Ok (Yojson.Basic.from_string text |> of_yojson)
    with Yojson.Json_error message -> Error message
end

module Tty = struct
  let stdout_is_tty () = Unix.isatty Unix.stdout
  let stderr_is_tty () = Unix.isatty Unix.stderr
end

module Mode = struct
  type t = Pretty | Compact

  let resolve ~json ~pretty () =
    match (json, pretty) with
    (* The CLI validates flag conflicts before reaching this pure resolver.
       Pretty wins here so direct library callers get readable output. *)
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
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ"
      (time.tm_year + 1900) (time.tm_mon + 1) time.tm_mday
      time.tm_hour time.tm_min time.tm_sec millis

  let json level message =
    Json.Object
      [
        ("level", String level);
        ("message", String message);
        ("timestamp", String (timestamp ()));
      ]
    |> Json.to_string

  let plain level message =
    let prefix = if String.equal level "error" then "nema: " else "nema: warning: " in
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
  type t = Ok | Usage_error | Needs_sync | Internal_error

  let code = function
    | Ok -> 0
    | Usage_error -> 64
    | Needs_sync -> 65
    | Internal_error -> 70

  let exit_with status = Stdlib.exit (code status)
end
