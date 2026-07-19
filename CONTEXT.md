# Nema

Nema is Obsidian as a service: a persistent, programmable HTTP query layer over
one Obsidian-compatible Markdown Vault, without an interactive editing UI.

## Language

**Vault**:
The single directory tree of Markdown that forms Nema's knowledge base and is
directly usable as an Obsidian vault without conversion.
_Avoid_: Source, corpus directory, main vault

**Obsidian-compatible Markdown**:
Markdown that Obsidian can use directly. Nema may provide capabilities beyond
Obsidian by interpreting this syntax, but never introduces a private Markdown
dialect or Vault syntax. Compatibility covers the Vault's content model and
semantics, not Obsidian's UI, search language, or plugin APIs.
_Avoid_: Nema Markdown, Nema syntax

**Opaque content**:
Valid Obsidian-compatible Markdown that Nema preserves and indexes as text
without assigning structure or semantics it does not understand.

**Vault path**:
A Document's `/`-separated path relative to the Vault root, using the same
addressing model as Obsidian. In V1 it is also the Document's identity, so a
move or rename replaces one Document with another.
_Avoid_: Source path, logical path

**Document**:
One indexed Markdown file within the Vault. The atom the graph, sections, and
search operate over. A Document has no stored classification; any `kind` or
`type` in its frontmatter is an ordinary Property.
_Avoid_: file (when the indexed unit is meant)

**Document freshness**:
Whether a Document represents its current Vault bytes. A stale Document retains
its last successfully indexed representation because its current file could not
be parsed.

**Property**:
An observed name/value fact projected from a Document's frontmatter or inline
fields, recorded with its JSON-pointer path and observed type and never
coerced. Nema requires and validates none of them.
_Avoid_: field (when the stored projection is meant)

**Reference**:
A first-class record of a link, embed, or property-valued document reference,
retaining its origin, path, and raw target, with optional resolution to a
Document, Section, or Block. An unresolved Reference needs no target identity.

**Corpus**:
The full set of Documents in the Vault, held in Nema's graph and search index.

**Derived database**:
The disposable graph and search projection of the Vault. No user-authored
knowledge exists only in the database; every knowledge-bearing row is derived
from Obsidian-compatible Markdown, while indexes, embeddings, and Meta are
rebuildable operational state.

**Reconciliation**:
Bringing the Corpus into agreement with the Vault's current files. Watcher
events produce a coalesced change manifest, and only affected Documents are
reprocessed. Startup and explicit Sync may enumerate the complete Vault to
discover drift, but unchanged Documents are not reparsed or structurally
reindexed. Each accepted change set is committed atomically.

**Sync request**:
An asynchronous IPC request asking the Service to reconcile immediately and
bypass the Embedding quiet period. Acceptance and completion are distinct, and
the request is tracked by a Sync id. It completes only when Embedding readiness
is restored for the latest Corpus generation reached after acceptance.

**Corpus generation**:
A complete, committed reconciliation snapshot of the Vault. A query observes
one whole generation, never a half-updated mix.

**Structural index**:
The current parsed Documents, graph relationships, and BM25 data. It is
committed independently of remote embedding work.

**SearchChunk**:
A bounded, source-grounded retrieval unit derived from exactly one Section. A
Section has one or more SearchChunks; BM25 and vector retrieval rank the same
SearchChunk identities while graph structure continues to use Sections.
`text` is its exact Markdown source slice; `search_text` is the versioned title,
heading-breadcrumb, and source-text payload used by BM25 and document embedding.

**Embedding key**:
The hash of a SearchChunk's complete provider input and embedding configuration.
It identifies the corresponding EmbeddingCache entry. The SearchChunk records
when this key last changed so embedding quiet-period eligibility survives a
Service restart.

**Embedding coverage**:
The proportion of current SearchChunks that have an embedding for their current
embedding input and configuration. The embedding input includes every value
that shapes the provider payload, not only the SearchChunk text.

**Embedding readiness**:
Whether vector and hybrid search can safely query a complete embedding set for
the current Corpus generation. V1 is ready only at complete coverage; it never
queries a partial or superseded embedding set.

**Embedding worker**:
The background Eta fiber inside the Service that batches queued embedding work
without creating another process or database owner.

**Embedding quiet period**:
The configured time a SearchChunk's embedding input must remain unchanged before
the Embedding worker may send it to the provider.

**Service readiness**:
Whether the Service has a validated database and committed Corpus generation
that it can safely query. Readiness does not imply that every Vault file is
current.

**Corpus health**:
Whether the committed Corpus completely represents the Vault. It is healthy
when every file is current and degraded when any file is stale or unindexed.

**Query result**:
Source-grounded evidence returned from the Vault, such as ranked SearchChunks,
Documents, Properties, and graph relationships. It is never a generated answer.
_Avoid_: answer, response synthesis

**Service**:
The single long-running local process that exclusively owns the database and
exposes the Vault to the CLI and AI agents over loopback HTTP while preserving
Obsidian's file model and semantics. Obsidian provides the interactive editor.
_Avoid_: overlay, daemon (the process is the Service; "daemon" is one run mode)
