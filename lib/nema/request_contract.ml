let invalid message =
  Error.make ~code:Error.Invalid_request ~message ()

let validate_object_members ~allowed = function
  | Output.Json.Object fields as body ->
      let seen = Hashtbl.create (List.length fields) in
      let rec loop = function
        | [] -> Ok body
        | (name, _) :: rest ->
            if Hashtbl.mem seen name then
              Error (invalid ("duplicate request member: " ^ name))
            else if not (List.mem name allowed) then
              Error (invalid ("unknown request member: " ^ name))
            else (
              Hashtbl.add seen name ();
              loop rest)
      in
      loop fields
  | _ -> Error (invalid "request body must be an object")

let field name = function
  | Output.Json.Object fields ->
      List.find_map
        (fun (key, value) -> if key = name then Some value else None)
        fields
  | _ -> None

let require_string obj name =
  match field name obj with
  | Some (Output.Json.String value) -> Ok value
  | Some _ -> Error (invalid (name ^ " must be a string"))
  | None -> Error (invalid (name ^ " is required"))

let optional_positive_int obj name ~default =
  match field name obj with
  | None -> Ok default
  | Some (Output.Json.Int n) when n > 0 -> Ok n
  | Some _ -> Error (invalid (name ^ " must be a positive integer"))

let rec ladybug_value_of_json = function
  | Output.Json.Null -> Db.Value.Null
  | Bool value -> Db.Value.Bool value
  | Int value -> Db.Value.Int (Int64.of_int value)
  | Float value -> Db.Value.Float value
  | Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Value.Int value
      | None -> Db.Value.Float (float_of_string value))
  | String value -> Db.Value.String value
  | List values -> Db.Value.List (List.map ladybug_value_of_json values)
  | Object fields ->
      Db.Value.Map
        (List.map
           (fun (name, value) -> (name, ladybug_value_of_json value))
           fields)

let ladybug_param_of_json name = function
  | Output.Json.Null -> Db.Param.null name
  | Bool value -> Db.Param.bool name value
  | Int value -> Db.Param.int name (Int64.of_int value)
  | Float value -> Db.Param.float name value
  | Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Param.int name value
      | None -> Db.Param.float name (float_of_string value))
  | String value -> Db.Param.string name value
  | List values ->
      Db.Param.list name (List.map ladybug_value_of_json values)
  | Object fields ->
      Db.Param.map name
        (List.map
           (fun (field, value) -> (field, ladybug_value_of_json value))
           fields)

let cypher_params body =
  match field "params" body with
  | None -> Ok []
  | Some (Output.Json.Object fields) ->
      let seen = Hashtbl.create (List.length fields) in
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | (name, value) :: rest ->
            if Hashtbl.mem seen name then
              Error (invalid ("duplicate Cypher parameter: " ^ name))
            else (
              Hashtbl.add seen name ();
              loop (ladybug_param_of_json name value :: acc) rest)
      in
      loop [] fields
  | Some _ -> Error (invalid "params must be an object")

let require_empty_object = function
  | Output.Json.Object [] -> Ok ()
  | Object _ -> Error (invalid "request body must be an empty object")
  | _ -> Error (invalid "request body must be an object")
