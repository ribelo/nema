---
kind: doc
title: Developer guide
tags: [docs, development]
---

# Developer guide

This repository is an OCaml 5 project built with Dune and developed through
the Nix shell.

## Layout

| Path | Purpose |
| --- | --- |
| `lib/nema/` | Library modules. |
| `bin/nema/` | CLI entry point and command scaffolding. |
| `lib/nema/test/` | Alcotest suites. |
| `.spec/invariants.md` | Stable behavior contract. |
| `.spec/adr/` | Architecture decision records. |
| `docs/` | Dogfooded documentation vault directory. |
| `README.md` | Dogfooded explicit file source. |
| `.reference/` | Prior art and local reference implementations. |

## Quality gate

Run the full gate before handing off changes:

```sh
nix develop -c dune runtest --force
```

For docs-only changes today, also run parser checks:

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty README.md
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/dogfooding.md
```

Docs-only changes that affect indexed documentation also sync and search the
Service database.

## TDD loop

For parser or indexing bugs:

1. Add a focused failing test in `lib/nema/test/test_nema.ml` or the closest
   maintained suite.
2. Make the smallest implementation change that satisfies the contract.
3. Run the focused test.
4. Run `nix develop -c dune runtest --force`.
5. Update docs or invariants when behavior changed.

## Parser work

Before changing parser behavior, read:

- `docs/parser-and-markdown.md`
- `.spec/invariants.md`
- `.reference/markdown-oxide`
- the relevant tests in `lib/nema/test/`

Generated tests are input, not authority. Validate each test against
CommonMark, Obsidian behavior, and Nema invariants before promoting it.

## Database work

Nema does not migrate derived database state. If schema, embedding dimensions,
embedding config, or index rules change, runtime code fails loudly and tells
the operator to rebuild.

Always tear down Ladybug connections with `Db.close_connection` in tests so the
underlying `Database` handle is closed and the path can be reopened in-process.

The Nix build applies `nix/ladybug-empty-shadow-recovery.patch` to LadybugDB
0.17.1. It handles a crash after checkpoint pages reach the main database but
before the frozen WAL and emptied shadow file are removed. Keep the patch until
the pinned LadybugDB release contains equivalent recovery behavior.

## eta_ladybug

Nema depends on `eta_ladybug` for LadybugDB access, including:

- `Connection.classify_read_only` (prepared-statement RO classifier)
- packed internal ids `(table_id << 32) | offset` for Cypher relationship
  endpoint primary-key encoding

These APIs live on Eta `master`. Pin `eta_ladybug` with the same local Eta
checkout used for other Eta packages:

```sh
opam pin add eta_ladybug.dev git+file:///path/to/Eta#master
```

## Documentation work

Docs are Markdown source files. After editing docs, parse the changed files,
run `sync` when indexed docs changed, and search for the topic you changed.

Example:

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/parser-and-markdown.md
```

## Footguns

- Do not commit `_build/`, `_opam/`, or `$XDG_STATE_HOME/nema/db*`.
- Do not describe intended behavior as current behavior.
- Do not add parser dependencies speculatively. Add them only when a concrete
  scaffold and contract require them.
- Do not omit the local `LD_LIBRARY_PATH` requirement from docs commands that
  open LadybugDB until the dev shell supplies it directly.
