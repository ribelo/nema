module Value = Eta_ladybug.Value
module Row = Eta_ladybug.Row
module Param = Eta_ladybug.Param
module Decode = Eta_ladybug.Decode
module Expr = Eta_ladybug.Expr
module Pattern = Eta_ladybug.Pattern
module Query = Eta_ladybug.Query
module Extension = Eta_ladybug.Extension
module Database = Eta_ladybug.Database
module Connection = Eta_ladybug.Connection
module Pool = Eta_ladybug.Pool

type error =
  | Ladybug of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Schema_mismatch of string
  | Bootstrap_failed of {
      statement : string;
      cause : Eta_ladybug.error;
    }

let pp_error ppf = function
  | Ladybug { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Schema_mismatch message -> Format.pp_print_string ppf message
  | Bootstrap_failed { statement; cause } ->
      Format.fprintf ppf "bootstrap failed while running %S: %a" statement
        Eta_ladybug.pp_error cause

let show_error error = Format.asprintf "%a" pp_error error

let wrap operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Ladybug { operation; cause })

let loaded_names conn =
  Connection.loaded_extensions conn
  |> wrap "list loaded LadybugDB extensions"
  |> Result.map
       (List.map (fun (extension : Extension.loaded) ->
            String.lowercase_ascii extension.name))

let ensure_one conn loaded extension =
  let name = Extension.name extension |> String.lowercase_ascii in
  if List.exists (String.equal name) loaded then Ok ()
  else
    match Connection.install_extension conn extension with
    | Error cause ->
        Error (Ladybug { operation = "install LadybugDB extension " ^ name; cause })
    | Ok () -> (
        match Connection.load_extension conn extension with
        | Error cause ->
            Error (Ladybug { operation = "load LadybugDB extension " ^ name; cause })
        | Ok () -> Ok ())

let ensure_extensions conn extensions =
  match loaded_names conn with
  | Error _ as error -> error
  | Ok loaded ->
      List.fold_left
        (fun result extension ->
          match result with
          | Error _ as error -> error
          | Ok loaded ->
              let name = Extension.name extension |> String.lowercase_ascii in
              ensure_one conn loaded extension
              |> Result.map (fun () ->
                     if List.exists (String.equal name) loaded then loaded
                     else name :: loaded))
        (Ok loaded) extensions
      |> Result.map (fun _ -> ())

let connect_database operation path =
  match Database.open_ ~path with
  | Error cause -> Error (Ladybug { operation = operation ^ " database"; cause })
  | Ok database -> (
      match Connection.connect database with
      | Error cause -> Error (Ladybug { operation = operation ^ " connection"; cause })
      | Ok conn -> Ok conn)

let ensure_schema_extensions conn =
  ensure_extensions conn [ Extension.json; Extension.fts; Extension.vector ]

let schema_mismatch path message =
  Schema_mismatch
    (Printf.sprintf
       "schema mismatch at %s: %s; run indago rebuild to recreate derived state"
       path message)

let exec_bootstrap conn statement =
  match Connection.exec conn statement with
  | Ok () -> Ok ()
  | Error cause -> Error (Bootstrap_failed { statement; cause })

let insert_meta conn ~(embedding_config : Embedding_config.t) =
  let statement =
    "CREATE (:Meta {schema_version: $schema_version, embedding_provider: $embedding_provider, embedding_model: $embedding_model, embedding_dimensions: $embedding_dimensions, embedding_document_input_type: $embedding_document_input_type, embedding_query_input_type: $embedding_query_input_type, embedding_payload_version: $embedding_payload_version, embedding_config_hash: $embedding_config_hash})"
  in
  match
    Connection.exec
      ~params:
        [
          Param.int "schema_version" (Int64.of_int Schema.schema_version);
          Param.string "embedding_provider" embedding_config.provider;
          Param.string "embedding_model" embedding_config.model;
          Param.int "embedding_dimensions"
            (Int64.of_int embedding_config.dimensions);
          Param.string "embedding_document_input_type"
            embedding_config.document_input_type;
          Param.string "embedding_query_input_type"
            embedding_config.query_input_type;
          Param.int "embedding_payload_version"
            (Int64.of_int embedding_config.payload_version);
          Param.string "embedding_config_hash" embedding_config.hash;
        ]
      conn statement
  with
  | Ok () -> Ok ()
  | Error cause -> Error (Bootstrap_failed { statement; cause })

let bootstrap conn ~embedding_config =
  let rec run = function
    | [] -> insert_meta conn ~embedding_config
    | statement :: rest -> (
        match exec_bootstrap conn statement with
        | Ok () -> run rest
        | Error _ as error -> error)
  in
  run (Schema.ddl ~embedding_dimensions:embedding_config.dimensions)

let open_fresh ~path ~embedding_config =
  match connect_database "open fresh vault" path with
  | Error _ as error -> error
  | Ok conn -> (
      match ensure_schema_extensions conn with
      | Error _ as error -> error
      | Ok () -> bootstrap conn ~embedding_config)
      |> Result.map (fun () -> conn)

let read_meta conn =
  let query =
    Query.raw
      ~cypher:
        "MATCH (m:Meta) RETURN m.schema_version, m.embedding_provider, m.embedding_model, m.embedding_dimensions, m.embedding_document_input_type, m.embedding_query_input_type, m.embedding_payload_version, m.embedding_config_hash"
      ~decode:
        Decode.(
          tuple3
            (tuple3 (int "m.schema_version") (string "m.embedding_provider")
               (string "m.embedding_model"))
            (tuple3 (int "m.embedding_dimensions")
               (string "m.embedding_document_input_type")
               (string "m.embedding_query_input_type"))
            (tuple2 (int "m.embedding_payload_version")
               (string "m.embedding_config_hash")))
      ()
  in
  Connection.query conn query

let check_meta path ~(embedding_config : Embedding_config.t) rows =
  match rows with
  | [
   ( (schema_version, stored_provider, stored_model),
     (stored_dimensions, stored_document_input_type, stored_query_input_type),
     (stored_payload_version, stored_hash) );
  ] ->
      let expected_schema_version = Int64.of_int Schema.schema_version in
      let expected_dimensions = Int64.of_int embedding_config.dimensions in
      let expected_payload_version =
        Int64.of_int embedding_config.payload_version
      in
      if schema_version <> expected_schema_version then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored schema_version %Ld, expected %Ld"
                schema_version expected_schema_version))
      else if stored_dimensions <> expected_dimensions then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_dimensions %Ld, expected %Ld"
                stored_dimensions expected_dimensions))
      else if not (String.equal stored_provider embedding_config.provider) then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_provider %S, expected %S"
                stored_provider embedding_config.provider))
      else if not (String.equal stored_model embedding_config.model) then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_model %S, expected %S"
                stored_model embedding_config.model))
      else if
        not
          (String.equal stored_document_input_type
             embedding_config.document_input_type)
      then
        Error
          (schema_mismatch path
             (Printf.sprintf
                "stored embedding_document_input_type %S, expected %S"
                stored_document_input_type
                embedding_config.document_input_type))
      else if
        not
          (String.equal stored_query_input_type
             embedding_config.query_input_type)
      then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_query_input_type %S, expected %S"
                stored_query_input_type embedding_config.query_input_type))
      else if stored_payload_version <> expected_payload_version then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_payload_version %Ld, expected %Ld"
                stored_payload_version expected_payload_version))
      else if not (String.equal stored_hash embedding_config.hash) then
        Error
          (schema_mismatch path
             "stored embedding_config_hash differs from current embedding config")
      else Ok ()
  | [] -> Error (schema_mismatch path "missing Meta row")
  | _ -> Error (schema_mismatch path "multiple Meta rows")

let json_int64 value =
  let min_int64 = Int64.of_int min_int in
  let max_int64 = Int64.of_int max_int in
  if Int64.compare value min_int64 >= 0 && Int64.compare value max_int64 <= 0
  then Output.Json.Int (Int64.to_int value)
  else Output.Json.String (Int64.to_string value)

let rec value_to_json = function
  | Value.Null -> Output.Json.Null
  | Value.Bool value -> Output.Json.Bool value
  | Value.Int value -> json_int64 value
  | Value.Float value -> Output.Json.Float value
  | Value.String value -> Output.Json.String value
  | Value.List values -> Output.Json.List (List.map value_to_json values)
  | Value.Map fields | Value.Struct fields ->
      Output.Json.Object (List.map (fun (key, value) -> (key, value_to_json value)) fields)
  | Value.Node node ->
      Output.Json.Object
        [
          ("id", (match node.Value.id with None -> Output.Json.Null | Some id -> json_int64 id));
          ("labels", Output.Json.List (List.map (fun label -> Output.Json.String label) node.Value.labels));
          ("properties", Output.Json.Object (List.map (fun (key, value) -> (key, value_to_json value)) node.Value.properties));
        ]
  | Value.Rel rel ->
      Output.Json.Object
        [
          ("id", (match rel.Value.id with None -> Output.Json.Null | Some id -> json_int64 id));
          ("src", (match rel.Value.src with None -> Output.Json.Null | Some id -> json_int64 id));
          ("dst", (match rel.Value.dst with None -> Output.Json.Null | Some id -> json_int64 id));
          ("label", (match rel.Value.label with None -> Output.Json.Null | Some label -> Output.Json.String label));
          ("properties", Output.Json.Object (List.map (fun (key, value) -> (key, value_to_json value)) rel.Value.properties));
        ]
  | Value.Path path ->
      Output.Json.Object
        [
          ("nodes", Output.Json.List (List.map (fun node -> value_to_json (Value.Node node)) path.Value.nodes));
          ("rels", Output.Json.List (List.map (fun rel -> value_to_json (Value.Rel rel)) path.Value.rels));
        ]

let quote_float value =
  if Float.is_finite value then
    let text = Printf.sprintf "%.17g" value in
    if String.contains text '.' || String.contains text 'e' || String.contains text 'E'
    then Ok text
    else Ok (text ^ ".0")
  else Error "vector contains non-finite float"

let vector_literal values =
  let rec loop acc = function
    | [] -> Ok ("[" ^ String.concat ", " (List.rev acc) ^ "]")
    | value :: rest -> (
        match quote_float value with
        | Ok text -> loop (text :: acc) rest
        | Error _ as error -> error)
  in
  loop [] values

let open_vault ~path ~embedding_config =
  match connect_database "open vault" path with
  | Error _ as error -> error
  | Ok conn -> (
      match ensure_schema_extensions conn with
      | Error _ as error -> error
      | Ok () -> (
          match read_meta conn with
          | Error cause -> Error (Ladybug { operation = "read Meta row"; cause })
          | Ok rows -> check_meta path ~embedding_config rows))
      |> Result.map (fun () -> conn)
