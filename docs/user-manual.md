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

If the database already exists, use rebuild instead:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --no-embed
```

## Index Markdown

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- index --no-embed
```

`--no-embed` skips vector embedding and keeps the command local. Without
`--no-embed`, `OPENROUTER_API_KEY` must be set.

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

Graph commands read the derived index. Rebuild or index after changing files.

## Failure modes

| Failure | Cause | Fix |
| --- | --- | --- |
| `workspace is not initialized` | `.nema/db` is missing | Run `nema init` or `nema rebuild`. |
| `OPENROUTER_API_KEY is required` | Embedding path was requested | Set the key or pass `--no-embed`. |
| schema/config mismatch | Config changed after DB creation | Run `nema rebuild`. |
| parse error | Markdown/frontmatter violates parser contract | Fix the source file. |
| `liblbug.dylib` missing | Local dev linker path is missing | Use the `LD_LIBRARY_PATH` form above. |

## Why this way

Nema separates source files from derived state. Commands that mutate the index
say so in their names: `init`, `index`, `rebuild`, and explicit `note` writes.
Read commands serve the current index.
