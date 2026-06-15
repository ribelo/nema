---
kind: doc
title: CLI reference
tags: [docs, cli]
---

# CLI reference

The CLI entry point in development is:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- COMMAND
```

Installed builds expose the same commands as `nema COMMAND`.

This reference describes the workspace/source contract from PRD 0001 and ADR
0003.

## Commands

| Command | Purpose | Mutates files | Mutates index |
| --- | --- | --- | --- |
| `parse FILE` | Parse one Markdown file and print document JSON | No | No |
| `init [PATH]` | Initialize a workspace database | Creates `.nema/` files | Yes |
| `sync` | Synchronize configured sources with the index | No | Yes |
| `rebuild` | Recreate derived index state | No | Yes |
| `index` | Alias for `sync` | No | Yes |
| `search QUERY` | BM25 section search | No | No |
| `vsearch QUERY` | Vector section search | No | No |
| `query QUERY` | BM25/vector fusion | No | No |
| `graph ...` | Query indexed graph edges | No | No |
| `cypher QUERY` | Run validated read-only Cypher | No | No |
| `doctor` | Report workspace health | No | No |
| `note new` | Create a note | Yes | Yes |
| `note show` | Show note frontmatter and body | No | No |
| `note update` | Update note frontmatter/body | Yes | Yes |

## Workspace And Vault Selection

| Concept | Meaning |
| --- | --- |
| workspace | The control root containing `.nema/`, config, locks, templates, and DB. |
| vault | A configured markdown directory source inside the workspace. |
| indexed file | A configured individual markdown file inside the workspace. |
| default vault | The configured vault used by note creation unless another vault is selected. |

For repository docs, the target source set is `README.md` plus `docs/`:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search parser
```

## Output

Search, graph, and Cypher commands emit JSON records by default when compact
output is selected. Use `--pretty` for readable JSON while debugging.

## Embeddings

`sync` runs structural indexing only by default and stays local. Use
`sync --embed` when embeddings should also be refreshed. `rebuild` recreates
derived state and embeds unless `--no-embed` is passed.

Embedding requires:

```sh
export OPENROUTER_API_KEY=...
```

Local docs dogfooding uses plain `sync` or `rebuild --no-embed` so the core
parser/index/search loop is reproducible without network credentials.

## Read-only Cypher

`cypher` accepts only read-only leading clauses and rejects mutating keywords
before database access.

Example:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- cypher \
  'MATCH (n:Note) RETURN n.id AS id, n.title AS title'
```

## Footguns

- `search`, `graph`, and `cypher` read the existing index. They do not notice
  file edits until `sync` or `rebuild` runs.
- `vsearch` and `query` require embeddings and a compatible embedding config.
- `.nema/db*` is derived state; do not review it as documentation.
- Local development commands that open LadybugDB need `LD_LIBRARY_PATH` pointed
  at `_build/default/bin/nema` after `dune build` has copied `liblbug` there.
