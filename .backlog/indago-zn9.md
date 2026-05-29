---
id: indago-zn9
title: "D6: Embedding queue and worker"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-28T14:37:56.831Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D6 done — embedding worker via Eta_ai_openrouter.Embeddings with
  search_document input_type, breadcrumb payload, truncation warnings, HNSW
  updates.
dependencies:
  - issue_id: indago-zn9
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:55.535Z
    created_by: backlog
  - issue_id: indago-zn9
    depends_on_id: indago-1tn
    type: blocks
    created_at: 2026-05-28T14:38:58.870Z
    created_by: backlog
comments:
  - id: 1
    issue_id: indago-zn9
    author: backlog
    text: "Eta now ships full embeddings:
      Eta_ai.embedding_{input,request,vector,response} types and
      Eta_ai_openrouter.Embeddings.run_with_routing covering both ?input_type
      (asymmetric retrieval) and dimensions (MRL). D6 unblocked on the Eta side.
      Design updated to consume Eta_ai_openrouter.Embeddings directly; no
      Indago-side wrapping of the call."
    created_at: 2026-05-28T21:34:09.139Z
---

# D6: Embedding queue and worker

## description

Embedding phase per inv-i1vd / inv-i3xf. Identify Sections needing a vector (those whose stored embedding_model_id is NULL or differs from the configured model_id, OR whose content_hash differs from the stored Section.content_hash — the cache key is (content_hash, model_id) per inv-i4yg). Build the embedding payload per inv-c9uh (title + breadcrumb + body), truncate per inv-cavi, call Eta's embedding provider, write Section.embedding + Section.embedding_model_id. Resumable: interrupting and rerunning never repeats work for already-vectored sections.

## design

Extend lib/indago/indexer.{ml,mli} with val embed_pending : Connection.t -> http:Eta_http.Client.t -> api_key:Eta_ai.api_key -> ?routing:Eta_ai_openrouter.routing -> ?batch_size:int -> unit -> (summary, error) Eta.Effect.t. Implementation: query Sections WHERE embedding IS NULL OR embedding_model_id <> $configured_model_id; for each batch of N (configurable, default 16): construct payload string per inv-c9uh by joining note title + parent-heading breadcrumb + section text; truncate at byte boundary nearest the model's context window per inv-cavi (with stderr warning containing section ID + truncated bytes); build an Eta_ai.embedding_request with embedding_model = configured model_id, embedding_input = Embedding_texts payloads, dimensions = Some configured_dim per inv-c2na; call Eta_ai_openrouter.Embeddings.run_with_routing ~input_type:"search_document" (per inv-c7sf, overridden by --input-type CLI flag at the call-site); destructure embedding_response.embeddings; for each Embedding_float vec write UPDATE Section SET embedding = $vec, embedding_model_id = $mid WHERE id = $sid via parametrized exec. Resumability: each successful update is committed in its own micro-transaction so an interrupt loses at most the in-flight batch. Reject Embedding_base64 responses with a clear error (we configure encoding_format = Some "float" to get float lists).

## acceptance criteria

embed_pending after D5 has populated Sections computes vectors for every section without one. (content_hash, model_id) cache prevents redundant calls. Interrupting via Ctrl-C and rerunning resumes; no work is repeated. Truncation triggers a structured stderr warning per inv-cavi. Switching the configured model invalidates and re-embeds all sections (because cache key includes model_id) per inv-c4pc. dune runtest passes against a stub embedding provider.
