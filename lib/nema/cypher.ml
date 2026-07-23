type lexical_error =
  | Mutating_keyword of string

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
  | Ok () -> ()
  | Error cause ->
      Output.Stderr.error
        (Format.asprintf "rollback Cypher transaction failed: %a"
           Eta_ladybug.pp_error cause)

let row_to_json ?pk_by_id (row : (string * Db.Value.t) list) =
  Db.cypher_row_to_json ?pk_by_id row

let encode_rows ?pk_by_id rows =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest -> (
        match row_to_json ?pk_by_id row with
        | Error error -> Error (db_error error)
        | Ok json -> loop (json :: acc) rest)
  in
  loop [] rows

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

let execute_rows conn ~cypher ~params ~lexical =
  Db.Connection.query_rows_with_timeout ~timeout ~params conn cypher
  |> Eta.Effect.map_error (map_timeout_error lexical)
  |> Eta.Effect.bind (fun rows ->
         let duplicate_column row =
           let seen = Hashtbl.create (List.length row) in
           List.find_map
             (fun (name, _) ->
               if Hashtbl.mem seen name then Some name
               else (
                 Hashtbl.add seen name ();
                 None))
             row
         in
         match List.find_map duplicate_column rows with
         | Some name ->
             Eta.Effect.fail
               (api_invalid ("duplicate Cypher result column: " ^ name))
         | None when not (Db.rows_need_endpoint_index rows) -> (
             match encode_rows rows with
             | Ok json -> Eta.Effect.pure json
             | Error error -> Eta.Effect.fail error)
         | None ->
           match Db.load_primary_key_index conn with
           | Error error -> Eta.Effect.fail (db_error error)
           | Ok pk_by_id -> (
               match encode_rows ~pk_by_id rows with
               | Ok json -> Eta.Effect.pure json
               | Error error -> Eta.Effect.fail error))

let with_lexical_preference lexical effect =
  match lexical with
  | Error ((Mutating_keyword _) as mut) ->
      (* Prefer the clear mutating-keyword diagnostic when the engine rejects
         with an opaque driver error. *)
      effect
      |> Eta.Effect.bind_error (fun error ->
             match error with
             | Api api when api.code = Error.Cypher_timeout ->
                 Eta.Effect.fail error
             | _ -> Eta.Effect.fail (api_not_ro (lexical_message mut)))
  | _ -> effect

let execute_auto_transaction conn ~cypher ~params ~lexical =
  (* cyph-xikc: engine classified read-only — run in auto-transaction mode. *)
  with_lexical_preference lexical
    (execute_rows conn ~cypher ~params ~lexical)

let execute_read_only_transaction conn ~cypher ~params ~lexical ~prepare_error =
  (* cyph-fbck: prepare failed for classification — engine RO transaction. *)
  match begin_read_only conn with
  | Error error -> Eta.Effect.fail error
  | Ok () ->
      with_lexical_preference lexical
        (execute_rows conn ~cypher ~params ~lexical)
      |> Eta.Effect.bind_error (fun error ->
             rollback conn;
             match error with
             | Db_error _ ->
                 Eta.Effect.fail
                   (api_invalid
                      ("invalid Cypher: " ^ Eta_ladybug.show_error prepare_error))
             | Api _ -> Eta.Effect.fail error)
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
  Eta.Effect.sync (fun () -> Db.Connection.classify_read_only conn cypher)
  |> Eta.Effect.bind (function
       | Ok false ->
           let message =
             match lexical with
             | Error e -> lexical_message e
             | Ok () -> "cypher query is not read-only"
           in
           Eta.Effect.fail (api_not_ro message)
       | Ok true -> execute_auto_transaction conn ~cypher ~params ~lexical
       | Error prepare_error ->
           execute_read_only_transaction conn ~cypher ~params ~lexical
             ~prepare_error)
