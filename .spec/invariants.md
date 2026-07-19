# Nema design invariants

These are the stable cross-cutting rules of the current design. Exact endpoint,
schema, validation, lifecycle, and output contracts live in
`.spec/requirements/`.

## Product boundary

inv-ufrn — One running Nema Service exposes exactly one configured
Obsidian-compatible Vault as one Corpus, graph, and database. Nema has no
cross-Vault or cross-source identity.

inv-nvxw — Obsidian-compatible Markdown in the Vault is the sole authority for
user-authored knowledge. Nema introduces no private Markdown dialect and stores
no user-authored fact only in its database.

inv-hgr2 — The Ladybug database is disposable derived state. Documents,
Sections, Blocks, Properties, References, Tags, opaque content, and SearchChunks
are reproducible from Vault Markdown; indexes, embeddings, and Meta are
rebuildable operational projections rather than a second source of truth.

inv-uk39 — V1 is query-only. Nema returns source-grounded retrieval and graph
facts; it does not generate answers, call an LLM, rerank retrieval results, or
edit Vault Markdown.

## Ownership and configuration

inv-cvvz — The persistent Service exclusively owns the database and exposes it
over loopback HTTP. `nema parse` remains the only local stateless command that
does not use the Service.

inv-bn80 — One user-level `config.toml` is the authority for Vault, bind, and
embedding settings. The embedding API credential is environment-only, and no
`.nema/` directory is created inside the Vault.

## Corpus and reconciliation

inv-oton — Every query observes one complete committed Corpus generation.
Filesystem watching, startup reconciliation, and explicit Sync publish accepted
change sets atomically rather than exposing partially reconciled Documents.

inv-57ik — A malformed current file is isolated. Nema retains and marks its last
successfully indexed representation as stale when one exists, reports the error,
and continues publishing valid changes.

inv-b6lu — The physical graph schema is fixed and domain-agnostic. It stores
facts observable from Markdown rather than configured kinds, fields, or domain
relationship tables.

inv-cigl — References are first-class source facts with origins, source ranges,
raw targets, and optional resolution. Unresolved References remain queryable and
never receive fabricated target nodes.

## Retrieval and embeddings

inv-d0jw — Sections preserve Markdown heading structure; SearchChunks are
bounded derived retrieval units. BM25 and vector retrieval use the same
SearchChunk identities, and chunking never removes Section source bytes from
retrieval.

inv-fn1f — Structural graph and BM25 publication never depends on an embedding
provider. Provider failure cannot disable structurally ready BM25, graph, note,
or read-only Cypher operations.

inv-z3g9 — Vector and hybrid retrieval are complete or unavailable. They never
query partial, incompatible, stale-generation, or superseded SearchChunk
embeddings and never fall back silently to BM25.

## Implementation placement

inv-llm6 — Eta effects are the control plane for I/O, failure, resources,
scheduling, and concurrency. Pure parsing, AST transformation, filter
validation, and ranking math remain plain pure code or return plain results.
