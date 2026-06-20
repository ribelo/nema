type node_table = {
  name : string;
  columns : (string * string) list;
  primary_key : string option;
}

type rel_table = {
  name : string;
  from_table : string;
  to_table : string;
  properties : (string * string) list;
}

type index_def = {
  name : string;
  create_call : string;
}

let schema_version = 9

let scalar_column_type = function
  | Config.Field_string | Config.Field_enum _ -> "STRING"
  | Field_number -> "FLOAT"
  | Field_bool -> "BOOL"
  | Config.Field_link | Config.Field_link_list ->
      invalid_arg "link fields are not Note columns"

let note_columns config =
  [
    ("id", "STRING");
    ("kind", "STRING");
    ("title", "STRING");
    ("path", "STRING");
    ("filename", "STRING");
    ("zk_id", "STRING");
    ("created", "TIMESTAMP");
    ("modified", "TIMESTAMP");
    ("mtime_ms", "INT64");
    ("content_hash", "STRING");
    ("state", "STRING");
    ("aliases", "STRING[]");
    ("frontmatter", "JSON");
    ("inline_fields", "JSON");
  ]
  @ (config |> Config.declared_scalar_fields
    |> List.map (fun (name, field_type) -> (name, scalar_column_type field_type)))

let node_tables ~config ~embedding_dimensions =
  [
    {
      name = "Note";
      primary_key = Some "id";
      columns = note_columns config;
    };
    {
      name = "NoteField";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("note_id", "STRING");
          ("key", "STRING");
          ("path", "STRING");
          ("ordinal", "INT64");
          ("value_type", "STRING");
          ("string_value", "STRING");
          ("number_value", "FLOAT");
          ("bool_value", "BOOL");
          ("json_value", "JSON");
        ];
    };
    {
      name = "Section";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("note_id", "STRING");
          ("level", "INT8");
          ("heading", "STRING");
          ("heading_fold", "STRING");
          ("heading_id", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("content_hash", "STRING");
          ("text", "STRING");
        ];
    };
    {
      name = "SectionEmbedding";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("note_id", "STRING");
          ("content_hash", "STRING");
          ("embedding", Printf.sprintf "FLOAT[%d]" embedding_dimensions);
          ("embedding_model_id", "STRING");
          ("embedding_config_hash", "STRING");
        ];
    };
    {
      name = "Block";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("note_id", "STRING");
          ("block_id", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("text", "STRING");
        ];
    };
    {
      name = "Tag";
      primary_key = Some "name";
      columns = [ ("name", "STRING"); ("parent", "STRING") ];
    };
    {
      name = "Meta";
      primary_key = Some "schema_version";
      columns =
        [
          ("schema_version", "INT64");
          ("embedding_provider", "STRING");
          ("embedding_model", "STRING");
          ("embedding_dimensions", "INT64");
          ("embedding_document_input_type", "STRING");
          ("embedding_query_input_type", "STRING");
          ("embedding_payload_version", "INT64");
          ("embedding_config_hash", "STRING");
          ("index_rules_hash", "STRING");
        ];
    };
  ]

let configured_relation_table name =
  {
    name;
    from_table = "Note";
    to_table = "Note";
    properties =
      [
        ("source", "STRING");
        ("field", "STRING");
        ("path", "STRING");
        ("field_id", "STRING");
        ("ordinal", "INT64");
      ];
  }

let rel_tables config =
  let built_in =
    [
    {
      name = "LinksTo";
      from_table = "Note";
      to_table = "Note";
      properties = [ ("heading", "STRING"); ("block_id", "STRING") ];
    };
    {
      name = "Embeds";
      from_table = "Note";
      to_table = "Note";
      properties = [ ("heading", "STRING"); ("block_id", "STRING") ];
    };
    {
      name = "LinksToSection";
      from_table = "Note";
      to_table = "Section";
      properties = [];
    };
    {
      name = "LinksToBlock";
      from_table = "Note";
      to_table = "Block";
      properties = [];
    };
    {
      name = "Tagged";
      from_table = "Note";
      to_table = "Tag";
      properties = [ ("source", "STRING") ];
    };
    {
      name = "HasField";
      from_table = "Note";
      to_table = "NoteField";
      properties = [];
    };
    {
      name = "HasSection";
      from_table = "Note";
      to_table = "Section";
      properties = [];
    };
    { name = "HasBlock"; from_table = "Note"; to_table = "Block"; properties = [] };
    {
      name = "ParentSection";
      from_table = "Section";
      to_table = "Section";
      properties = [];
    };
  ]
  in
  built_in @ List.map configured_relation_table (Config.relation_names config)

let column_ddl primary_key (name, kind) =
  match primary_key with
  | Some key when String.equal key name -> name ^ " " ^ kind ^ " PRIMARY KEY"
  | _ -> name ^ " " ^ kind

let node_ddl table =
  let columns = List.map (column_ddl table.primary_key) table.columns in
  "CREATE NODE TABLE " ^ table.name ^ "(" ^ String.concat ", " columns ^ ")"

let rel_ddl table =
  let properties =
    table.properties |> List.map (fun (name, kind) -> name ^ " " ^ kind)
  in
  "CREATE REL TABLE " ^ table.name ^ "(FROM " ^ table.from_table ^ " TO "
  ^ table.to_table
  ^ (match properties with [] -> "" | properties -> ", " ^ String.concat ", " properties)
  ^ ")"

let fts_index =
  {
    name = "fts_section_text";
    create_call = "CALL CREATE_FTS_INDEX('Section', 'fts_section_text', ['text'])";
  }

let vector_index =
  {
    name = "hnsw_section_embedding";
    create_call =
      "CALL CREATE_VECTOR_INDEX('SectionEmbedding', 'hnsw_section_embedding', 'embedding')";
  }

let indexes ~embedding_dimensions:_ = [ fts_index ]

let ddl ~config ~embedding_dimensions =
  List.map node_ddl (node_tables ~config ~embedding_dimensions)
  @ List.map rel_ddl (rel_tables config)
  @ List.map (fun index -> index.create_call) (indexes ~embedding_dimensions)
