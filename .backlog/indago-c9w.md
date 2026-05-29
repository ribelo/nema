---
id: indago-c9w
title: "S1: Query embedder (text → vector)"
status: open
priority: 1
issue_type: task
created_at: 2026-05-28T23:11:36.508Z
created_by: backlog
updated_at: 2026-05-28T23:11:50.981Z
dependencies:
  - issue_id: indago-c9w
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:50.981Z
    created_by: backlog
---

# S1: Query embedder (text → vector)

## description

Embed a user query string into a FLOAT[<configured_dim>] vector for the vector retrieval path of `indago search`. Single-text input. Uses asymmetric retrieval per inv-c7sf (input_type=search_query at query time vs search_document at index time).

## design

Add lib/indago/query_embed.{ml,mli}. Public surface: val embed : http:Eta_http.Client.t -> api_key:Eta_ai.api_key -> ?routing:Eta_ai_openrouter.routing -> ?input_type:string -> Config.t -> string -> (float array, error) Eta.Effect.t. Builds Eta_ai.embedding_request with embedding_input = Embedding_text query, embedding_model from Config.embedding_model, dimensions = Some Config.embedding_dimensions, encoding_format = Some "float". Calls Eta_ai_openrouter.Embeddings.run_with_routing with input_type defaulting to "search_query" (overridable for the --input-type CLI flag). Destructures embedding_response.embeddings; expects exactly one Embedding_float entry; returns it as float array. Embedding_base64 is rejected with a clear error. Empty result list is rejected. Mirrors the shape of Indexer.embed_pending's call site so the two are obviously parallel.

## acceptance criteria

Query_embed.embed on a representative query returns a float array whose length equals Config.embedding_dimensions. input_type defaults to "search_query". --input-type override path is exercised in a test (passing input_type="none" must omit the parameter). Empty response and Embedding_base64 each produce a structured error. dune build and dune runtest pass.
