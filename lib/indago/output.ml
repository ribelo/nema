module Json = struct
  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | String of string
    | List of t list
    | Object of (string * t) list

  let escape_string text =
    let buffer = Buffer.create (String.length text + 2) in
    String.iter
      (function
        | '"' -> Buffer.add_string buffer "\\\""
        | '\\' -> Buffer.add_string buffer "\\\\"
        | '\n' -> Buffer.add_string buffer "\\n"
        | '\r' -> Buffer.add_string buffer "\\r"
        | '\t' -> Buffer.add_string buffer "\\t"
        | '\b' -> Buffer.add_string buffer "\\b"
        | '\012' -> Buffer.add_string buffer "\\f"
        | char ->
            if Char.code char < 0x20 then
              Buffer.add_string buffer
                (Printf.sprintf "\\u%04x" (Char.code char))
            else Buffer.add_char buffer char)
      text;
    Buffer.contents buffer

  let quote text = "\"" ^ escape_string text ^ "\""

  let rec compact = function
    | Null -> "null"
    | Bool true -> "true"
    | Bool false -> "false"
    | Int value -> Int.to_string value
    | Float value ->
        let text = Printf.sprintf "%.17g" value in
        if String.contains text '.' || String.contains text 'e' || String.contains text 'E'
        then text
        else text ^ ".0"
    | String value -> quote value
    | List items -> "[" ^ (items |> List.map compact |> String.concat ",") ^ "]"
    | Object fields ->
        let field (key, value) = quote key ^ ":" ^ compact value in
        "{" ^ (fields |> List.map field |> String.concat ",") ^ "}"

  let spaces count = String.make count ' '

  let rec pretty_at indent = function
    | Null | Bool _ | Int _ | Float _ | String _ as scalar -> compact scalar
    | List [] -> "[]"
    | List items ->
        let child_indent = indent + 2 in
        let items =
          items
          |> List.map (fun item -> spaces child_indent ^ pretty_at child_indent item)
          |> String.concat ",\n"
        in
        "[\n" ^ items ^ "\n" ^ spaces indent ^ "]"
    | Object [] -> "{}"
    | Object fields ->
        let child_indent = indent + 2 in
        let field (key, value) =
          spaces child_indent ^ quote key ^ ": " ^ pretty_at child_indent value
        in
        "{\n"
        ^ (fields |> List.map field |> String.concat ",\n")
        ^ "\n" ^ spaces indent ^ "}"

  let to_string ?(pretty = false) value =
    if pretty then pretty_at 0 value else compact value
end

module Tty = struct
  let stdout_is_tty () = Unix.isatty Unix.stdout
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
  let timestamp () =
    Unix.gettimeofday () |> Int.of_float |> Int.to_string

  let emit level message =
    let record =
      Json.Object
        [
          ("level", String level);
          ("message", String message);
          ("timestamp", String (timestamp ()));
        ]
    in
    prerr_endline (Json.to_string record)

  let warn message = emit "warn" message
  let error message = emit "error" message
end

module Exit = struct
  type t = Ok | Usage_error | Internal_error

  let code = function
    | Ok -> 0
    | Usage_error -> 64
    | Internal_error -> 70

  let exit_with status = Stdlib.exit (code status)
end
