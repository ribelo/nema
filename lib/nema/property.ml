type value_type =
  | Object
  | Array
  | Null
  | String
  | Number
  | Boolean
  | Date

type t = {
  id : string;
  document_path : string;
  origin : string;
  path : string;
  ordinal : int;
  value_type : value_type;
  value : Output.Json.t;
}

let value_type_to_string = function
  | Object -> "object"
  | Array -> "array"
  | Null -> "null"
  | String -> "string"
  | Number -> "number"
  | Boolean -> "boolean"
  | Date -> "date"

let value_type_of_string = function
  | "object" -> Some Object
  | "array" -> Some Array
  | "null" -> Some Null
  | "string" -> Some String
  | "number" -> Some Number
  | "boolean" -> Some Boolean
  | "date" -> Some Date
  | _ -> None

let rec yaml_to_json = function
  | Ast.Yaml_null -> Output.Json.Null
  | Yaml_bool value -> Output.Json.Bool value
  | Yaml_number value -> (
      match float_of_string_opt value with
      | Some f when Float.is_finite f ->
          if Float.is_integer f && Float.abs f <= float_of_int max_int then
            Output.Json.Int (int_of_float f)
          else Output.Json.Float f
      | _ -> Output.Json.String value)
  | Yaml_date value | Yaml_string value -> Output.Json.String value
  | Yaml_list values -> Output.Json.List (List.map yaml_to_json values)
  | Yaml_object fields ->
      Output.Json.Object
        (List.map (fun (key, value) -> (key, yaml_to_json value)) fields)

let classify_json = function
  | Output.Json.Null -> Null
  | Bool _ -> Boolean
  | Int _ | Float _ -> Number
  | String _ -> String
  | List _ -> Array
  | Object _ -> Object

(* Observed type for YAML dates must be projected before JSON conversion. *)
let classify_yaml = function
  | Ast.Yaml_null -> Null
  | Yaml_bool _ -> Boolean
  | Yaml_number _ -> Number
  | Yaml_date _ -> Date
  | Yaml_string _ -> String
  | Yaml_list _ -> Array
  | Yaml_object _ -> Object

let make ~document_path ~origin ~path ~ordinal ~value_type ~value =
  {
    id = Ids.property ~document_path ~origin ~path ~ordinal;
    document_path;
    origin;
    path;
    ordinal;
    value_type;
    value;
  }

let project_frontmatter ~document_path fields =
  let counter = ref 0 in
  let rec walk tokens = function
    | Ast.Yaml_object fields as value ->
        let self =
          let ordinal = !counter in
          incr counter;
          [
            make ~document_path ~origin:"frontmatter"
              ~path:(Json_pointer.of_tokens tokens)
              ~ordinal ~value_type:(classify_yaml value) ~value:(yaml_to_json value);
          ]
        in
        self
        @ List.concat_map
            (fun (key, child) -> walk (tokens @ [ key ]) child)
            fields
    | Yaml_list values as value ->
        let self =
          let ordinal = !counter in
          incr counter;
          [
            make ~document_path ~origin:"frontmatter"
              ~path:(Json_pointer.of_tokens tokens)
              ~ordinal ~value_type:(classify_yaml value) ~value:(yaml_to_json value);
          ]
        in
        self
        @ (values
          |> List.mapi (fun index child ->
                 walk (tokens @ [ string_of_int index ]) child)
          |> List.concat)
    | value ->
        let ordinal = !counter in
        incr counter;
        [
          make ~document_path ~origin:"frontmatter"
            ~path:(Json_pointer.of_tokens tokens)
            ~ordinal ~value_type:(classify_yaml value) ~value:(yaml_to_json value);
        ]
  in
  List.concat_map (fun (key, value) -> walk [ key ] value) fields

let project_inline ~document_path fields =
  fields
  |> List.mapi (fun ordinal (key, value) ->
         make ~document_path ~origin:"inline"
           ~path:(Json_pointer.of_tokens [ key ])
           ~ordinal ~value_type:String ~value:(Output.Json.String value))
