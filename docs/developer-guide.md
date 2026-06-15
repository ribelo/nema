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
| `docs/` | Dogfooded documentation vault. |
| `.reference/` | Prior art and local reference implementations. |

## Quality gate

Run the full gate before handing off changes:

```sh
nix develop -c dune runtest --force
```

For docs-only changes, also run:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --vault docs --no-embed
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search --vault docs docs --top 5
```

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

## Documentation work

Docs are Markdown source files. After editing docs, rebuild the docs vault and
search for the topic you changed.

Example:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --vault docs --no-embed
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search --vault docs "frontmatter" --top 5
```

## Footguns

- Do not commit `_build/`, `_opam/`, or `.nema/db*`.
- Do not describe intended behavior as current behavior.
- Do not add parser dependencies speculatively. Add them only when a concrete
  scaffold and contract require them.
- Do not omit the local `LD_LIBRARY_PATH` requirement from docs commands that
  open LadybugDB until the dev shell supplies it directly.
