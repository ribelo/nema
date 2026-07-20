type lexical_error =
  | Mutating_keyword of string
  | Missing_return
  | Empty_return_item
  | Unsupported_return of string

type error =
  | Api of Error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }

let pp_error ppf = function
  | Api err -> Format.pp_print_string ppf err.Error.message
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause

let show_error error = Format.asprintf "%a" pp_error error

let db_error = function
  | Db.Ladybug { operation; cause } -> Db_error { operation; cause }
  | error ->
      Db_error
        {
          operation = "cypher database boundary";
          cause = Eta_ladybug.Invalid_value (Db.show_error error);
        }

let lexical_message = function
  | Mutating_keyword keyword ->
      "mutating Cypher keyword is not allowed: " ^ keyword
  | Missing_return -> "cypher query must contain a RETURN clause"
  | Empty_return_item -> "cypher RETURN clause contains an empty item"
  | Unsupported_return reason -> "unsupported cypher RETURN clause: " ^ reason

let api_invalid message =
  Api (Error.make ~code:Error.Invalid_request ~message ())

let api_not_ro message =
  Api (Error.make ~code:Error.Cypher_not_read_only ~message ())

let is_word = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _ -> false

let keyword_at text index keyword =
  let len = String.length keyword in
  index + len <= String.length text
  && String.equal
       (String.sub text index len |> String.uppercase_ascii)
       keyword
  && (index = 0
     || ((not (is_word text.[index - 1]))
        && text.[index - 1] <> '.'
        && text.[index - 1] <> ':'))
  && (index + len = String.length text || not (is_word text.[index + len]))

let find_keyword ?(start = 0) text keyword =
  let rec loop index =
    if index >= String.length text then None
    else
      if keyword_at text index keyword then Some index
      else loop (index + 1)
  in
  loop start

let find_substring text start needle =
  let len = String.length text and needle_len = String.length needle in
  let rec loop index =
    if index + needle_len > len then None
    else if String.sub text index needle_len = needle then Some index
    else loop (index + 1)
  in
  loop start

let find_keyword_outside_literals ?(start = 0) text keyword =
  let rec loop index quote =
    if index >= String.length text then None
    else
      match quote with
      | Some q when Char.equal text.[index] q -> loop (index + 1) None
      | Some _ when text.[index] = '\\' && index + 1 < String.length text ->
          loop (index + 2) quote
      | Some _ -> loop (index + 1) quote
      | None when text.[index] = '\'' || text.[index] = '"' || text.[index] = '`' ->
          loop (index + 1) (Some text.[index])
      | None when index + 1 < String.length text && text.[index] = '/' && text.[index + 1] = '/' -> (
          match String.index_from_opt text (index + 2) '\n' with
          | None -> None
          | Some next -> loop (next + 1) None)
      | None when index + 1 < String.length text && text.[index] = '/' && text.[index + 1] = '*' -> (
          match find_substring text (index + 2) "*/" with
          | None -> None
          | Some next -> loop (next + 2) None)
      | None ->
          if keyword_at text index keyword then Some index
          else loop (index + 1) None
  in
  loop start None

let mutating_call_prefixes = [ "DROP_"; "CREATE_"; "ALTER_"; "TRUNCATE_"; "DELETE_" ]

let mutating_call_name proc_name =
  String.split_on_char '.' proc_name
  |> List.exists (fun segment ->
         List.exists
           (fun prefix -> String.starts_with ~prefix segment)
           mutating_call_prefixes)

let find_mutating_call text =
  let rec skip_ws index =
    if
      index < String.length text
      && (text.[index] = ' ' || text.[index] = '\t' || text.[index] = '\n'
         || text.[index] = '\r')
    then skip_ws (index + 1)
    else index
  in
  let rec read_name index =
    if index < String.length text && (is_word text.[index] || text.[index] = '.') then
      read_name (index + 1)
    else index
  in
  let rec loop index =
    match find_keyword_outside_literals ~start:index text "CALL" with
    | None -> None
    | Some call_index ->
        let after = call_index + 4 in
        let proc_start = skip_ws after in
        let proc_end = read_name proc_start in
        if proc_end > proc_start then
          let proc_name =
            String.sub text proc_start (proc_end - proc_start)
            |> String.uppercase_ascii
          in
          if mutating_call_name proc_name then Some proc_name
          else loop proc_end
        else loop proc_end
  in
  loop 0

let strip_comments text =
  let len = String.length text in
  let buf = Buffer.create len in
  let rec loop index quote =
    if index >= len then ()
    else
      match quote with
      | Some q when Char.equal text.[index] q ->
          Buffer.add_char buf text.[index];
          loop (index + 1) None
      | Some _ when text.[index] = '\\' && index + 1 < len ->
          Buffer.add_char buf text.[index];
          Buffer.add_char buf text.[index + 1];
          loop (index + 2) quote
      | Some _ ->
          Buffer.add_char buf text.[index];
          loop (index + 1) quote
      | None when text.[index] = '\'' || text.[index] = '"' || text.[index] = '`' ->
          Buffer.add_char buf text.[index];
          loop (index + 1) (Some text.[index])
      | None
        when index + 1 < len && text.[index] = '/' && text.[index + 1] = '/' ->
          (match String.index_from_opt text (index + 2) '\n' with
          | None -> ()
          | Some next ->
              Buffer.add_char buf '\n';
              loop (next + 1) None)
      | None
        when index + 1 < len && text.[index] = '/' && text.[index + 1] = '*' -> (
          match find_substring text (index + 2) "*/" with
          | None -> ()
          | Some next -> loop (next + 2) None)
      | None ->
          Buffer.add_char buf text.[index];
          loop (index + 1) None
  in
  loop 0 None;
  Buffer.contents buf

let leading_keyword cypher =
  let cleaned = strip_comments cypher |> String.trim in
  let len = String.length cleaned in
  let rec read index =
    if index < len && is_word cleaned.[index] then read (index + 1) else index
  in
  let stop = read 0 in
  if stop = 0 then "" else String.uppercase_ascii (String.sub cleaned 0 stop)

let read_only_leading_clauses =
  [ "MATCH"; "OPTIONAL"; "WITH"; "UNWIND"; "RETURN"; "CALL" ]

let validate_read_only cypher =
  let lead = leading_keyword cypher in
  if lead <> "" && not (List.mem lead read_only_leading_clauses) then
    Error (Mutating_keyword lead)
  else
    let keywords = [ "CREATE"; "MERGE"; "DELETE"; "SET"; "REMOVE"; "DROP"; "COPY" ] in
    match
      List.find_opt
        (fun keyword -> find_keyword_outside_literals cypher keyword <> None)
        keywords
    with
    | Some keyword -> Error (Mutating_keyword keyword)
    | None -> (
        match find_mutating_call cypher with
        | Some proc -> Error (Mutating_keyword ("CALL " ^ proc))
        | None -> Ok ())

let split_top_level_commas text =
  let len = String.length text in
  let rec loop index depth quote start acc =
    if index >= len then
      String.sub text start (len - start) :: acc |> List.rev
    else
      match (quote, text.[index]) with
      | Some q, ch when Char.equal q ch -> loop (index + 1) depth None start acc
      | Some _, '\\' when index + 1 < len ->
          loop (index + 2) depth quote start acc
      | Some _, _ -> loop (index + 1) depth quote start acc
      | None, (('\'' | '"' | '`') as q) -> loop (index + 1) depth (Some q) start acc
      | None, ('(' | '[' | '{') -> loop (index + 1) (depth + 1) None start acc
      | None, (')' | ']' | '}') ->
          loop (index + 1) (max 0 (depth - 1)) None start acc
      | None, ',' when depth = 0 ->
          let item = String.sub text start (index - start) in
          loop (index + 1) depth None (index + 1) (item :: acc)
      | None, _ -> loop (index + 1) depth None start acc
  in
  loop 0 0 None 0 []

let top_level_keyword_after text start keywords =
  let len = String.length text in
  let rec loop index depth quote =
    if index >= len then None
    else
      match (quote, text.[index]) with
      | Some q, ch when Char.equal q ch -> loop (index + 1) depth None
      | Some _, '\\' when index + 1 < len -> loop (index + 2) depth quote
      | Some _, _ -> loop (index + 1) depth quote
      | None, (('\'' | '"' | '`') as q) -> loop (index + 1) depth (Some q)
      | None, ('(' | '[' | '{') -> loop (index + 1) (depth + 1) None
      | None, (')' | ']' | '}') -> loop (index + 1) (max 0 (depth - 1)) None
      | None, _ when depth = 0 -> (
          match List.find_opt (keyword_at text index) keywords with
          | Some _ -> Some index
          | None -> loop (index + 1) depth None)
      | None, _ -> loop (index + 1) depth None
  in
  loop start 0 None

let top_level_keyword text keyword = top_level_keyword_after text 0 [ keyword ]

let simple_identifier text =
  let len = String.length text in
  len > 0
  &&
  match text.[0] with
  | 'A' .. 'Z' | 'a' .. 'z' | '_' ->
      let rec loop index =
        if index = len then true
        else if is_word text.[index] then loop (index + 1)
        else false
      in
      loop 1
  | _ -> false

let strip_alias item =
  let upper = String.uppercase_ascii item in
  let item =
    if String.starts_with ~prefix:"DISTINCT " upper then
      String.sub item 9 (String.length item - 9) |> String.trim
    else String.trim item
  in
  let item = strip_comments item |> String.trim in
  if String.equal item "*" then Error (Unsupported_return "RETURN * is not supported")
  else
    match find_keyword_outside_literals item "AS" with
    | Some index ->
        let alias =
          String.sub item (index + 2) (String.length item - index - 2)
          |> String.trim
        in
        if String.equal alias "" then Error Empty_return_item
        else if simple_identifier alias then Ok alias
        else Error (Unsupported_return ("invalid return alias: " ^ alias))
    | None ->
        if simple_identifier item then Ok item
        else Error (Unsupported_return ("return expression must use AS alias: " ^ item))

let return_columns cypher =
  let cypher = strip_comments cypher in
  if top_level_keyword cypher "UNION" <> None then
    Error (Unsupported_return "UNION queries are not supported")
  else match top_level_keyword cypher "RETURN" with
  | None -> Error Missing_return
  | Some index ->
      let start = index + String.length "RETURN" in
      let stop =
        match top_level_keyword_after cypher start [ "ORDER"; "LIMIT"; "SKIP" ] with
        | None -> String.length cypher
        | Some stop -> stop
      in
      let body = String.sub cypher start (stop - start) in
      let columns =
        split_top_level_commas body
      in
      let rec collect acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest -> (
            match strip_alias item with
            | Ok column -> collect (column :: acc) rest
            | Error _ as error -> error)
      in
      collect [] columns

let rec row_decoder = function
  | [] -> Error Empty_return_item
  | [ field ] ->
      Ok (Db.Decode.map (fun value -> [ (field, value) ]) (Db.Decode.value field))
  | field :: rest ->
      row_decoder rest
      |> Result.map (fun rest_decoder ->
             Db.Decode.map
               (fun (value, rest) -> (field, value) :: rest)
               (Db.Decode.tuple2 (Db.Decode.value field) rest_decoder))




let begin_read_only conn =
  match Db.Connection.exec conn "BEGIN TRANSACTION READ ONLY" with
  | Ok () -> Ok ()
  | Error cause ->
      Error (Db_error { operation = "begin read-only transaction"; cause })

let commit conn =
  match Db.Connection.exec conn "COMMIT" with
  | Ok () -> Ok ()
  | Error cause ->
      Error (Db_error { operation = "commit cypher transaction"; cause })

let rollback conn =
  match Db.Connection.exec conn "ROLLBACK" with
  | Ok () | Error _ -> ()

let row_to_json ?pk_by_id (row : (string * Db.Value.t) list) =
  Db.cypher_row_to_json ?pk_by_id row

let classify_db_error lexical cause =
  let message = Eta_ladybug.show_error cause in
  let lower = String.lowercase_ascii message in
  if
    String_util.contains_substring ~needle:"read only" lower
    || String_util.contains_substring ~needle:"read-only" lower
  then
    api_not_ro
      (match lexical with
      | Error e -> lexical_message e
      | Ok () -> "cypher query is not read-only")
  else Db_error { operation = "cypher query"; cause }

let timeout = Eta.Duration.seconds 30

let map_timeout_error lexical = function
  | Db.Connection.Timeout ->
      Api
        (Error.make ~code:Error.Cypher_timeout
           ~message:"cypher query timed out after 30 seconds" ())
  | Db.Connection.Ladybug cause -> classify_db_error lexical cause

let execute_decoded conn ~cypher ~params ~lexical ~decode =
  Db.Connection.query_with_timeout ~timeout conn
    (Db.Query.raw ~cypher ~params ~decode ())
  |> Eta.Effect.map_error (map_timeout_error lexical)
  |> Eta.Effect.bind (fun rows ->
         if not (Db.rows_need_endpoint_index rows) then
           Eta.Effect.pure (List.map (fun row -> row_to_json row) rows)
         else
           match Db.load_primary_key_index conn with
           | Error error -> Eta.Effect.fail (db_error error)
           | Ok pk_by_id ->
               Eta.Effect.pure
                 (List.map (fun row -> row_to_json ~pk_by_id row) rows))

let execute_undecoded conn ~cypher ~params ~lexical ~err =
  (* Still send to the engine so mutating statements are rejected there. *)
  Db.Connection.query_string_with_timeout ~timeout ~params conn cypher
  |> Eta.Effect.map_error (map_timeout_error lexical)
  |> Eta.Effect.bind (fun _text ->
         Eta.Effect.fail (api_invalid (lexical_message err)))

let build_execute conn ~cypher ~params ~lexical =
  match return_columns cypher with
  | Ok columns -> (
      match row_decoder columns with
      | Ok decode -> execute_decoded conn ~cypher ~params ~lexical ~decode
      | Error err -> Eta.Effect.fail (api_invalid (lexical_message err)))
  | Error err -> execute_undecoded conn ~cypher ~params ~lexical ~err

let with_lexical_preference lexical effect =
  match lexical with
  | Error ((Mutating_keyword _) as mut) ->
      (* Prefer the clear mutating-keyword diagnostic when the engine rejects
         with an opaque driver error. *)
      effect
      |> Eta.Effect.catch (fun error ->
             match error with
             | Api api when api.code = Error.Cypher_timeout ->
                 Eta.Effect.fail error
             | _ -> Eta.Effect.fail (api_not_ro (lexical_message mut)))
  | _ -> effect

let execute_auto_transaction conn ~cypher ~params ~lexical =
  (* cyph-xikc: engine classified read-only — run in auto-transaction mode. *)
  with_lexical_preference lexical
    (build_execute conn ~cypher ~params ~lexical)

let execute_read_only_transaction conn ~cypher ~params ~lexical =
  (* cyph-fbck: prepare failed for classification — engine RO transaction. *)
  match begin_read_only conn with
  | Error error -> Eta.Effect.fail error
  | Ok () ->
      with_lexical_preference lexical
        (build_execute conn ~cypher ~params ~lexical)
      |> Eta.Effect.catch (fun error ->
             rollback conn;
             Eta.Effect.fail error)
      |> Eta.Effect.bind (fun rows ->
             match commit conn with
             | Ok () -> Eta.Effect.pure rows
             | Error error ->
                 rollback conn;
                 Eta.Effect.fail error)

let query conn ~cypher ~params =
  (* Lexical checks are diagnostics only (cyph-lex1).
     Primary enforcement is LadybugDB's prepared-statement classifier
     (cyph-il7r / cyph-xikc). READ ONLY transactions are the fallback when
     prepare cannot classify (cyph-fbck). *)
  let lexical = validate_read_only cypher in
  match Db.Connection.classify_read_only conn cypher with
  | Ok false ->
      let message =
        match lexical with
        | Error e -> lexical_message e
        | Ok () -> "cypher query is not read-only"
      in
      Eta.Effect.fail (api_not_ro message)
  | Ok true -> execute_auto_transaction conn ~cypher ~params ~lexical
  | Error _prepare_failed ->
      execute_read_only_transaction conn ~cypher ~params ~lexical
