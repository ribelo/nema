---
kind: doc
title: Dogfooding Nema on Nema docs
tags: [docs, dogfood]
---

# Dogfooding Nema on Nema docs

The `docs/` directory is a Nema vault. It is configured by
`docs/.nema/config.toml` and indexed into `docs/.nema/db`.

## Rebuild the docs vault

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --vault docs --no-embed
```

Expected result: one JSON line for the structural phase with indexed file and
section counts.

## Search the docs

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search --vault docs parser --top 5
```

Expected result: JSONL search hits that include parser documentation sections.

## Parse a doc

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/README.md
```

Expected result: document JSON containing frontmatter, blocks, references, and
positions.

## Check graph links

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- graph links --vault docs README
```

Expected result: linked docs such as `user-manual`, `cli-reference`, and
`architecture`.

## Health check

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- doctor --vault docs --pretty
```

With `--no-embed` indexing, vector health may report missing embeddings. BM25
search and graph checks remain valid for local docs dogfooding.

## Failure modes

| Symptom | Meaning | Action |
| --- | --- | --- |
| `vault is not initialized` | `docs/.nema/db` does not exist | Run rebuild. |
| no search hits | Index is stale or query is wrong | Rebuild, then search a known title. |
| parse error | A doc violates current parser/frontmatter rules | Fix the doc or update parser behavior intentionally. |
| schema mismatch | Config or schema changed | Run rebuild. |
| `liblbug.dylib` missing | Dev shell did not expose LadybugDB's shared library path | Use the documented `LD_LIBRARY_PATH` command form. |

## Why this way

Nema is supposed to make Markdown knowledge bases searchable and navigable. The
docs vault makes that promise testable with the repository itself.
