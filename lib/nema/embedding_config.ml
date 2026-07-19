type t = {
  provider : string;
  model : string;
  dimensions : int;
  payload_version : string;
  hash : string;
}

let canonical_without_hash config =
  String.concat "\n"
    [
      "provider=" ^ config.provider;
      "model=" ^ config.model;
      "dimensions=" ^ string_of_int config.dimensions;
      "payload_version=" ^ config.payload_version;
    ]

let hash config = canonical_without_hash config |> Digest.string |> Digest.to_hex

let make ~model ~dimensions =
  let base =
    {
      provider = "openrouter";
      model;
      dimensions;
      payload_version = Schema.search_payload_version;
      hash = "";
    }
  in
  { base with hash = hash base }

let of_config (config : Config.t) =
  make ~model:config.embedding.model ~dimensions:config.embedding.dimensions

let openrouter ~model ~dimensions = make ~model ~dimensions

let canonical config =
  canonical_without_hash config ^ "\nhash=" ^ config.hash
