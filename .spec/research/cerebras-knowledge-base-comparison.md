# Cerebras Knowledge compared with Nema

## Question

What does Cerebras's account of its internal knowledge base validate in Nema's
design, what should Nema adopt, where is Nema deliberately better for a local
Obsidian Vault, and which settled Nema decisions should be reconsidered?

## Sources and limits

Primary sources:

- Cerebras, [How we built our knowledge
  base](https://www.cerebras.ai/blog/how-we-built-our-knowledge-base), by Isaac,
  Daniel, and Zenghao. The public route returned HTTP 500 during this review,
  but its first-party HTML payload contained the article's Portable Text; the
  complete article was also supplied by the user.
- Anthropic, [Introducing Contextual
  Retrieval](https://www.anthropic.com/news/contextual-retrieval), for its
  first-party description of contextual BM25 and contextual embeddings.
- CocoIndex, [Overview](https://cocoindex.io/docs/getting_started/overview/) and
  [Core concepts](https://cocoindex.io/docs/programming_guide/core_concepts/),
  for its first-party description of delta-only processing and transform-level
  memoization.
- Nema's current [requirements](../requirements/) and [domain
  language](../../CONTEXT.md).

Cerebras reports internal experiments but does not publish its relevance labels,
query set, or complete metric tables in this article. Its tuning conclusions are
therefore not treated as Nema requirements. Retrieval evaluations and evaluation
gates are outside Nema's scope.

## Executive verdict

The two systems agree on the most important architectural choices:

- leave information in its ergonomic source;
- maintain a live derived index incrementally;
- combine lexical and semantic retrieval;
- use RRF rather than normalize incompatible scores;
- expose narrow retrieval tools and source-grounded evidence;
- let an external caller own planning and synthesis.

Nema should **not** copy Cerebras's enterprise sources, ACL layer, LLM
distillation, planner, synthesis UI, projects, or MCP transport. Those solve a
different product.

However, Cerebras exposes two concrete design problems. Nema's one-vector-per-
Section design plus 32 KiB truncation can make the tail of a large Section
invisible to vector search. Its settled whole-Vault-only HTTP search also
prevents callers from composing retrieval with factual filters. These are
contract problems, not requests for an evaluation framework.

## Where the designs are similar

| Cerebras | Nema | Assessment |
|---|---|---|
| Data remains in Slack, repositories, wikis, Jira, and databases. | The existing Vault remains authoritative and directly usable by Obsidian (`vlt-jtt2`, `src-w5sp`, `src-x13r`). | Same principle; Nema applies it more narrowly. |
| Full-text catches identifiers and error strings; vectors catch paraphrase. | Nema exposes BM25, vector, and hybrid Section search (`srch-hn32`). | Strong match. |
| Ranked views are fused with one-based `1 / (60 + rank)` RRF. | Nema has the same fixed formula and constant (`srch-rrf1`, `srch-rrf2`). | Exact match. |
| Changed Slack threads are re-fetched as coherent units; changed code chunks alone are re-embedded. | Watcher manifests update affected Documents, the embedding cache reuses unchanged inputs, and publication is generation-consistent (`rcn-inc1`, `embd-ksyq`, `rcn-79q2`). | Same outcome; Nema specifies consistency more rigorously. |
| Retrieval tools return evidence and let MCP clients orchestrate. | HTTP endpoints return evidence; Nema never synthesizes an answer or calls an LLM (`srch-gjo7`). | Same separation despite different transport. |
| Topic/context is prepended to smaller retrieval units. | Nema derives title and heading breadcrumb and stores exact source spans (`schm-titl`, `srch-qry0`). | Partially matched; Nema has not yet specified the authoritative BM25 and embedding input strings. |

CocoIndex's official model—recompute changed components, memoize unchanged
expensive transforms, and apply minimum target changes—independently validates
Nema's watcher, content-hash, embedding-cache, and incremental publication
design.

## Where Nema is better for its domain

### 1. Lossless source authority

Cerebras distills Slack threads with an LLM into a generated question, summary,
resolution, and extracted references. This is sensible for noisy conversation,
but it is lossy and model-dependent. Nema preserves complete Markdown, source
positions, frontmatter, Properties, References, and opaque syntax. A derived
interpretation can be rebuilt without making generated prose authoritative
(`schm-src2`, `schm-opaq`, `src-ngga`).

### 2. Native graph facts

Cerebras normalizes heterogeneous sources into a shared embedding-row interface.
Nema's fixed `Document`, `Section`, `Block`, `Property`, `Reference`, and `Tag`
facts retain Obsidian semantics and resolved or unresolved references. For one
Markdown Vault this is more queryable and more faithful than a generic summary
row (`schm-node`, `schm-rels`, `schm-rres`).

### 3. Explicit consistency and failure behavior

The Cerebras article does not specify what readers see during ingestion, how
partial embedding coverage is gated, how malformed source is isolated, or how
rebuild failure is recovered. Nema has atomic Corpus generations, stale markers,
complete-or-unavailable vectors, durable demand, typed health, and explicit
rebuild behavior (`rcn-79q2`, `srch-oici`, `rcn-jw5f`, `rbld-fail`).

### 4. Deterministic retrieval primitive

Nema's deterministic retrieval boundary makes search reproducible, inexpensive,
and suitable as an agent tool. Cerebras also exposes simple primitives, but its
unified pipeline can include planning, distillation, reranking, and synthesis
models. Those stages do not belong in Nema.

### 5. No inappropriate enterprise machinery

Authentication, ACL inheritance, auditing, multiple sources, per-user defaults,
and projects are central to Cerebras's company-wide system. They are unnecessary
for Nema's single-user loopback service. Age decay is appropriate for Slack but
would incorrectly penalize old canonical notes. Social-reaction and content-
quality filtering would violate Nema's rule that authored Vault content is
indexed as given (`src-4tpj`).

## Where Cerebras reveals gaps or likely mistakes

### 1. One heading Section is not always one good retrieval unit

At the time of review, Nema embedded one Section payload up to 32 KiB and
truncated the rest. A giant Section could therefore be called covered while its
tail was semantically unsearchable; tiny Sections had the opposite problem.

Cerebras addresses source-specific granularity with complete Slack threads,
thread summaries, qualifying message bursts, and hierarchical code chunks. Nema
does not need LLM or semantic chunking, but it does need deterministic Markdown-
aware subdivision for oversized Sections. The accepted design now uses a derived
`SearchChunk` carrying exact source text, contextual search text, source span,
embedding key, and nullable vector while mapping back to one factual Section.
Every Section byte participates in exactly one SearchChunk.

### 2. Search input representations are underspecified

Cerebras found that normalized, contextual representations improved semantic
retrieval in its system. Anthropic's Contextual Retrieval uses the same general
shape: prepend document-specific context before embedding and BM25 indexing.

The accepted `search-payload-v1` design uses the deterministic part of Contextual
Retrieval: it concatenates the already-derived Document title, heading
breadcrumb, and exact source-backed SearchChunk text for both BM25 and document
embedding. It does not generate a chunk explanation or add paths, Properties,
aliases, or backlinks. Its format version participates in compatibility and the
embedding key.

### 3. Search filtering must be composable

Cerebras reports that “search everything everywhere” stopped being useful as
its corpus grew. Nema originally rejected every built-in search filter, but that
restriction was reversed: composable querying is a product requirement. A
missing filter means the whole Vault, while `search`, `vsearch`, and `query`
accept the same recursive structured filter expression before candidate-depth
truncation.
Read-only Cypher does not replace this because its filtered rows cannot currently
be composed with the built-in ranked retrieval operations.

An empirical check against LadybugDB 0.17.1 found that its HNSW
`QUERY_VECTOR_INDEX` procedure cannot apply a path or Tag predicate before ANN
top-k selection; post-filtering would lose scoped recall. Ladybug does support
exact cosine similarity over rows selected by `MATCH`/`WHERE`. Therefore an
unscoped query can use HNSW, while a scoped query should always use exact cosine
over the filtered SearchChunks and expose the same cosine-distance semantics.
For a local Vault this is a clearer contract than a size heuristic that silently
switches to incomplete post-filtered ANN.

### 4. Candidate depth is coupled to response size

Nema now uses internal candidate depth `max(100, 5 * top)`, bounded by eligible
SearchChunks, before fusion and response truncation. It remains internal and
non-configurable.

### 5. No source diversity or neighboring-context policy

Cerebras merges duplicate chunks to one source, caps per-file contributions,
then restores neighboring context around winners. Nema can currently return many
Sections from one Document and gives no direct way to retrieve adjacent Sections
by `section_id` except fetching and reparsing the complete note client-side.

Nema enforces a hard maximum of two SearchChunks from one Document, even if that
means returning fewer than `top` hits. A separate neighboring-context operation
remains under consideration; the current recommendation is to rely on `note
show` rather than add convenience surface.

### 6. Stale content has no ranking policy

Age decay is not copied. Stale evidence remains in the default candidate
universe at full retrieval rank, is always marked stale, and can be excluded
through the freshness filter.

## What not to copy

Do not reopen these settled boundaries because of this article:

- multiple external source connectors;
- Slack Socket Mode or polling;
- a generic source-plugin runtime;
- authentication, authorization, ACL inheritance, or multi-tenancy;
- LLM-generated summaries, questions, resolutions, or metadata as factual state;
- reranking;
- age decay or reaction-based content filtering;
- planner, executor, or synthesis inside Nema;
- a web UI;
- MCP as a second transport;
- Postgres or a flat embeddings-table redesign;
- enterprise projects or per-user defaults.

## Recommended grilling order

1. Eliminate truncated semantic blind spots with deterministic retrieval chunks.
2. Decide whether BM25 and embeddings use deterministic contextual payloads.
3. Specify the composable search-filter grammar.
4. Fix an internal branch candidate depth independent of response size.
5. Specify adjacent-context retrieval.
6. Decide stale-result ranking.

The batch-grilling worksheet records which questions are settled and which exact
contracts remain open. Retrieval evaluations and reranking are explicitly out of
scope.
