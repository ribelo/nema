---
kind: requirement
tags: [search, query, graph, cypher]
---
# Search and query

## Intent
Nema is a retrieval and graph service, not an answer engine. Over HTTP it
serves BM25, vector, and hybrid search, graph traversal, and read-only Cypher
over the Vault.
Its Query results are source-grounded evidence: matched content, metadata, and
graph facts. It never calls an LLM; synthesis is the caller's job. Results are
returned in explicitly specified stable orders where doing so is simple. Nema
retains its own query model rather than reproducing Obsidian's search language. In V1,
semantic retrieval is complete or unavailable: vector and hybrid search never
query partial, incompatible, or superseded embedding sets.

## Requirements
- The system shall provide BM25 search, vector search, and their reciprocal-rank-fusion hybrid over SearchChunks. ^srch-hn32
- Internal search execution shall use a closed plan: BM25 carries no vector state, while vector and hybrid carry exactly one of a ready query vector, incompatible-index state, unavailable-provider state, or incomplete-coverage state. ^srch-plan
- `POST /search`, `POST /vsearch`, and `POST /query` shall accept the same composable structured filter expression and shall apply it before internal candidate-depth truncation. ^srch-43x4
- When a search request omits its filter expression, the system shall search the whole Vault. ^srch-1fjy
- `POST /search`, `POST /vsearch`, and `POST /query` shall each accept `{ "query": STRING, "top": POSITIVE_INT?, "filter": FILTER? }`, use `20` when `top` is absent, and return a JSON array of hits. ^srch-http
- A `FILTER` shall be exactly one JSON object member named `all`, `any`, `not`, `path`, `tag`, `property`, `reference`, or `freshness`, with the value shape defined for that member. ^filt-74yj
- A filter `all` or `any` value shall be a non-empty array of filters, a `not` value shall be one filter, and singleton `all` and `any` arrays shall be valid. ^filt-a2bx
- Filter `all` shall mean Document-set intersection, `any` union, and `not` complement relative to every current or stale Document in the request's committed Corpus generation; operand order and repeated predicates shall not affect meaning. ^filt-arfm
- A filter expression shall contain at most 64 expression nodes, counting each Boolean-operator object and leaf-predicate object as one node without separately counting objects nested inside a leaf. ^filt-wv26
- If a filter is null, empty, has an empty `all` or `any`, exceeds 64 nodes, contains a duplicate, additional, or unknown member, or has a malformed value, then the system shall return `invalid_request`. ^filt-aia1
- A syntactically valid leaf whose named path, Tag, Property, or reference-target Document does not occur in the committed Corpus shall evaluate to the empty Document set. ^filt-8znd
- A path leaf shall be exactly `{ "path": { "op": "eq" | "under", "value": STRING } }`, and its value shall be a normalized Vault-relative path with no leading or trailing `/`, backslash, empty segment, `.` or `..` segment, or repeated separator. ^filt-r00r
- Path operation `eq` shall match one complete Document path including its Markdown filename, while `under` shall match Documents beneath one directory on a `/` boundary rather than by string prefix. ^filt-355f
- A Tag leaf shall be exactly `{ "tag": STRING }`, shall reject an empty value or leading `#`, and shall match the case-folded Tag key and all its descendant Tags. ^filt-1p97
- A Property-existence leaf shall be exactly `{ "property": { "origin": "frontmatter" | "inline" | "any", "path": POINTER, "op": "exists" } }` and shall match a Document when any projected Property has that origin and valid RFC 6901 path. ^filt-t8p2
- A Property-equality leaf shall add exactly `"value_type": "null" | "string" | "number" | "boolean" | "date"` and `"value": JSON_SCALAR` to the existence-leaf members with `"op": "eq"`, and shall match only the same observed type and value without coercion. ^filt-hv6j
- Property equality shall require JSON null for `null`, a JSON string for `string`, a JSON Boolean for `boolean`, an RFC 8259 finite JSON number for `number`, and a canonical valid Gregorian `YYYY-MM-DD` JSON string for `date`; numbers shall compare by numeric value and dates shall remain distinct from strings. ^filt-m0q2
- Property `object` and `array` values shall be filterable by `exists` but not by equality, range, ordering, substring, or membership in V1. ^filt-rshm
- A Reference leaf shall be exactly `{ "reference": { "direction": "outgoing" | "incoming", "document_path": STRING } }`, and `document_path` shall satisfy the normalized complete Document-path rules of path `eq`. ^filt-1hh1
- A Reference leaf shall consider resolved `link`, `embed`, and `property` References, shall collapse Section and Block targets to their containing Document, and shall not match unresolved References. ^filt-9i6o
- For a candidate Document, Reference direction `outgoing` shall mean the candidate references `document_path`, while `incoming` shall mean `document_path` references the candidate; self-references shall remain eligible. ^filt-mdzp
- A freshness leaf shall be exactly `{ "freshness": "current" | "stale" }` and shall match `Document.state` exactly. ^srch-0h36
- The system shall evaluate a complete filter against one committed Corpus generation, expand matching Documents to their SearchChunks, and use that same eligible SearchChunk universe for BM25, vector, and both hybrid branches. ^srch-l6zw
- Filtered BM25 shall retain complete-Corpus BM25 statistics and scores while restricting which SearchChunks may be selected. ^srch-dae1
- Filtered vector retrieval shall select candidates from the eligible SearchChunk universe and shall not retrieve a bounded unfiltered candidate list and then discard ineligible entries. ^filt-z1vi
- Filtering shall affect eligibility only and shall not contribute to BM25 score, cosine distance, branch rank, or RRF score. ^filt-vr80
- Each BM25 or hybrid search hit shall expose its ranking as `score`, and each vector search hit shall expose its ranking as `distance`. ^srch-rank
- Each search hit shall contain `search_chunk_id`, `section_id`, `document_path`, `document_title`, `stale`, `heading`, `heading_breadcrumb`, `byte_start`, `byte_end`, `text`, and `backlinks`. ^srch-qry0
- Each `backlinks` entry in a search hit shall contain exactly `document_path` and `document_title`. ^srch-blnk
- A search hit shall include at most five distinct source Documents having resolved incoming link or embed References to the hit's Document. ^srch-bcap
- Search-hit backlinks shall sort by descending count of those References from the source to the hit, then by ascending `document_title` and `document_path`, and shall not use PageRank. ^srch-bord
- The search-hit backlink cap shall not be configurable. ^srch-bcfg
- A search hit shall not contain a redundant `kind` discriminator. ^srch-kind
- A search response shall contain at most two SearchChunks from one Document and may therefore contain fewer than `top` hits. ^srch-4r91
- Every Query result derived from a stale Document shall identify that Document as stale. ^srch-dzui
- The system shall provide graph queries for links, backlinks, tags, orphans, and neighborhood that do not call any embedding provider. ^srch-63uu
- The graph operations shall be `POST /graph/links`, `POST /graph/backlinks`, `POST /graph/tagged`, `POST /graph/orphans`, and `POST /graph/neighborhood`. ^grph-http
- The links, backlinks, and neighborhood operations shall accept `{ "ref": STRING }` and shall resolve `ref` using the same Obsidian basename-or-Vault-path rules as `note show`. ^grph-ref1
- The neighborhood operation shall additionally accept an optional positive `depth` no greater than `10` and shall use `1` when it is absent; tagged shall accept `{ "tag": STRING }`; orphans shall accept an empty JSON object. ^grph-args
- Each graph operation shall return a JSON array and shall represent every Document identity in that array as a normalized Vault path. ^grph-resp
- Each `/graph/links` row shall contain `reference_id`, `kind`, `raw_target`, `resolved`, and `target`, where `target` is null or contains `document_path` and optional `section_id` or `block_id`. ^grph-lrow
- `/graph/links` shall include unresolved link and embed References rather than hide them. ^grph-unrs
- Graph query operations shall return typed link, backlink, tag, orphan, and neighborhood rows; a link target shall be exactly unresolved, Document, Section, or Block, and only the HTTP boundary shall serialize those rows to JSON. ^grph-typ1
- Each `/graph/backlinks` row shall contain `reference_id`, `kind`, and `source_document_path`; each `/graph/tagged` row `document_path` and `tag`; each `/graph/orphans` row `document_path`; and each `/graph/neighborhood` row `document_path` and `distance`. ^grph-rows
- Links, backlinks, tagged, and orphan rows shall sort by ascending relevant path and id fields; neighborhood rows shall sort by ascending distance and then document path. ^grph-ord1
- A current Document shall be an orphan exactly when it has no resolved incoming or outgoing link or embed Reference to a different current Document. ^grph-orph
- Unresolved References, tags, Properties, embedding relationships, and self-links shall not make a Document non-orphan. ^grph-orno
- Graph neighborhood shall traverse resolved link and embed References as undirected Document-to-Document edges and shall collapse Section and Block targets to their parent Document. ^grph-nbr1
- A neighborhood result shall include the seed at distance zero and each reachable Document once at its shortest-hop distance through the requested depth, ignoring unresolved References and self-links. ^grph-nbr2
- Graph neighborhood shall query only edges incident to the current breadth-first frontier rather than materializing every resolved edge in the Corpus. ^grph-bnd1
- Each graph query shall construct a lazy typed Eta effect for its bounded LadybugDB reads; graph rows shall not be fetched while the operation is being assembled. ^grph-eff1
- The system shall never call an LLM and shall return retrieval results and graph data only. ^srch-gjo7
- The system shall not implement Obsidian's native search query language. ^srch-yvco
- BM25 results shall sort by descending `score`, vector results by ascending cosine `distance`, and hybrid results by descending RRF `score`; each tie shall break by ascending `search_chunk_id`. ^srch-ord1
- The system shall not normalize BM25 scores or vector distances into a synthetic common scale. ^srch-norm
- Hybrid search shall assign one-based ranks within each branch, add `1 / (60 + rank)` for each SearchChunk occurrence, fuse the BM25 and vector candidates, and then return at most the highest `top` fused SearchChunks subject to the per-Document cap. ^srch-rrf1
- Direct BM25 and vector retrieval and each hybrid branch shall use `requested_depth = max(100, 5 * top)` and `candidate_depth = min(eligible SearchChunks, requested_depth)`. ^srch-u10w
- BM25 retrieval shall apply filter eligibility and candidate depth inside LadybugDB so the Service never materializes the unbounded FTS result set in OCaml. ^srch-bnd1
- Search execution shall construct one lazy typed Eta effect covering filter eligibility, candidate retrieval, and hit hydration; no LadybugDB query shall run while that effect is being assembled. ^srch-eff1
- Candidate-depth arithmetic shall be checked, and an unrepresentable `5 * top` shall produce `invalid_request`. ^srch-7rzx
- The candidate-depth formula shall be internal and non-configurable, and the system shall not iteratively deepen a search after applying the per-Document cap. ^srch-rmf0
- After candidate ranking, each direct search mode shall apply its stable order, the two-SearchChunks-per-Document cap, and then response `top`; hybrid shall apply RRF union before the same order, cap, and `top` sequence. ^srch-tek4
- The RRF constant `60` shall not be configurable. ^srch-rrf2
- Vector and hybrid search shall execute only while every current SearchChunk has a compatible embedding in the active vector index. ^srch-oici
- The system shall not expose a flag, endpoint, threshold, or fallback that permits vector or hybrid search over partial embedding coverage. ^srch-1bcr
- If embedding coverage is incomplete, then vector and hybrid search shall return a typed `embedding_incomplete` error containing covered and total SearchChunk counts, worker state, and the next scheduled batch time when one is known. ^srch-wu0e
- If the embedding provider is unavailable, then vector and hybrid search shall fail with `embedding_provider_unavailable` while BM25, graph, and read-only Cypher remain available. ^srch-stss
- If embedding coverage is incomplete or query-vector generation fails, then hybrid search shall not fall back to BM25. ^srch-roj0
- A vector or hybrid query shall validate embedding readiness and execute every retrieval branch against one consistent committed Corpus generation. ^srch-pvpo
- If the live embedding configuration is incompatible with the indexed vectors, then vector and hybrid search shall fail with a rebuild instruction while BM25 and graph queries remain available. ^srch-0zum
- The system shall accept read-only Cypher and shall use LadybugDB's prepared-statement read-only classifier as its primary classification mechanism. ^cyph-il7r
- `POST /cypher` shall accept `{ "query": STRING, "params": OBJECT? }` and shall treat an absent `params` as an empty object. ^cyph-http
- A successful Cypher request shall return one JSON array whose elements are row objects and whose keys are the returned column names. ^cyph-rows
- The system shall recursively map Ladybug scalar and container values to JSON and shall use explicit tagged JSON objects for Ladybug nodes, relationships, and paths. ^cyph-json
- A Cypher node shall encode as `{ "$type": "node", "table": STRING, "properties": OBJECT }`; a relationship as `{ "$type": "relationship", "table": STRING, "source": VALUE, "target": VALUE, "properties": OBJECT }`; and a path as `{ "$type": "path", "nodes": ARRAY, "relationships": ARRAY }`. ^cyph-tag1
- A Cypher relationship's `source` and `target` shall be the endpoint node primary-key values, and `$type` shall be reserved only inside tagged graph-value encodings. ^cyph-tag2
- If LadybugDB successfully prepares a user-supplied Cypher statement, then the system shall reject it when the engine classifies it as mutating and shall execute it in auto-transaction mode when the engine classifies it as read-only. ^cyph-xikc
- If LadybugDB cannot prepare a user-supplied Cypher statement for classification, then the system shall execute it inside a LadybugDB `READ ONLY` transaction so the engine prevents mutation. ^cyph-fbck
- The system shall use lexical Cypher validation only to produce earlier diagnostics and shall not treat it as the authority for read-only enforcement. ^cyph-lex1
- The system shall cancel a user-supplied Cypher query after 30 seconds. ^cyph-o5wy
- The system shall not impose a row-count or response-size cap on user-supplied Cypher in V1. ^cyph-zcbr
- Raw read-only Cypher shall query only the fixed physical schema, so that adding a domain or property never changes an existing query's meaning. ^srch-g2pg
- Ordinary search, graph, note, and Cypher results shall not include Corpus-generation fields or custom generation headers. ^srch-gen0
- The system shall not rerank BM25, vector, or RRF results through a subsequent ranking stage. ^srch-n02a
- Search shall include stale evidence in its default candidate universe with no score or distance penalty, no default exclusion, and no freshness tie-break. ^srch-35me
- The Service shall not expose `POST /note/context` in V1; callers requiring context beyond a search hit shall use `POST /note/show`. ^note-2izs
- The Service shall publish a generation-scoped note-resolution index atomically with structural Corpus publication and shall use that snapshot for note and neighborhood reference lookup rather than rebuilding it for each request. ^note-idx1
- Note retrieval shall construct a lazy typed Eta effect; its LadybugDB read shall occur only when the Service runtime interprets that effect, not while the query operation is being assembled. ^note-eff1
- After request validation, the system shall map the Service's single structural availability state to exactly one of `rebuild_in_progress`, `rebuild_required`, or `service_unavailable`; once structurally serving, vector or hybrid search shall prefer `embedding_provider_unavailable` over `embedding_incomplete`. ^srch-bxaz
- Whenever health reports `ready=false` because the Vault is unavailable, every query endpoint shall return `service_unavailable`. ^srch-vunv
- Vector and hybrid precondition error selection shall not depend on the implementation's check order. ^srch-1lyr
- When `embedding_provider_unavailable` takes precedence while embedding coverage is also incomplete, its error details shall contain covered and total SearchChunk counts. ^srch-jndl
- When query-vector generation fails with provider metadata, the `embedding_provider_unavailable` details shall preserve the provider message and `retry_after_seconds` when supplied rather than collapsing the failure to an availability Boolean. ^srch-perr
