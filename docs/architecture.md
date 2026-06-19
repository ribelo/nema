---
kind: doc
title: Architecture
tags: [docs, architecture]
---

# Architecture

Nema has four jobs:

1. Parse Markdown into an AST.
2. Project parsed notes into a LadybugDB graph/search schema.
3. Query the derived index with search, graph traversal, and read-only Cypher.
4. Write notes only through explicit note commands.

Markdown files remain the source of truth. The database under `.nema/` is
derived state and can be rebuilt.

## Scope

In scope:

- Obsidian-style Markdown vaults.
- Frontmatter, wikilinks, embeds, tags, callouts, footnotes, block IDs, math,
  Mermaid, HTML blocks, and Dataview-style inline fields.
- BM25 search, vector search, hybrid query, graph traversal, and read-only
  Cypher.

Out of scope:

- Rendering Markdown to HTML.
- Editing notes outside explicit `nema note` commands.
- Maintaining compatibility with old database schemas.
- Treating LadybugDB as source data.

## Invariants

| ID | Contract |
| --- | --- |
| `inv-fs9k` | Markdown files on disk are the source of truth. |
| `inv-q3xt` | LadybugDB is a derived index. |
| `inv-7m2p` | Index mutation happens only through explicit write/index commands. |
| `inv-p1ay` | `Parser.parse` is pure. |
| `inv-p2bh` | Parse, emit, parse must be stable on emitted Markdown. |
| `inv-g0al` | Schema/config mismatch fails loudly and asks for rebuild. |

See `../.spec/invariants.md` for the full contract.

## Components

```text
Markdown files
  |
  v
Parser + Frontmatter
  |
  v
Document AST
  |
  v
Indexer
  |
  v
LadybugDB graph + FTS + SectionEmbedding vector table
  |
  +--> search / vsearch / query
  +--> graph commands
  +--> read-only cypher
```

## Data flow

Target behavior: `nema rebuild` deletes and recreates the derived workspace
database, parses configured source files, writes graph rows, and creates the
FTS index. When `embedding.enabled = true`, it also runs the embedding phase
after structural indexing.

`nema sync` updates the existing derived index from changed configured source
files. Configured directory sources respect the workspace root `.gitignore` by
default. When embeddings are enabled in config, `sync` also refreshes
embeddings after structural indexing.

`nema search QUERY` reads the current FTS index. It does not parse files or
refresh the database.

## Error model

Pure parser code returns `result`. I/O and database paths use Eta effects at
the boundary.

External data is untrusted:

- invalid Markdown/frontmatter returns a parse error;
- invalid config returns a config error;
- incompatible schema/config returns a rebuild instruction;
- unreadable directories abort index reconciliation;
- skipped files are logged with a structured warning.

## Operational notes

| Path | Meaning |
| --- | --- |
| `.nema/config.toml` | Workspace configuration. |
| `.nema/db` | Derived LadybugDB index. |
| `.nema/lock` | Runtime lock. |
| `README.md` | Explicit indexed file source. |
| `docs/` | Configured vault directory source. |
| `.spec/invariants.md` | Authoritative behavior contract. |
| `.spec/adr/` | Architecture decision records. |

Use `nema doctor` to inspect workspace health.

`rebuild` and mutating `sync` hold the DB lock. Do not start `doctor`,
`search`, `cypher`, or another index command until the writer exits.
