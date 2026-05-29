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
        "MATCH (m:Meta) RETURN m.schema_version, m.embedding_dimensions"
      ~decode:Decode.(tuple2 (int "m.schema_version") (int "m.embedding_dimensions"))
      ()
  in
  Connection.query conn query

let check_meta path ~(embedding_config : Embedding_config.t) rows =
  match rows with
  | [ (schema_version, stored_dimensions) ] ->
      let expected_schema_version = Int64.of_int Schema.schema_version in
      let expected_dimensions = Int64.of_int embedding_config.dimensions in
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
      else Ok ()
  | [] -> Error (schema_mismatch path "missing Meta row")
  | _ -> Error (schema_mismatch path "multiple Meta rows")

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
