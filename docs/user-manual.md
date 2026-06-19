---
kind: doc
title: User manual
tags: [docs, usage]
---

# User manual

Use Nema from a workspace root or select a workspace explicitly.

For this repository, the intended dogfood workspace is the repository root.
The source set is `README.md` plus the configured `docs/` vault directory.

This page describes the target workspace/source contract from PRD 0001 and
ADR 0003. Current parser commands are available today; DB-backed commands need
the workspace/source implementation before they are the dogfood gate.

## Build

```sh
nix develop -c dune build
```

## Initialize a workspace

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- init .
```

The command creates `.nema/`, writes a default config if one is missing,
and creates the database.

For an existing documentation repository whose Markdown files do not already
have Nema frontmatter, add a default kind before the first sync:

```toml
[note]
kindless_kind = "doc"

[note.kinds.doc]
folder = "docs"
extra_fields = true
```

Without `kindless_kind`, sync rejects ordinary Markdown files that omit
`kind`.

If the database already exists, use rebuild instead:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild
```

## Sync Markdown

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- sync
```

Use `sync --check` to detect drift without mutating the database; it exits
nonzero when the index is stale. Embedding refresh is config-driven: with
`embedding.enabled = false`, `sync` and `rebuild` stay local and structural;
with `embedding.enabled = true`, both commands run the embedding phase and
require `OPENROUTER_API_KEY`.

`sync` and `rebuild` hold the workspace DB lock while they mutate derived
state. Wait for them to exit before starting `doctor`, `search`, `cypher`, or
another index command.

## Search

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search architecture --top 5
```

Search returns JSONL records. Each record describes one ranked section hit.

## Parse one file

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/architecture.md
```

Use this when parser behavior is the thing under test.

## Query graph links

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- graph links README
```

Graph commands read the derived index. Run `sync` or `rebuild` after changing files.

## Failure modes

| Failure | Cause | Fix |
| --- | --- | --- |
| `workspace is not initialized` | `.nema/db` is missing | Run `nema init` or `nema rebuild`. |
| `OPENROUTER_API_KEY is required` | `embedding.enabled = true` but no key is set | Set the key or set `embedding.enabled = false` for structural-only sync/rebuild. |
| `requires embeddings` | `vsearch` or `query` ran while embeddings are disabled | Set `embedding.enabled = true` and rebuild with embeddings. |
| `workspace is locked` | Another `sync` or `rebuild` is still mutating the DB | Wait for that process to exit, then retry. |
| schema/config mismatch | Config changed after DB creation | Run `nema rebuild`. |
| parse error | Markdown/frontmatter violates parser contract | Fix the source file. |
| `liblbug.dylib` missing | Local dev linker path is missing | Use the `LD_LIBRARY_PATH` form above. |

## Why this way

Nema separates source files from derived state. Commands that mutate the index
say so in their names: `init`, `sync`, `rebuild`, and explicit `note` writes.
Read commands serve the current index.
