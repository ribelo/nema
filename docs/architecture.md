---
kind: doc
title: Architecture
tags: [docs, architecture]
---

# Architecture

Nema has four jobs:

1. Parse Obsidian-compatible Markdown into an AST.
2. Project parsed documents into a fixed LadybugDB factual schema.
3. Serve search, graph traversal, and read-only Cypher over that derived index.
4. Keep the index fresh via startup reconciliation, filesystem watching, Sync,
   and Rebuild.

V1 is query-only. The Service does not author notes, render UI, or expose MCP.

Markdown in the configured Vault is authoritative. The database under
`$XDG_STATE_HOME/nema/` is disposable derived state.

## Scope

In scope:

- One Obsidian-compatible Markdown Vault.
- Frontmatter, wikilinks, embeds, tags, callouts, footnotes, block IDs, math,
  Mermaid, and HTML blocks. Community-plugin syntax remains opaque text.
- BM25, vector, and hybrid (RRF) search over SearchChunks.
- Graph ops: links, backlinks, tagged, orphans, neighborhood.
- Read-only Cypher with engine classification.
- Loopback HTTP Service + thin CLI.

Out of scope for V1:

- Note authoring, profiles/views, evaluations, reranking, MCP, auth.
- Multiple Vaults/sources/workspaces.
- Config-derived graph schemas or privileged note kinds.
- Rendering Markdown to HTML.

## Invariants

Authoritative list: [.spec/invariants.md](../.spec/invariants.md).

Highlights:

| ID | Contract |
| --- | --- |
| `inv-ufrn` | One Service, one configured Vault. |
| `inv-nvxw` | Markdown is the sole knowledge authority. |
| `inv-hgr2` | Database is disposable derived state. |
| `inv-uk39` | V1 is query-only. |
| `inv-b6lu` | Fixed domain-agnostic physical schema. |
| `inv-z3g9` | Vector/hybrid are complete or unavailable. |

## Components

```text
Vault Markdown
  |
  v
Parser + Frontmatter + Project
  |
  v
Corpus_store (atomic structural graph + BM25 SearchChunk publication)
  |
  +--> Embedding worker (optional, complete-or-unavailable)
  |
  v
LadybugDB (fixed schema)
  |
  +--> HTTP Service (search / graph / cypher / note show / jobs / health)
  +--> Thin CLI HTTP client

HTTP Service --> Job_store (serialized durable Sync/Rebuild transitions)
HTTP request --> Http_api (strict decoding to one typed route)
Watcher/inotify --> Watch_intake (owned debounce, overflow, path manifest, retry)
Structural publication --> Corpus_state (availability, diagnostics, tag/resolve snapshot)
```

The public library facade exposes job observations through `Service.Job`; the
durable service-state JSON schema and its restoration operations remain internal
to the Service/CLI lifecycle.

## Data flow

- **Startup**: establish watches, full structural reconcile, flush buffered
  events, resume pending Sync/Rebuild, then mark ready.
- **Runtime composition**: construct the Service inside Eio with one immutable
  runtime containing Eta effect runners, the domain planner, monotonic clock,
  and a complete embedding provider or explicit unavailable reason.
- **Availability**: one closed state (`Starting`, `Serving`, `Rebuilding`, or
  `Unavailable reason`) drives readiness, health, and query admission.
- **Embedding worker**: an abstract state-owning component holds worker health,
  retry attempts/randomness, quiet-period bypass, demand dirtiness, and paired
  wall/monotonic deadlines; the Service coordinates it but does not own those
  mutable fields.
- **Watcher**: coalesce 500ms, path-scoped content-hash reconcile; overflow
  triggers authoritative rescan.
- **Sync**: async job; structural reconcile + embedding quiet-period bypass.
- **Rebuild**: async job; wipe corpus rows in place, reset Meta, full reindex.
- **Queries**: observe one committed Corpus generation under the publication
  gate. During rebuild write ownership, queries return `rebuild_in_progress`
  while health and job status remain available.

## Operational paths

| Path | Meaning |
| --- | --- |
| `$XDG_CONFIG_HOME/nema/config.toml` | Vault, bind, embedding settings. |
| `$XDG_STATE_HOME/nema/db` | Derived LadybugDB index. |
| `$XDG_STATE_HOME/nema/service-state.json` | Instance + job history. |
| `$XDG_STATE_HOME/nema/db.lock` | Single-Service lock. |
| `.spec/invariants.md` | Authoritative behavior contract. |
| `.spec/adr/` | Architecture decision records. |

## Error model

Pure parser/filter/ranking code returns plain `result`. I/O uses Eta effects at
the boundary. External data is untrusted until parsed. Schema/config mismatch
fails loudly with rebuild instructions — no silent migration.
