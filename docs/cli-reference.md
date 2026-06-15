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

## Commands

| Command | Purpose | Mutates files | Mutates index |
| --- | --- | --- | --- |
| `parse FILE` | Parse one Markdown file and print document JSON | No | No |
| `init [PATH]` | Initialize a vault database | Creates `.nema/` files | Yes |
| `rebuild` | Recreate derived index state | No | Yes |
| `index` | Update index from Markdown files | No | Yes |
| `search QUERY` | BM25 section search | No | No |
| `vsearch QUERY` | Vector section search | No | No |
| `query QUERY` | BM25/vector fusion | No | No |
| `graph ...` | Query indexed graph edges | No | No |
| `cypher QUERY` | Run validated read-only Cypher | No | No |
| `doctor` | Report vault health | No | No |
| `note new` | Create a note | Yes | Yes |
| `note show` | Show note frontmatter and body | No | No |
| `note update` | Update note frontmatter/body | Yes | Yes |

## Vault selection

| Option | Meaning |
| --- | --- |
| `--vault PATH` | Use an explicit vault root. |
| `--global` | Use the vault declared by global config. |
| no option | Discover the nearest ancestor containing `.nema/`. |

For repository docs, prefer explicit selection:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search --vault docs parser
```

## Output

Search, graph, and Cypher commands emit JSON records by default when compact
output is selected. Use `--pretty` for readable JSON while debugging.

## Embeddings

`index` and `rebuild` run structural indexing first. The embedding phase runs
only when `--no-embed` is absent.

Embedding requires:

```sh
export OPENROUTER_API_KEY=...
```

Local docs dogfooding uses `--no-embed` so the core parser/index/search loop is
reproducible without network credentials.

## Read-only Cypher

`cypher` accepts only read-only leading clauses and rejects mutating keywords
before database access.

Example:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- cypher --vault docs \
  'MATCH (n:Note) RETURN n.id AS id, n.title AS title'
```

## Footguns

- `search`, `graph`, and `cypher` read the existing index. They do not notice
  file edits until `index` or `rebuild` runs.
- `vsearch` and `query` require embeddings and a compatible embedding config.
- `.nema/db*` is derived state; do not review it as documentation.
- Local development commands that open LadybugDB need `LD_LIBRARY_PATH` pointed
  at `_build/default/bin/nema` after `dune build` has copied `liblbug` there.
