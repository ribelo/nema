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

let schema_version = 2
let search_payload_version = "search-payload-v1"

let node_tables ~embedding_dimensions =
  let embedding_type = Printf.sprintf "FLOAT[%d]" embedding_dimensions in
  [
    {
      name = "Document";
      primary_key = Some "path";
      columns =
        [
          ("path", "STRING");
          ("title", "STRING");
          ("source", "STRING");
          (* STRING JSON text: Ladybug Arrow cannot export JSON columns on nodes. *)
          ("frontmatter", "STRING");
          ("content_hash", "STRING");
          ("state", "STRING");
        ];
    };
    {
      name = "Section";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("document_path", "STRING");
          ("level", "INT64");
          ("heading", "STRING");
          ("heading_breadcrumb", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("text", "STRING");
          ("content_hash", "STRING");
        ];
    };
    {
      name = "Block";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("document_path", "STRING");
          ("block_id", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("text", "STRING");
        ];
    };
    {
      name = "Property";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("document_path", "STRING");
          ("origin", "STRING");
          ("path", "STRING");
          ("ordinal", "INT64");
          ("value_type", "STRING");
          (* STRING JSON text for Arrow/Cypher node export compatibility. *)
          ("value", "STRING");
        ];
    };
    {
      name = "Reference";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("document_path", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("origin", "STRING");
          ("property_path", "STRING");
          ("raw_target", "STRING");
          ("display_text", "STRING");
          ("kind", "STRING");
          ("fragment_kind", "STRING");
          ("fragment", "STRING");
        ];
    };
    {
      name = "Tag";
      primary_key = Some "key";
      columns = [ ("key", "STRING"); ("display", "STRING") ];
    };
    {
      name = "OpaqueContent";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("document_path", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("syntax_hint", "STRING");
          ("raw_source", "STRING");
        ];
    };
    {
      name = "SearchChunk";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("section_id", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("text", "STRING");
          ("search_text", "STRING");
          ("embedding_key", "STRING");
          ("embedding_input_changed_at", "TIMESTAMP");
          ("embedding", embedding_type);
        ];
    };
    {
      name = "EmbeddingCache";
      primary_key = Some "key";
      columns =
        [
          ("key", "STRING");
          ("embedding_config_hash", "STRING");
          ("vector", embedding_type);
        ];
    };
    {
      name = "Meta";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("schema_version", "INT64");
          ("corpus_generation", "INT64");
          ("embedding_config_hash", "STRING");
          ("embedding_generation", "INT64");
          ("embedding_ready", "BOOL");
        ];
    };
  ]

let rel_tables () =
  [
    {
      name = "HasSection";
      from_table = "Document";
      to_table = "Section";
      properties = [];
    };
    {
      name = "ParentSection";
      from_table = "Section";
      to_table = "Section";
      properties = [];
    };
    {
      name = "HasBlock";
      from_table = "Document";
      to_table = "Block";
      properties = [];
    };
    {
      name = "HasProperty";
      from_table = "Document";
      to_table = "Property";
      properties = [];
    };
    {
      name = "HasReference";
      from_table = "Document";
      to_table = "Reference";
      properties = [];
    };
    {
      name = "HasOpaqueContent";
      from_table = "Document";
      to_table = "OpaqueContent";
      properties = [];
    };
    {
      name = "Tagged";
      from_table = "Document";
      to_table = "Tag";
      properties = [ ("origin", "STRING") ];
    };
    {
      name = "ParentTag";
      from_table = "Tag";
      to_table = "Tag";
      properties = [];
    };
    {
      name = "ResolvesToDocument";
      from_table = "Reference";
      to_table = "Document";
      properties = [];
    };
    {
      name = "ResolvesToSection";
      from_table = "Reference";
      to_table = "Section";
      properties = [];
    };
    {
      name = "ResolvesToBlock";
      from_table = "Reference";
      to_table = "Block";
      properties = [];
    };
    {
      name = "HasSearchChunk";
      from_table = "Section";
      to_table = "SearchChunk";
      properties = [];
    };
  ]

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
  ^ (match properties with
    | [] -> ""
    | properties -> ", " ^ String.concat ", " properties)
  ^ ")"

let fts_index =
  {
    name = "fts_search_chunk_text";
    create_call =
      "CALL CREATE_FTS_INDEX('SearchChunk', 'fts_search_chunk_text', ['search_text'])";
  }

let vector_index =
  {
    name = "hnsw_search_chunk_embedding";
    create_call =
      "CALL CREATE_VECTOR_INDEX('SearchChunk', 'hnsw_search_chunk_embedding', 'embedding')";
  }

let indexes () = [ fts_index; vector_index ]

let ddl ~embedding_dimensions =
  List.map node_ddl (node_tables ~embedding_dimensions)
  @ List.map rel_ddl (rel_tables ())
  @ List.map (fun index -> index.create_call) (indexes ())
