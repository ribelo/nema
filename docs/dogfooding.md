---
kind: doc
title: Dogfooding Nema on Nema docs
tags: [docs, dogfood]
---

# Dogfooding Nema on Nema docs

Nema documentation is the first real dogfood workspace.

Target source set:

| Source | Kind | Purpose |
| --- | --- | --- |
| `README.md` | explicit indexed file | Public overview. |
| `docs/` | configured vault directory | Detailed documentation pages. |

The workspace state belongs in `.nema/` at the repository root. `docs/` is a
content vault, not the owner of Nema state.

## Current parser checks

These commands are runnable today:

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty README.md
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/dogfooding.md
```

Expected result: document JSON containing frontmatter, blocks, links, and
positions.

## Rebuild check

The dogfood rebuild indexes `README.md` and `docs/` into one workspace DB:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --no-embed
```

Expected result: one JSON line for the structural phase with indexed file and
section counts.

## Sync check

The normal local documentation refresh is structural sync:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- sync
```

Use check mode before CI-style verification:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- sync --check --json
```

## Search check

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search parser --top 5
```

Expected result: JSONL search hits that can include both root README and docs
sections.

## Target graph check

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- graph links README
```

Expected result: links from README to detailed docs once README is indexed as an
explicit file source.

## Health check

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- doctor --pretty
```

With plain `sync` or `rebuild --no-embed`, vector health may report missing
embeddings. BM25 search and graph checks remain valid for local docs dogfooding.

## Failure modes

| Symptom | Meaning | Action |
| --- | --- | --- |
| `workspace is not initialized` | `.nema/db` does not exist | Run `nema init` or rebuild. |
| no search hits | Index is stale or query is wrong | Run `sync`, then search a known title. |
| parse error | A doc violates current parser/frontmatter rules | Fix the doc or update parser behavior intentionally. |
| schema mismatch | Config or schema changed | Run rebuild. |
| `liblbug.dylib` missing | Dev shell did not expose LadybugDB's shared library path | Use the documented `LD_LIBRARY_PATH` command form. |
| unrelated markdown appears in search | source scope is too broad | Configure vault directories and file sources explicitly. |

## Why this way

Nema is supposed to make Markdown knowledge bases searchable and navigable. The
documentation source set makes that promise testable with the repository itself
without turning the whole repository into an implicit vault.
