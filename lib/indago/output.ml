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
    (* Non-BMP characters (code points > U+FFFF) are passed through as raw UTF-8
       bytes.  This is correct for the project's emit-back-what-you-read contract
       (inv-p7go: source texts are UTF-8), but will produce technically invalid
       JSON if the input contains surrogates or overlong sequences. *)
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

  exception Parse_error of string

  let add_utf8 buffer code =
    if code <= 0x007F then
      Buffer.add_char buffer (Char.chr code)
    else if code <= 0x07FF then (
      Buffer.add_char buffer (Char.chr (0xC0 lor (code lsr 6)));
      Buffer.add_char buffer (Char.chr (0x80 lor (code land 0x3F))))
    else if code <= 0xFFFF then (
      Buffer.add_char buffer (Char.chr (0xE0 lor (code lsr 12)));
      Buffer.add_char buffer (Char.chr (0x80 lor ((code lsr 6) land 0x3F)));
      Buffer.add_char buffer (Char.chr (0x80 lor (code land 0x3F))))
    else if code <= 0x10FFFF then (
      Buffer.add_char buffer (Char.chr (0xF0 lor (code lsr 18)));
      Buffer.add_char buffer (Char.chr (0x80 lor ((code lsr 12) land 0x3F)));
      Buffer.add_char buffer (Char.chr (0x80 lor ((code lsr 6) land 0x3F)));
      Buffer.add_char buffer (Char.chr (0x80 lor (code land 0x3F))))
    else raise (Parse_error "invalid unicode code point")

  let unescape_string text =
    let buffer = Buffer.create (String.length text) in
    let rec loop index =
      if index >= String.length text then () else (
        match text.[index] with
        | '\\' when index + 1 < String.length text ->
            (match text.[index + 1] with
            | 'u' ->
                if index + 6 > String.length text then
                  raise (Parse_error "unicode escape missing digits")
                else
                  let code =
                    int_of_string ("0x" ^ String.sub text (index + 2) 4)
                  in
                  if code land 0xFC00 = 0xDC00 then
                    raise (Parse_error "unescaped surrogate")
                  else if code land 0xFC00 = 0xD800 then
                    if
                      index + 12 <= String.length text
                      && text.[index + 6] = '\\' && text.[index + 7] = 'u'
                    then
                      let lo =
                        int_of_string ("0x" ^ String.sub text (index + 8) 4)
                      in
                      let cp = (code - 0xD800) * 0x400 + (lo - 0xDC00) + 0x10000 in
                      add_utf8 buffer cp;
                      loop (index + 12)
                    else raise (Parse_error "incomplete surrogate pair")
                  else (
                    add_utf8 buffer code;
                    loop (index + 2))
            | ch ->
                let esc =
                  match ch with
                  | '"' -> '"'
                  | '\\' -> '\\'
                  | '/' -> '/'
                  | 'b' -> '\b'
                  | 'f' -> '\012'
                  | 'n' -> '\n'
                  | 'r' -> '\r'
                  | 't' -> '\t'
                  | _ -> raise (Parse_error ("unsupported escape: \\" ^ String.make 1 ch))
                in
                Buffer.add_char buffer esc;
                loop (index + 2))
        | ch ->
            Buffer.add_char buffer ch;
            loop (index + 1))
    in
    loop 0;
    Buffer.contents buffer

  let parse text =
    let is_space = function ' ' | '\n' | '\r' | '\t' -> true | _ -> false in
    let is_digit = function '0' .. '9' -> true | _ -> false in
    let pos = ref 0 in
    let length = String.length text in
    let skip_spaces () =
      while !pos < length && is_space text.[!pos] do incr pos done
    in
    let char () =
      if !pos >= length then raise (Parse_error "unexpected end of input")
      else text.[!pos]
    in
    let consume expected =
      if !pos < length && text.[!pos] = expected then incr pos
      else raise (Parse_error ("expected '" ^ String.make 1 expected ^ "'"))
    in
    let literal (expected : string) =
      let len = String.length expected in
      if !pos + len <= length && String.sub text !pos len = expected then
        pos := !pos + len
      else raise (Parse_error ("expected " ^ expected))
    in
    let rec string () =
      consume '"';
      let buffer = Buffer.create 16 in
      while !pos < length && text.[!pos] <> '"' do
        if text.[!pos] = '\\' then (
          incr pos;
          if !pos >= length then raise (Parse_error "unterminated string escape");
          let ch = text.[!pos] in
          incr pos;
          let escaped =
            match ch with
            | '"' | '\\' | '/' -> ch
            | 'b' -> '\b'
            | 'f' -> '\012'
            | 'n' -> '\n'
            | 'r' -> '\r'
            | 't' -> '\t'
            | 'u' ->
                if !pos + 4 <= length then (
                  let code = "0x" ^ String.sub text !pos 4 in
                  pos := !pos + 4;
                  int_of_string code |> Char.chr)
                else raise (Parse_error "unicode escape missing digits")
            | _ -> raise (Parse_error ("unsupported escape: \\" ^ String.make 1 ch))
          in
          Buffer.add_char buffer escaped)
        else (
          Buffer.add_char buffer text.[!pos];
          incr pos)
      done;
      consume '"';
      Buffer.contents buffer
    in
    let number () =
      let start = !pos in
      if !pos < length && text.[!pos] = '-' then incr pos;
      while !pos < length && is_digit text.[!pos] do incr pos done;
      let has_fraction = !pos < length && text.[!pos] = '.' in
      if has_fraction then (
        incr pos;
        while !pos < length && is_digit text.[!pos] do incr pos done);
      if !pos < length && (text.[!pos] = 'e' || text.[!pos] = 'E') then (
        incr pos;
        if !pos < length && (text.[!pos] = '+' || text.[!pos] = '-') then incr pos;
        while !pos < length && is_digit text.[!pos] do incr pos done);
      let raw = String.sub text start (!pos - start) in
      match int_of_string_opt raw with
      | Some n when not has_fraction && not (String.contains raw 'e' || String.contains raw 'E') -> Int n
      | _ -> (
          match float_of_string_opt raw with
          | Some f -> Float f
          | None -> raise (Parse_error ("unexpected token: " ^ raw)))
    in
    let rec value () =
      skip_spaces ();
      match char () with
      | '{' -> object_ ()
      | '[' -> array ()
      | '"' -> String (string ())
      | '-' | '0' .. '9' -> number ()
      | 't' -> literal "true"; Bool true
      | 'f' -> literal "false"; Bool false
      | 'n' -> literal "null"; Null
      | ch -> raise (Parse_error ("unexpected '" ^ String.make 1 ch ^ "'"))
    and array () =
      consume '[';
      skip_spaces ();
      if !pos < length && text.[!pos] = ']' then (incr pos; List [])
      else (
        let items = ref [ value () ] in
        skip_spaces ();
        while !pos < length && text.[!pos] = ',' do
          incr pos;
          items := value () :: !items;
          skip_spaces ()
        done;
        consume ']';
        List (List.rev !items))
    and object_ () =
      consume '{';
      skip_spaces ();
      if !pos < length && text.[!pos] = '}' then (incr pos; Object [])
      else (
        let fields = ref [] in
        let key = string () in
        skip_spaces ();
        consume ':';
        fields := (key, value ()) :: !fields;
        skip_spaces ();
        while !pos < length && text.[!pos] = ',' do
          incr pos;
          let key = string () in
          skip_spaces ();
          consume ':';
          fields := (key, value ()) :: !fields;
          skip_spaces ()
        done;
        consume '}';
        Object (List.rev !fields))
    in
    try
      let result = value () in
      skip_spaces ();
      if !pos <> length then Error "trailing input"
      else Ok result
    with Parse_error message -> Error message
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
    let open Unix in
    let tm = gettimeofday () in
    let secs = floor tm in
    let millis = int_of_float ((tm -. secs) *. 1000.) in
    let time = gmtime secs in
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ"
      (time.tm_year + 1900) (time.tm_mon + 1) time.tm_mday
      time.tm_hour time.tm_min time.tm_sec millis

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
