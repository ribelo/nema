module Value = Eta_ladybug.Value
module Row = Eta_ladybug.Row
module Param = Eta_ladybug.Param
module Decode = Eta_ladybug.Decode
module Expr = Eta_ladybug.Expr
module Pattern = Eta_ladybug.Pattern
module Query = Eta_ladybug.Query
module Extension = Eta_ladybug.Extension
module Database = Eta_ladybug.Database

(* Ladybug keeps the database file mmapped until Database.close. Connection.close
   alone is not enough for reopen-in-process. Track databases by connection. *)
let databases_by_conn : (Eta_ladybug.Connection.t * Database.t) list ref = ref []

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
  | Rebuild_required of string

type open_status = {
  conn : Connection.t;
  embedding_compatible : bool;
  rebuild_required : string option;
}

let pp_error ppf = function
  | Ladybug { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Schema_mismatch message | Rebuild_required message ->
      Format.pp_print_string ppf message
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
        Error
          (Ladybug { operation = "install LadybugDB extension " ^ name; cause })
    | Ok () -> (
        match Connection.load_extension conn extension with
        | Error cause ->
            Error
              (Ladybug { operation = "load LadybugDB extension " ^ name; cause })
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
      | Error cause ->
          ignore (Database.close database);
          Error (Ladybug { operation = operation ^ " connection"; cause })
      | Ok conn ->
          databases_by_conn := (conn, database) :: !databases_by_conn;
          Ok conn)

let close_connection conn =
  (match Connection.close conn with
  | Ok () -> ()
  | Error cause ->
      Output.Stderr.error
        (Format.asprintf "closing database connection failed: %a"
           Eta_ladybug.pp_error cause));
  let rec take acc = function
    | [] -> List.rev acc
    | (c, database) :: rest when c == conn ->
        (match Database.close database with
        | Ok () -> ()
        | Error cause ->
            Output.Stderr.error
              (Format.asprintf "closing database failed: %a" Eta_ladybug.pp_error
                 cause));
        List.rev_append acc rest
    | item :: rest -> take (item :: acc) rest
  in
  databases_by_conn := take [] !databases_by_conn

let checkpoint conn =
  match Connection.exec conn "CHECKPOINT" with
  | Ok () -> Ok ()
  | Error cause ->
      Error (Ladybug { operation = "checkpoint database publication"; cause })

let with_checkpoint_on_commit conn ~operation f =
  match Connection.exec conn "CALL checkpoint_threshold=1" with
  | Error cause -> Error cause
  | Ok () ->
      Fun.protect
        ~finally:(fun () ->
          match Connection.exec conn "CALL checkpoint_threshold=16777216" with
          | Ok () -> ()
          | Error cause ->
              Output.Stderr.error
                (Format.asprintf
                   "%s: restoring the checkpoint threshold failed: %a"
                   operation Eta_ladybug.pp_error cause))
        f

let ensure_schema_extensions conn =
  ensure_extensions conn [ Extension.json; Extension.fts; Extension.vector ]

let exec_bootstrap conn statement =
  let changes_extension_index =
    List.exists
      (fun prefix -> String.starts_with ~prefix statement)
      [
        "CALL CREATE_FTS_INDEX";
        "CALL CREATE_VECTOR_INDEX";
        "CALL DROP_FTS_INDEX";
        "CALL DROP_VECTOR_INDEX";
      ]
  in
  let result =
    if changes_extension_index then
      with_checkpoint_on_commit conn ~operation:"extension-index schema change"
        (fun () -> Connection.exec conn statement)
    else Connection.exec conn statement
  in
  match result with
  | Ok () -> Ok ()
  | Error cause -> Error (Bootstrap_failed { statement; cause })

let insert_meta conn ~(embedding_config : Embedding_config.t) =
  let statement =
    "CREATE (:Meta {id: 'meta', schema_version: $schema_version, corpus_generation: 0, embedding_config_hash: $embedding_config_hash, embedding_generation: NULL, embedding_ready: false})"
  in
  match
    Connection.exec
      ~params:
        [
          Param.int "schema_version" (Int64.of_int Schema.schema_version);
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
  match run (Schema.ddl ~embedding_dimensions:embedding_config.dimensions) with
  | Error _ as error -> error
  | Ok () -> checkpoint conn

let catalog_tables conn =
  let statement = "CALL SHOW_TABLES() RETURN *" in
  match Connection.query_rows conn statement with
  | Error cause -> Error (Bootstrap_failed { statement; cause })
  | Ok rows ->
      List.fold_left
        (fun result row ->
          let ( let* ) = Result.bind in
          let* tables = result in
          match (Row.string "name" row, Row.string "type" row) with
          | Some name, Some kind -> Ok ((name, kind) :: tables)
          | _ -> Error (Schema_mismatch "invalid SHOW_TABLES row"))
        (Ok []) rows
      |> Result.map List.rev

let catalog_strings conn statement =
  match Connection.query_rows conn statement with
  | Error cause -> Error (Bootstrap_failed { statement; cause })
  | Ok rows ->
      Ok
        (List.concat_map
           (fun row ->
             List.filter_map
               (function _, Value.String value -> Some value | _ -> None)
               row)
           rows)

let row_string_any names row =
  List.find_map (fun name -> Row.string name row) names

let row_value_any names row =
  List.find_map (fun name -> Row.get name row) names

type catalog_index = {
  table_name : string;
  index_name : string;
  index_type : string;
  property_names : string list;
}

let catalog_indexes conn =
  let statement = "CALL SHOW_INDEXES() RETURN *" in
  match Connection.query_rows conn statement with
  | Error cause -> Error (Bootstrap_failed { statement; cause })
  | Ok rows ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | row :: rest -> (
            match
              ( row_string_any [ "table_name"; "table name" ] row,
                row_string_any [ "index_name"; "index name" ] row,
                row_string_any [ "index_type"; "index type" ] row,
                row_value_any [ "property_names"; "property names" ] row )
            with
            | ( Some table_name,
                Some index_name,
                Some index_type,
                Some (Value.List property_values) ) -> (
                match
                  List.fold_left
                    (fun result -> function
                      | Value.String value ->
                          Result.map (fun values -> value :: values) result
                      | _ -> Error ())
                    (Ok []) property_values
                with
                | Ok property_names ->
                    loop
                      ({
                         table_name;
                         index_name;
                         index_type;
                         property_names = List.rev property_names;
                       }
                      :: acc)
                      rest
                | Error () ->
                    Error (Schema_mismatch "invalid SHOW_INDEXES row"))
            | _ -> Error (Schema_mismatch "invalid SHOW_INDEXES row"))
      in
      loop [] rows

type catalog_column = {
  column_name : string;
  column_type : string;
  primary_key : bool;
}

let catalog_columns conn table_name =
  let statement = Printf.sprintf "CALL TABLE_INFO('%s') RETURN *" table_name in
  match Connection.query_rows conn statement with
  | Error cause -> Error (Bootstrap_failed { statement; cause })
  | Ok rows ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | row :: rest -> (
            match (Row.string "name" row, Row.string "type" row) with
            | Some column_name, Some column_type ->
                let primary_key =
                  match Row.bool "primary key" row with
                  | Some value -> value
                  | None ->
                      Option.value ~default:false (Row.bool "primary_key" row)
                in
                loop ({ column_name; column_type; primary_key } :: acc) rest
            | _ ->
                Error
                  (Schema_mismatch ("invalid TABLE_INFO row for " ^ table_name)))
      in
      loop [] rows

let catalog_connection conn table_name =
  let statement =
    Printf.sprintf "CALL SHOW_CONNECTION('%s') RETURN *" table_name
  in
  match Connection.query_rows conn statement with
  | Error cause -> Error (Bootstrap_failed { statement; cause })
  | Ok [ row ] -> (
      match
        ( row_string_any [ "source table name"; "source_table_name" ] row,
          row_string_any
            [ "destination table name"; "destination_table_name" ]
            row )
      with
      | Some source, Some destination -> Ok (source, destination)
      | _ ->
          Error
            (Schema_mismatch ("invalid SHOW_CONNECTION row for " ^ table_name)))
  | Ok _ ->
      Error
        (Schema_mismatch
           ("invalid SHOW_CONNECTION row count for " ^ table_name))

let physical_schema_error conn ~embedding_dimensions =
  match catalog_tables conn with
  | Error error -> Some (show_error error)
  | Ok tables ->
      let nodes = Schema.node_tables ~embedding_dimensions in
      let relationships = Schema.rel_tables () in
      let actual =
        List.map (fun (name, kind) -> (name, String.uppercase_ascii kind)) tables
        |> List.sort compare
      in
      let expected =
        (List.map (fun (table : Schema.node_table) -> (table.name, "NODE")) nodes
        @ List.map
            (fun (table : Schema.rel_table) -> (table.name, "REL"))
            relationships)
        |> List.sort compare
      in
      if actual <> expected then Some "physical table schema is incomplete or unexpected"
      else
        let validate_columns table_name expected =
          match catalog_columns conn table_name with
          | Error message -> Error message
          | Ok actual ->
              let normalize columns =
                List.map
                  (fun column ->
                    ( column.column_name,
                      String.uppercase_ascii column.column_type,
                      column.primary_key ))
                  columns
                |> List.sort compare
              in
              if normalize actual = normalize expected then Ok ()
              else Error (Schema_mismatch (table_name ^ " columns differ"))
        in
        let node_error =
          List.find_map
            (fun (table : Schema.node_table) ->
              let expected =
                List.map
                  (fun (name, column_type) ->
                    {
                      column_name = name;
                      column_type;
                      primary_key =
                        Option.equal String.equal table.primary_key (Some name);
                    })
                  table.columns
              in
              match validate_columns table.name expected with
              | Ok () -> None
              | Error error -> Some (show_error error))
            nodes
        in
        match node_error with
        | Some message -> Some message
        | None ->
            let relationship_error =
              List.find_map
                (fun (table : Schema.rel_table) ->
                  let expected =
                    List.map
                      (fun (name, column_type) ->
                        {
                          column_name = name;
                          column_type;
                          primary_key = false;
                        })
                      table.properties
                  in
                  match validate_columns table.name expected with
                  | Error error -> Some (show_error error)
                  | Ok () -> (
                      match catalog_connection conn table.name with
                      | Ok (source, destination)
                        when source = table.from_table
                             && destination = table.to_table ->
                          None
                      | Ok _ -> Some (table.name ^ " endpoints differ")
                      | Error error -> Some (show_error error)))
                relationships
            in
            (match relationship_error with
            | Some message -> Some message
            | None -> (
                match catalog_indexes conn with
                | Error error -> Some (show_error error)
                | Ok indexes ->
                    let is_type needle index =
                      String_util.contains_substring ~needle
                        (String.uppercase_ascii index.index_type)
                    in
                    let valid = function
                      | {
                          table_name = "SearchChunk";
                          index_name = "fts_search_chunk_text";
                          property_names = [ "search_text" ];
                          _;
                        } as index ->
                          is_type "FTS" index
                      | {
                          table_name = "SearchChunk";
                          index_name = "hnsw_search_chunk_embedding";
                          property_names = [ "embedding" ];
                          _;
                        } as index ->
                          is_type "HNSW" index || is_type "VECTOR" index
                      | _ -> false
                    in
                    if List.length indexes = 2 && List.for_all valid indexes then None
                    else Some "physical search indexes differ"))

let rebuild_schema_in_place conn ~(embedding_config : Embedding_config.t) =
  let ( let* ) = Result.bind in
  let* tables = catalog_tables conn in
  let expected_tables =
    List.map (fun (table : Schema.node_table) -> (table.name, "NODE"))
      (Schema.node_tables ~embedding_dimensions:embedding_config.dimensions)
    @ List.map (fun (table : Schema.rel_table) -> (table.name, "REL"))
        (Schema.rel_tables ())
  in
  let normalize tables =
    tables
    |> List.map (fun (name, kind) -> (name, String.uppercase_ascii kind))
    |> List.sort compare
  in
  let unexpected () =
    Error
      (Rebuild_required
         "database physical state is unexpected; delete the derived database and recreate it")
  in
  if normalize tables <> normalize expected_tables then unexpected ()
  else
    let* indexes = catalog_indexes conn in
    let expected_indexes =
      [
        ("SearchChunk", Schema.fts_index.name);
        ("SearchChunk", Schema.vector_index.name);
      ]
      |> List.sort compare
    in
    let actual_indexes =
      indexes
      |> List.map (fun index -> (index.table_name, index.index_name))
      |> List.sort compare
    in
    if actual_indexes <> expected_indexes then unexpected ()
    else
      let statements =
        [
          "CALL DROP_FTS_INDEX('SearchChunk', 'fts_search_chunk_text')";
          "CALL DROP_VECTOR_INDEX('SearchChunk', 'hnsw_search_chunk_embedding')";
        ]
        @ List.rev_map
            (fun (table : Schema.rel_table) -> "DROP TABLE " ^ table.name)
            (Schema.rel_tables ())
        @ List.rev_map
            (fun (table : Schema.node_table) -> "DROP TABLE " ^ table.name)
            (Schema.node_tables
               ~embedding_dimensions:embedding_config.dimensions)
      in
      let rec drop = function
        | [] -> bootstrap conn ~embedding_config
        | statement :: rest ->
            (match exec_bootstrap conn statement with
            | Ok () -> drop rest
            | Error _ as error -> error)
      in
      drop statements

let open_fresh ~path ~embedding_config =
  match connect_database "open fresh database" path with
  | Error _ as error -> error
  | Ok conn -> (
      match ensure_schema_extensions conn with
      | Error _ as error ->
          close_connection conn;
          error
      | Ok () -> (
          match bootstrap conn ~embedding_config with
          | Error _ as error ->
              close_connection conn;
              error
          | Ok () -> Ok conn))

let read_meta conn =
  let query =
    Query.raw
      ~cypher:
        "MATCH (m:Meta {id: 'meta'}) RETURN m.schema_version, m.corpus_generation, m.embedding_config_hash, m.embedding_generation, m.embedding_ready"
      ~decode:
        Decode.(
          tuple2
            (tuple3 (int "m.schema_version") (int "m.corpus_generation")
               (string "m.embedding_config_hash"))
            (tuple2 (value "m.embedding_generation") (bool "m.embedding_ready")))
      ()
  in
  Connection.query conn query

let open_existing ~path ~embedding_config =
  if not (Sys.file_exists path) then
    match open_fresh ~path ~embedding_config with
    | Error _ as error -> error
    | Ok conn ->
        Ok { conn; embedding_compatible = true; rebuild_required = None }
  else
    match connect_database "open database" path with
    | Error _ as error -> error
    | Ok conn -> (
        match ensure_schema_extensions conn with
        | Error _ as error ->
            close_connection conn;
            error
        | Ok () -> (
            match read_meta conn with
            | Error cause ->
                Ok
                  {
                    conn;
                    embedding_compatible = false;
                    rebuild_required =
                      Some
                        ("cannot read Meta row: " ^ Eta_ladybug.show_error cause
                       ^ "; run `nema rebuild`");
                  }
            | Ok [] ->
                Ok
                  {
                    conn;
                    embedding_compatible = false;
                    rebuild_required = Some "missing Meta row; run `nema rebuild`";
                  }
            | Ok
                [
                  ( (schema_version, _generation, stored_hash),
                    (_embedding_generation, _ready) );
                ] ->
                let expected = Int64.of_int Schema.schema_version in
                if schema_version <> expected then
                  let reason =
                    Printf.sprintf
                      "stored schema_version %Ld is incompatible with %Ld; run `nema rebuild`"
                      schema_version expected
                  in
                  Ok
                    {
                      conn;
                      embedding_compatible = false;
                      rebuild_required = Some reason;
                    }
                else
                  let compatible =
                    String.equal stored_hash embedding_config.hash
                  in
                  (match
                     physical_schema_error conn
                       ~embedding_dimensions:embedding_config.dimensions
                   with
                  | Some reason ->
                      Ok
                        {
                          conn;
                          embedding_compatible = false;
                          rebuild_required =
                            Some (reason ^ "; run `nema rebuild`");
                        }
                  | None ->
                      Ok
                        {
                          conn;
                          embedding_compatible = compatible;
                          rebuild_required = None;
                        })
            | Ok _ ->
                close_connection conn;
                Error (Schema_mismatch "multiple Meta rows")))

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
      Output.Json.Object
        (List.map (fun (key, value) -> (key, value_to_json value)) fields)
  | Value.Node node ->
      Output.Json.Object
        [
          ( "id",
            match node.Value.id with
            | None -> Output.Json.Null
            | Some id -> json_int64 id );
          ( "labels",
            Output.Json.List
              (List.map (fun label -> Output.Json.String label) node.Value.labels)
          );
          ( "properties",
            Output.Json.Object
              (List.map
                 (fun (key, value) -> (key, value_to_json value))
                 node.Value.properties) );
        ]
  | Value.Rel rel ->
      Output.Json.Object
        [
          ( "id",
            match rel.Value.id with
            | None -> Output.Json.Null
            | Some id -> json_int64 id );
          ( "src",
            match rel.Value.src with
            | None -> Output.Json.Null
            | Some id -> json_int64 id );
          ( "dst",
            match rel.Value.dst with
            | None -> Output.Json.Null
            | Some id -> json_int64 id );
          ( "label",
            match rel.Value.label with
            | None -> Output.Json.Null
            | Some label -> Output.Json.String label );
          ( "properties",
            Output.Json.Object
              (List.map
                 (fun (key, value) -> (key, value_to_json value))
                 rel.Value.properties) );
        ]
  | Value.Path path ->
      Output.Json.Object
        [
          ( "nodes",
            Output.Json.List
              (List.map (fun node -> value_to_json (Value.Node node)) path.Value.nodes)
          );
          ( "rels",
            Output.Json.List
              (List.map (fun rel -> value_to_json (Value.Rel rel)) path.Value.rels)
          );
        ]

let table_of_labels = function
  | label :: _ -> label
  | [] -> "Node"

(* Embedding dimensions only affect SearchChunk column types; primary keys are
   independent of dimensions. *)
let node_primary_key_columns =
  lazy
    (Schema.node_tables ~embedding_dimensions:1
    |> List.filter_map (fun (table : Schema.node_table) ->
           match table.primary_key with
           | None -> None
           | Some key -> Some (table.name, key)))

let rec collect_nodes acc = function
  | Value.Node node -> node :: acc
  | Value.List values -> List.fold_left collect_nodes acc values
  | Value.Map fields | Value.Struct fields ->
      List.fold_left (fun acc (_, value) -> collect_nodes acc value) acc fields
  | Value.Path path ->
      List.fold_left (fun acc node -> node :: acc) acc path.Value.nodes
  | Value.Rel _ | Value.Null | Value.Bool _ | Value.Int _ | Value.Float _
  | Value.String _ ->
      acc

let rec primary_key_property_to_json = function
  | Value.Null -> Output.Json.Null
  | Value.Bool value -> Output.Json.Bool value
  | Value.Int value -> json_int64 value
  | Value.Float value -> Output.Json.Float value
  | Value.String value -> Output.Json.String value
  | Value.List values ->
      Output.Json.List (List.map primary_key_property_to_json values)
  | other ->
      (* Primary keys are scalars in the fixed schema; fall back defensively. *)
      value_to_json other

let primary_key_json (node : Value.node) =
  let table = table_of_labels node.Value.labels in
  match List.assoc_opt table (Lazy.force node_primary_key_columns) with
  | None -> None
  | Some key -> (
      match List.assoc_opt key node.Value.properties with
      | None -> None
      | Some value -> Some (primary_key_property_to_json value))

let endpoint_json ~pk_by_id id_opt =
  match id_opt with
  | None -> Output.Json.Null
  | Some id -> (
      match Hashtbl.find_opt pk_by_id id with
      | Some value -> value
      (* Prefer null over leaking Ladybug internal ids (cyph-tag2). *)
      | None -> Output.Json.Null)

let rec cypher_value_to_json_with pk_by_id = function
  | Value.Null -> Output.Json.Null
  | Value.Bool value -> Output.Json.Bool value
  | Value.Int value -> json_int64 value
  | Value.Float value -> Output.Json.Float value
  | Value.String value -> Output.Json.String value
  | Value.List values ->
      Output.Json.List (List.map (cypher_value_to_json_with pk_by_id) values)
  | Value.Map fields | Value.Struct fields ->
      Output.Json.Object
        (List.map
           (fun (key, value) -> (key, cypher_value_to_json_with pk_by_id value))
           fields)
  | Value.Node node ->
      Output.Json.Object
        [
          ("$type", Output.Json.String "node");
          ("table", Output.Json.String (table_of_labels node.Value.labels));
          ( "properties",
            Output.Json.Object
              (List.map
                 (fun (key, value) ->
                   (key, cypher_value_to_json_with pk_by_id value))
                 node.Value.properties) );
        ]
  | Value.Rel rel ->
      Output.Json.Object
        [
          ("$type", Output.Json.String "relationship");
          ( "table",
            Output.Json.String
              (match rel.Value.label with None -> "REL" | Some label -> label) );
          ("source", endpoint_json ~pk_by_id rel.Value.src);
          ("target", endpoint_json ~pk_by_id rel.Value.dst);
          ( "properties",
            Output.Json.Object
              (List.map
                 (fun (key, value) ->
                   (key, cypher_value_to_json_with pk_by_id value))
                 rel.Value.properties) );
        ]
  | Value.Path path ->
      (* Paths carry their endpoint nodes; fold them into the PK map first so
         relationship source/target encode as primary keys (cyph-tag2). *)
      List.iter
        (fun (node : Value.node) ->
          match node.Value.id with
          | None -> ()
          | Some id -> (
              match primary_key_json node with
              | None -> ()
              | Some value -> Hashtbl.replace pk_by_id id value))
        path.Value.nodes;
      Output.Json.Object
        [
          ("$type", Output.Json.String "path");
          ( "nodes",
            Output.Json.List
              (List.map
                 (fun node -> cypher_value_to_json_with pk_by_id (Value.Node node))
                 path.Value.nodes) );
          ( "relationships",
            Output.Json.List
              (List.map
                 (fun rel -> cypher_value_to_json_with pk_by_id (Value.Rel rel))
                 path.Value.rels) );
        ]

let register_node_pks pk_by_id nodes =
  List.iter
    (fun (node : Value.node) ->
      match node.Value.id with
      | None -> ()
      | Some id -> (
          match primary_key_json node with
          | None -> ()
          | Some pk -> Hashtbl.replace pk_by_id id pk))
    nodes

let pack_internal_id_value = function
  | Value.Map fields | Value.Struct fields -> (
      let field name =
        match List.assoc_opt name fields with
        | Some (Value.Int value) -> Some value
        | _ -> None
      in
      match (field "table", field "offset") with
      | Some table_id, Some offset
        when table_id >= 0L && table_id <= 0xffffffffL && offset >= 0L
             && offset <= 0xffffffffL ->
          Some
            (Int64.logor
               (Int64.shift_left table_id 32)
               offset)
      | _ -> None)
  | _ -> None

let rec value_has_relationship = function
  | Value.Rel _ -> true
  | Value.Path path -> path.Value.rels <> []
  | Value.List values -> List.exists value_has_relationship values
  | Value.Map fields | Value.Struct fields ->
      List.exists (fun (_, value) -> value_has_relationship value) fields
  | Value.Node _ | Value.Null | Value.Bool _ | Value.Int _ | Value.Float _
  | Value.String _ ->
      false

let row_needs_endpoint_index row =
  List.exists (fun (_, value) -> value_has_relationship value) row

let rows_need_endpoint_index rows =
  List.exists row_needs_endpoint_index rows

let invalid_cypher_value message =
  Error
    (Ladybug
       {
         operation = "encode Cypher result";
         cause = Eta_ladybug.Invalid_value message;
       })

let rec validate_relationship_endpoints pk_by_id = function
  | Value.Rel rel ->
      let validate_endpoint name = function
        | None -> invalid_cypher_value ("relationship has no " ^ name ^ " endpoint")
        | Some id when Hashtbl.mem pk_by_id id -> Ok ()
        | Some _ ->
            invalid_cypher_value
              ("relationship " ^ name ^ " endpoint has no public primary key")
      in
      Result.bind (validate_endpoint "source" rel.Value.src) (fun () ->
          validate_endpoint "target" rel.Value.dst)
  | Value.Path path ->
      let rec loop = function
        | [] -> Ok ()
        | rel :: rest ->
            Result.bind
              (validate_relationship_endpoints pk_by_id (Value.Rel rel))
              (fun () -> loop rest)
      in
      loop path.Value.rels
  | Value.List values ->
      let rec loop = function
        | [] -> Ok ()
        | value :: rest ->
            Result.bind (validate_relationship_endpoints pk_by_id value) (fun () ->
                loop rest)
      in
      loop values
  | Value.Map fields | Value.Struct fields ->
      validate_relationship_endpoints pk_by_id
        (Value.List (List.map snd fields))
  | Value.Node _ | Value.Null | Value.Bool _ | Value.Int _ | Value.Float _
  | Value.String _ ->
      Ok ()

let load_primary_key_index conn =
  (* Build internal-id → primary-key map. Prefer scalar projections so we do not
     depend on full-node Arrow export for endpoint resolution (cyph-tag2). *)
  let pk_by_id = Hashtbl.create 256 in
  let rec load = function
    | [] -> Ok pk_by_id
    | (table, key) :: rest -> (
        let cypher =
          Printf.sprintf
            "MATCH (n:%s) RETURN id(n) AS iid, n.%s AS pk" table key
        in
        let query =
          Query.raw ~cypher
            ~decode:Decode.(tuple2 (value "iid") (value "pk"))
            ()
        in
        match Connection.query conn query with
        | Error cause ->
            Error (Ladybug { operation = "load cypher endpoint index"; cause })
        | Ok rows ->
            let rec add_rows = function
              | [] -> load rest
              | (iid, Value.String pk) :: rows -> (
                  match pack_internal_id_value iid with
                  | None ->
                      Error
                        (Ladybug
                           {
                             operation = "load cypher endpoint index";
                             cause =
                               Eta_ladybug.Invalid_value
                                 ("invalid internal id for " ^ table);
                           })
                  | Some id ->
                      Hashtbl.replace pk_by_id id (Output.Json.String pk);
                      add_rows rows)
              | (_iid, _pk) :: _ ->
                  Error
                    (Ladybug
                       {
                         operation = "load cypher endpoint index";
                         cause =
                           Eta_ladybug.Invalid_value
                             ("invalid primary key for " ^ table);
                       })
            in
            add_rows rows)
  in
  load (Lazy.force node_primary_key_columns)

let cypher_value_to_json ?pk_by_id value =
  let pk_by_id =
    match pk_by_id with
    | Some table -> table
    | None -> Hashtbl.create 8
  in
  register_node_pks pk_by_id (collect_nodes [] value);
  cypher_value_to_json_with pk_by_id value

let cypher_row_to_json ?pk_by_id (row : (string * Value.t) list) =
  let pk_by_id =
    match pk_by_id with
    | Some table -> table
    | None -> Hashtbl.create 16
  in
  List.iter
    (fun (_, value) -> register_node_pks pk_by_id (collect_nodes [] value))
    row;
  Result.map
    (fun () ->
      Output.Json.Object
        (List.map
           (fun (name, value) ->
             (name, cypher_value_to_json_with pk_by_id value))
           row))
    (validate_relationship_endpoints pk_by_id (Value.List (List.map snd row)))

let quote_float value =
  if Float.is_finite value then
    let text = Printf.sprintf "%.17g" value in
    if
      String.contains text '.' || String.contains text 'e'
      || String.contains text 'E'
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
