type t = {
  provider : string;
  model : string;
  dimensions : int;
  document_input_type : string;
  query_input_type : string;
  payload_version : int;
  hash : string;
}

let canonical_without_hash config =
  String.concat "\n"
    [
      "provider=" ^ config.provider;
      "model=" ^ config.model;
      "dimensions=" ^ string_of_int config.dimensions;
      "document_input_type=" ^ config.document_input_type;
      "query_input_type=" ^ config.query_input_type;
      "payload_version=" ^ string_of_int config.payload_version;
    ]

let hash config =
  canonical_without_hash config |> Digest.string |> Digest.to_hex

let of_config (config : Config.t) =
  let base =
    {
      provider = config.embedding_provider;
      model = config.embedding_model;
      dimensions = config.embedding_dimensions;
      document_input_type = "search_document";
      query_input_type = "search_query";
      payload_version = 1;
      hash = "";
    }
  in
  { base with hash = hash base }

let openrouter ~model ~dimensions =
  of_config
    {
      Config.default with
      embedding_model = model;
      embedding_dimensions = dimensions;
    }

let canonical config =
  canonical_without_hash config ^ "\nhash=" ^ config.hash
