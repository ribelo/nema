type error =
  | Mutating_keyword of string
  | Missing_return
  | Empty_return_item
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }

let pp_error ppf = function
  | Mutating_keyword keyword ->
      Format.fprintf ppf "mutating Cypher keyword is not allowed: %s" keyword
  | Missing_return ->
      Format.pp_print_string ppf "cypher query must contain a RETURN clause"
  | Empty_return_item ->
      Format.pp_print_string ppf "cypher RETURN clause contains an empty item"
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause

let show_error error = Format.asprintf "%a" pp_error error

let is_word = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _ -> false

let keyword_at text index keyword =
  let len = String.length keyword in
  index + len <= String.length text
  && String.equal
       (String.sub text index len |> String.uppercase_ascii)
       keyword
  && (index = 0 || not (is_word text.[index - 1]))
  && (index + len = String.length text || not (is_word text.[index + len]))

let find_keyword ?(start = 0) text keyword =
  let rec loop index =
    if index >= String.length text then None
    else
      if keyword_at text index keyword then Some index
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
      | None when text.[index] = '\'' || text.[index] = '"' ->
          loop (index + 1) (Some text.[index])
      | None ->
          if keyword_at text index keyword then Some index
          else loop (index + 1) None
  in
  loop start None

let mutating_call_prefixes = [ "DROP_"; "CREATE_"; "ALTER_"; "TRUNCATE_"; "DELETE_" ]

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
    if index < String.length text && is_word text.[index] then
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
          if
            List.exists
              (fun prefix -> String.starts_with ~prefix proc_name)
              mutating_call_prefixes
          then Some proc_name
          else loop proc_end
        else loop proc_end
  in
  loop 0

let validate_read_only cypher =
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
      | None, (('\'' | '"') as q) -> loop (index + 1) depth (Some q) start acc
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
      | None, (('\'' | '"') as q) -> loop (index + 1) depth (Some q)
      | None, ('(' | '[' | '{') -> loop (index + 1) (depth + 1) None
      | None, (')' | ']' | '}') -> loop (index + 1) (max 0 (depth - 1)) None
      | None, _ when depth = 0 -> (
          match List.find_opt (keyword_at text index) keywords with
          | Some _ -> Some index
          | None -> loop (index + 1) depth None)
      | None, _ -> loop (index + 1) depth None
  in
  loop start 0 None

let strip_alias item =
  let upper = String.uppercase_ascii item in
  let item =
    if String.starts_with ~prefix:"DISTINCT " upper then
      String.sub item 9 (String.length item - 9) |> String.trim
    else String.trim item
  in
  match find_keyword item "AS" with
  | Some index ->
      String.sub item (index + 2) (String.length item - index - 2) |> String.trim
  | None -> item

let return_columns cypher =
  (* Fragile: parses the user's Cypher source string for RETURN and ORDER/BY/LIMIT/SKIP.
     Does not handle WITH ... RETURN, UNION, RETURN *, CALL ... YIELD ... or other
     Cypher shapes correctly.  The proper fix is to ask Eta_ladybug to expose the
     result-column schema from the driver after query preparation, removing the need
     for a client-side parser entirely. *)
  match find_keyword cypher "RETURN" with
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
        split_top_level_commas body |> List.map strip_alias
      in
      if List.exists (( = ) "") columns then Error Empty_return_item
      else Ok columns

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

let query conn ~cypher ~params =
  match (validate_read_only cypher, return_columns cypher) with
  | Error _ as error, _ | _, (Error _ as error) -> error
  | Ok (), Ok columns -> (
      match row_decoder columns with
      | Error _ as error -> error
      | Ok decode ->
      Db.Connection.query conn
        (Db.Query.raw ~cypher ~params ~decode ())
      |> Result.map_error (fun cause -> Db_error { operation = "cypher query"; cause }))
