---
kind: doc
title: User manual
tags: [docs, usage]
---

# User manual

Use Nema from a vault root or pass `--vault PATH` explicitly.

For this repository, the dogfood vault is `docs/`.

## Build

```sh
nix develop -c dune build
```

## Initialize a vault

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- init docs
```

The command creates `docs/.nema/`, writes a default config if one is missing,
and creates the database.

If the database already exists, use rebuild instead:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --vault docs --no-embed
```

## Index Markdown

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- index --vault docs --no-embed
```

`--no-embed` skips vector embedding and keeps the command local. Without
`--no-embed`, `OPENROUTER_API_KEY` must be set.

## Search

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search --vault docs architecture --top 5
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
  dune exec bin/nema/main.exe -- graph links --vault docs README
```

Graph commands read the derived index. Rebuild or index after changing files.

## Failure modes

| Failure | Cause | Fix |
| --- | --- | --- |
| `vault is not initialized` | `.nema/db` is missing | Run `nema init` or `nema rebuild`. |
| `OPENROUTER_API_KEY is required` | Embedding path was requested | Set the key or pass `--no-embed`. |
| schema/config mismatch | Config changed after DB creation | Run `nema rebuild`. |
| parse error | Markdown/frontmatter violates parser contract | Fix the source file. |
| `liblbug.dylib` missing | Local dev linker path is missing | Use the `LD_LIBRARY_PATH` form above. |

## Why this way

Nema separates source files from derived state. Commands that mutate the index
say so in their names: `init`, `index`, `rebuild`, and explicit `note` writes.
Read commands serve the current index.
