---
kind: requirement
tags: [embeddings, vectors]
---
# Embeddings

## Intent
Vector search depends on per-SearchChunk embeddings from a single configured
provider and model. Structural indexing queues embedding demand, and a worker
batches each SearchChunk only after its input has remained unchanged for a
configured quiet period. An embedding key covers the complete provider input
and embedding configuration. Only a
complete embedding set compatible with one current Corpus generation becomes
queryable. Dimensionality is fixed at initialization and cannot be migrated in
place. Embeddings are optional: the provider API key comes only from the
environment, and its absence never prevents structural service startup.

## Requirements
- The system shall embed SearchChunks in scheduled batches and queries at query time using a single configured provider and model. ^embd-ce6d
- When no embedding model or dimensions are configured, the system shall use OpenRouter model `qwen/qwen3-embedding-4b` with 2560 dimensions. ^embd-gn53
- The system shall name the hash of complete provider input and embedding configuration `embedding_key`, shall use it as the EmbeddingCache key, and shall request provider output only when that key is absent. ^embd-ksyq
- Each EmbeddingCache record shall store provider output keyed by the complete provider input and embedding configuration. ^embd-cach
- Each SearchChunk shall identify one current Section, carry its embedding key and nullable SearchChunk-specific vector, and reside in the HNSW-indexed table. ^embd-sect
- A non-null `SearchChunk.embedding` shall equal the accepted EmbeddingCache vector for its `embedding_key`. ^embd-sqi4
- When multiple SearchChunks reuse one EmbeddingCache record, the system shall retain a distinct SearchChunk for each source range so vector retrieval does not collapse them into one hit. ^embd-reus
- When a current SearchChunk lacks an embedding for its current content and embedding configuration, the system shall place that work in the embedding queue. ^embd-m7ll
- While the Service is running, the system shall process the embedding queue in a background Eta fiber within the Service process. ^embd-x85t
- When a SearchChunk's current embedding input has remained unchanged for the embedding quiet period configured in Nema's user-level configuration, the system shall make its queued embedding work eligible for batching. ^embd-w5r2
- The system shall change `embedding_input_changed_at` exactly when a SearchChunk's `embedding_key` changes and shall use the persisted timestamp to determine quiet-period eligibility across Service restarts. ^embd-ukwi
- When no embedding quiet period is configured, the system shall use five minutes from the SearchChunk's most recent embedding-input change. ^embd-trl2
- When `nema sync` is invoked, the system shall bypass the embedding quiet period for current queued demand and trigger the Embedding worker immediately. ^embd-el44
- When Rebuild publishes a new embedding queue, the system shall bypass the embedding quiet period and trigger the Embedding worker immediately. ^embd-rbyp
- Before dispatching an embedding batch, the system shall remove superseded demand and shall not request an embedding already present in the cache. ^embd-tf34
- The system shall reject an embedding-provider batch response whose item count is wrong, whose requested item is missing, whose vector contains a non-finite number, or whose vector dimension differs from configured dimensions. ^embd-rsp1
- If an embedding-provider batch response is invalid, then the system shall publish none of that batch, record an actionable provider error, and apply the bounded retry policy. ^embd-rsp2
- The OpenRouter HTTP client shall accept valid embedding batch responses up to 8 MiB while rejecting larger response bodies. ^embd-http1
- When OpenRouter transiently rejects a query embedding request, the system shall retry it with a bounded exponential schedule and shall not retry non-retryable provider failures. ^embd-qrty
- The system shall not truncate, pad, reorder, or partially accept embedding-provider vectors. ^embd-rsp3
- The system shall make an embedding set queryable only when every current SearchChunk has a compatible embedding and the active vector index corresponds to the same committed Corpus generation. ^embd-z8qa
- If the Corpus generation changes while an embedding set is being prepared, then the system shall not publish that set for the superseded generation. ^embd-l7v4
- A current embedding batch shall upsert its compatible cache rows and attach vectors to every matching SearchChunk with one set-oriented Ladybug statement, without per-key or per-chunk database queries, while preserving both FTS and HNSW index membership. ^embd-set1
- The system shall fix embedding dimensionality at initialization, and if it later changes the system shall make vector and hybrid search unavailable and require a rebuild rather than migrate vectors, while keeping structurally compatible BM25 and graph queries available. ^embd-4r9x
- The system shall read the provider API key only from the environment and never from a config file; a missing key at an operation that requires it shall be a clear error. ^embd-fxyq
- If `OPENROUTER_API_KEY` is absent when the Service starts, then the Service shall become structurally ready and report the Embedding worker as unavailable. ^embd-tm3d
- The system shall not build a shadow embedding index when embedding configuration changes in V1. ^embd-wjwa
- The system shall define `search-payload-v1` as `<document title>\n<heading breadcrumb>\n\n<SearchChunk text>` and shall omit the breadcrumb line when the breadcrumb is empty. ^embd-oewn
- The system shall use each SearchChunk's `search-payload-v1` value as `search_text` for both BM25 indexing and document embedding. ^embd-d15m
- When constructing `search_text`, the system shall clip the Document title and heading breadcrumb independently to at most 1,024 UTF-8 bytes, replacing the end of a clipped value with `…`. ^embd-7hcb
- The system shall not add Vault path, Properties, aliases, backlinks, or generated prose to `search_text`. ^embd-4rzl
- Embedding worker health, wall and monotonic deadlines, retry attempts and randomness, quiet-period bypass, and dirty-demand state shall be owned by one abstract worker subsystem rather than independently mutable Service fields. ^embd-own1
- The system shall include the `search-payload-v1` format version in schema and index compatibility and in each embedding key. ^embd-iej4
- When a Section's complete retrieval payload would exceed 32,768 bytes, the system shall derive multiple SearchChunks at Markdown block boundaries and shall use UTF-8-safe splitting when one block still exceeds the remaining payload budget. ^embd-5dan
- The system shall partition a Section into contiguous, non-overlapping SearchChunks so every source byte occurs exactly once, shall produce one empty-text SearchChunk for an empty Section, and shall not truncate Section source content from retrieval. ^embd-kyp7
- Every SearchChunk `search_text` shall be at most 32,768 UTF-8 bytes. ^embd-ntgz
- The 32,768-byte SearchChunk payload limit shall not be configurable in V1. ^embd-lim1
