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

let escape_path_token token =
  token
  |> String.split_on_char '~'
  |> String.concat "~0"
  |> String.split_on_char '/'
  |> String.concat "~1"

let path_of_tokens = function
  | [] -> ""
  | tokens ->
      tokens |> List.map escape_path_token
      |> List.map (fun token -> "/" ^ token)
      |> String.concat ""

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

let yaml_number_to_json ~canonical_numbers value =
  match Output.Json.Number.canonical value with
  | Ok canonical ->
      Output.Json.Number (if canonical_numbers then canonical else value)
  | Error message ->
      invalid_arg
        (Printf.sprintf "invalid YAML number %S in projected AST: %s" value
           message)

let rec yaml_to_json_with ~canonical_numbers (yaml : Ast.yaml) =
  match yaml.value with
  | Ast.Yaml_null -> Output.Json.Null
  | Yaml_bool value -> Output.Json.Bool value
  | Yaml_number value -> yaml_number_to_json ~canonical_numbers value
  | Yaml_date value | Yaml_string value -> Output.Json.String value
  | Yaml_list values ->
      Output.Json.List (List.map (yaml_to_json_with ~canonical_numbers) values)
  | Yaml_object fields ->
      Output.Json.Object
        (List.map
           (fun (key, value) ->
             (key, yaml_to_json_with ~canonical_numbers value))
           fields)

let yaml_to_json = yaml_to_json_with ~canonical_numbers:false
let property_json = yaml_to_json_with ~canonical_numbers:true

let classify_json = function
  | Output.Json.Null -> Null
  | Bool _ -> Boolean
  | Int _ | Float _ | Number _ -> Number
  | String _ -> String
  | List _ -> Array
  | Object _ -> Object

(* Observed type for YAML dates must be projected before JSON conversion. *)
let classify_yaml (yaml : Ast.yaml) =
  match yaml.value with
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
  let rec walk tokens (value : Ast.yaml) =
    match value.value with
    | Ast.Yaml_object fields ->
        let self =
          let ordinal = !counter in
          incr counter;
          [
            make ~document_path ~origin:"frontmatter"
              ~path:(path_of_tokens tokens)
              ~ordinal ~value_type:(classify_yaml value) ~value:(property_json value);
          ]
        in
        self
        @ List.concat_map
            (fun (key, child) -> walk (tokens @ [ key ]) child)
            fields
    | Yaml_list values ->
        let self =
          let ordinal = !counter in
          incr counter;
          [
            make ~document_path ~origin:"frontmatter"
              ~path:(path_of_tokens tokens)
              ~ordinal ~value_type:(classify_yaml value) ~value:(property_json value);
          ]
        in
        self
        @ (values
          |> List.mapi (fun index child ->
                 walk (tokens @ [ string_of_int index ]) child)
          |> List.concat)
    | _ ->
        let ordinal = !counter in
        incr counter;
        [
          make ~document_path ~origin:"frontmatter"
            ~path:(path_of_tokens tokens)
            ~ordinal ~value_type:(classify_yaml value) ~value:(property_json value);
        ]
  in
  List.concat_map (fun (key, value) -> walk [ key ] value) fields
