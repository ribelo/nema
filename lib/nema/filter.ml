type path_op = Path_eq | Path_under
type freshness = Current | Stale
type property_origin = Frontmatter | Inline | Any

type value_type = Null | String | Number | Boolean | Date
type property_op = Exists | Eq of value_type * Output.Json.t
type reference_direction = Outgoing | Incoming

type t =
  | All of t list
  | Any of t list
  | Not of t
  | Path of { op : path_op; value : string }
  | Tag of string
  | Property of {
      origin : property_origin;
      path : string;
      op : property_op;
    }
  | Reference of { direction : reference_direction; document_path : string }
  | Freshness of freshness

type view =
  | V_all of t list
  | V_any of t list
  | V_not of t
  | V_path of { op : path_op; value : string }
  | V_tag of string
  | V_property of {
      origin : property_origin;
      path : string;
      op : property_op;
    }
  | V_reference of { direction : reference_direction; document_path : string }
  | V_freshness of freshness

let view = function
  | All filters -> V_all filters
  | Any filters -> V_any filters
  | Not filter -> V_not filter
  | Path { op; value } -> V_path { op; value }
  | Tag tag -> V_tag tag
  | Property { origin; path; op } -> V_property { origin; path; op }
  | Reference { direction; document_path } ->
      V_reference { direction; document_path }
  | Freshness freshness -> V_freshness freshness

let normalize_vault_path value =
  if value = "" then Error "path must not be empty"
  else if String.contains value '\\' then Error "path must use / separators"
  else if String.starts_with ~prefix:"/" value || String.ends_with ~suffix:"/" value
  then Error "path must not have leading or trailing /"
  else
    let segments = String.split_on_char '/' value in
    if
      List.exists
        (function "" | "." | ".." -> true | _ -> false)
        segments
    then Error "path contains empty, '.', or '..' segment"
    else Ok value

let member_count = function
  | Output.Json.Object fields -> List.length fields
  | _ -> 0

let only_member fields =
  match fields with
  | [ (name, value) ] -> Ok (name, value)
  | [] -> Error "filter object must not be empty"
  | _ -> Error "filter object must contain exactly one member"

let parse_path_op = function
  | "eq" -> Ok Path_eq
  | "under" -> Ok Path_under
  | other -> Error ("unknown path op: " ^ other)

let parse_freshness = function
  | "current" -> Ok Current
  | "stale" -> Ok Stale
  | other -> Error ("unknown freshness: " ^ other)

let parse_origin = function
  | "frontmatter" -> Ok Frontmatter
  | "inline" -> Ok Inline
  | "any" -> Ok Any
  | other -> Error ("unknown property origin: " ^ other)

let parse_value_type = function
  | "null" -> Ok Null
  | "string" -> Ok String
  | "number" -> Ok Number
  | "boolean" -> Ok Boolean
  | "date" -> Ok Date
  | other -> Error ("unknown property value_type: " ^ other)

let validate_json_pointer path =
  if String.equal path "" then Ok ()
  else if not (String.starts_with ~prefix:"/" path) then
    Error "property path must be empty or start with /"
  else
    let rec loop index =
      if index >= String.length path then Ok ()
      else if Char.equal path.[index] '~' then
        if index + 1 >= String.length path then
          Error "property path contains invalid JSON Pointer escape"
        else
          match path.[index + 1] with
          | '0' | '1' -> loop (index + 2)
          | _ -> Error "property path contains invalid JSON Pointer escape"
      else loop (index + 1)
    in
    loop 1

let validate_eq_value value_type value =
  match (value_type, value) with
  | Null, Output.Json.Null -> Ok ()
  | String, Output.Json.String _ -> Ok ()
  | Boolean, Output.Json.Bool _ -> Ok ()
  | Number, Output.Json.Int _ -> Ok ()
  | Number, Output.Json.Float f when Float.is_finite f -> Ok ()
  | Number, Output.Json.Number value ->
      Result.map (fun _ -> ()) (Output.Json.Number.canonical value)
  | Date, Output.Json.String text ->
      if Frontmatter.is_iso_date text then
        (* Reject impossible calendar dates by round-tripping through Unix. *)
        (try
           Scanf.sscanf text "%4d-%2d-%2d" (fun y m d ->
               if m < 1 || m > 12 || d < 1 || d > 31 then
                 Error "date value must be a valid Gregorian YYYY-MM-DD"
               else
                 let tm =
                   {
                     Unix.tm_sec = 0;
                     tm_min = 0;
                     tm_hour = 12;
                     tm_mday = d;
                     tm_mon = m - 1;
                     tm_year = y - 1900;
                     tm_wday = 0;
                     tm_yday = 0;
                     tm_isdst = false;
                   }
                 in
                 let _, norm = Unix.mktime tm in
                 if norm.tm_mday = d && norm.tm_mon = m - 1 && norm.tm_year = y - 1900
                 then Ok ()
                 else Error "date value must be a valid Gregorian YYYY-MM-DD")
         with _ -> Error "date value must be a valid Gregorian YYYY-MM-DD")
      else Error "date value must be YYYY-MM-DD"
  | Number, _ -> Error "number value must be a finite JSON number"
  | Null, _ -> Error "null value must be JSON null"
  | String, _ -> Error "string value must be a JSON string"
  | Boolean, _ -> Error "boolean value must be a JSON boolean"
  | Date, _ -> Error "date value must be a JSON string"

let rec count_nodes = function
  | All children | Any children ->
      1 + List.fold_left (fun acc child -> acc + count_nodes child) 0 children
  | Not child -> 1 + count_nodes child
  | Path _ | Tag _ | Property _ | Reference _ | Freshness _ -> 1

let rec parse_filter json =
  match json with
  | Output.Json.Object fields -> (
      match only_member fields with
      | Error _ as error -> error
      | Ok ("all", Output.Json.List values) when values <> [] ->
          let rec loop acc = function
            | [] -> Ok (All (List.rev acc))
            | value :: rest -> (
                match parse_filter value with
                | Error _ as error -> error
                | Ok filter -> loop (filter :: acc) rest)
          in
          loop [] values
      | Ok ("all", Output.Json.List _) -> Error "all filter must be non-empty"
      | Ok ("any", Output.Json.List values) when values <> [] ->
          let rec loop acc = function
            | [] -> Ok (Any (List.rev acc))
            | value :: rest -> (
                match parse_filter value with
                | Error _ as error -> error
                | Ok filter -> loop (filter :: acc) rest)
          in
          loop [] values
      | Ok ("any", Output.Json.List _) -> Error "any filter must be non-empty"
      | Ok ("not", value) -> (
          match parse_filter value with
          | Error _ as error -> error
          | Ok filter -> Ok (Not filter))
      | Ok ("path", Output.Json.Object path_fields) ->
          let names = List.map fst path_fields |> List.sort String.compare in
          if names <> [ "op"; "value" ] then
            Error "path filter requires exactly op and value"
          else
            let find key =
              List.find_map
                (fun (name, value) -> if name = key then Some value else None)
                path_fields
            in
            (match (find "op", find "value") with
            | Some (Output.Json.String op), Some (Output.Json.String value) ->
                let ( let* ) = Result.bind in
                let* op = parse_path_op op in
                let* value = normalize_vault_path value in
                Ok (Path { op; value })
            | _ -> Error "path filter requires string op and value")
      | Ok ("tag", Output.Json.String tag) ->
          if tag = "" then Error "tag must not be empty"
          else if String.starts_with ~prefix:"#" tag then
            Error "tag must not include leading #"
          else Ok (Tag tag)
      | Ok ("freshness", Output.Json.String value) ->
          Result.map (fun freshness -> Freshness freshness) (parse_freshness value)
      | Ok ("reference", Output.Json.Object fields) ->
          let names = List.map fst fields in
          if List.length names <> 2
             || List.sort String.compare names <> [ "direction"; "document_path" ]
          then Error "reference filter requires exactly direction and document_path"
          else
          let find key =
            List.find_map
              (fun (name, value) -> if name = key then Some value else None)
              fields
          in
          (match (find "direction", find "document_path") with
          | Some (Output.Json.String direction), Some (Output.Json.String path)
            ->
              let ( let* ) = Result.bind in
              let* document_path = normalize_vault_path path in
              let* direction =
                match direction with
                | "outgoing" -> Ok Outgoing
                | "incoming" -> Ok Incoming
                | other -> Error ("unknown reference direction: " ^ other)
              in
              Ok (Reference { direction; document_path })
          | _ ->
              Error "reference filter requires direction and document_path strings")
      | Ok ("property", Output.Json.Object fields) ->
          let names = List.map fst fields |> List.sort_uniq String.compare in
          let allowed_exists = ["op"; "origin"; "path"] in
          let allowed_eq = ["op"; "origin"; "path"; "value"; "value_type"] in
          let find key =
            List.find_map
              (fun (name, value) -> if name = key then Some value else None)
              fields
          in
          if List.length names <> List.length fields then
            Error "property filter contains duplicate members"
          else
          (match (find "origin", find "path", find "op") with
          | ( Some (Output.Json.String origin),
              Some (Output.Json.String path),
              Some (Output.Json.String op) ) ->
              let ( let* ) = Result.bind in
              let* origin = parse_origin origin in
              let* () = validate_json_pointer path in
              let* op =
                match op with
                | "exists" ->
                    if find "value_type" <> None || find "value" <> None then
                      Error "exists property filter must not include value fields"
                    else Ok Exists
                | "eq" -> (
                    match (find "value_type", find "value") with
                    | Some (Output.Json.String value_type), Some value ->
                        let* value_type = parse_value_type value_type in
                        let* () = validate_eq_value value_type value in
                        let* value =
                          match value_type with
                          | Number ->
                              Output.Json.Number.canonical (Output.Json.to_string value)
                              |> Result.map (fun value -> Output.Json.Number value)
                          | _ -> Ok value
                        in
                        Ok (Eq (value_type, value))
                    | _ -> Error "eq property filter requires value_type and value")
                | other -> Error ("unknown property op: " ^ other)
              in
              let allowed =
                match op with Exists -> allowed_exists | Eq _ -> allowed_eq
              in
              if List.exists (fun name -> not (List.mem name allowed)) names then
                Error "property filter contains unknown members"
              else Ok (Property { origin; path; op })
          | _ -> Error "property filter requires origin, path, and op")
      | Ok (name, _) -> Error ("unknown filter member: " ^ name))
  | Output.Json.Null -> Error "filter must not be null"
  | _ -> Error "filter must be a JSON object"

let parse = function
  | None -> Ok None
  | Some Output.Json.Null -> Error "filter must not be null"
  | Some json -> (
      match parse_filter json with
      | Error _ as error -> error
      | Ok filter ->
          if count_nodes filter > 64 then Error "filter exceeds 64 expression nodes"
          else Ok (Some filter))
