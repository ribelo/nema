---
kind: doc
title: Nema documentation
tags: [docs, start]
---

# Nema documentation

Nema is an OCaml library and CLI for parsing Obsidian-style Markdown vaults,
building a derived graph/search index, and querying linked notes.

Nema's own documentation is the dogfood case. The intended workspace indexes
this root `README.md` as an explicit file source and `docs/` as a configured
vault directory source, without indexing every markdown file in the repository.

## Start here

| Need | Read |
| --- | --- |
| Install and run commands | [User manual](docs/user-manual.md) |
| Understand CLI behavior | [CLI reference](docs/cli-reference.md) |
| Understand system shape | [Architecture](docs/architecture.md) |
| Understand Markdown support | [Parser and Markdown](docs/parser-and-markdown.md) |
| Work on the codebase | [Developer guide](docs/developer-guide.md) |
| See decisions and open questions | [Decisions](docs/qa.md) |
| Rebuild the dogfood workspace | [Dogfooding](docs/dogfooding.md) |

## Copy/paste checks

Run these commands from the repository root:

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty README.md
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/dogfooding.md
```

These parser checks are runnable today. DB-backed dogfooding for README plus
`docs/` is specified in `.spec/prd/0001-workspaces-vaults-and-index-sources.md`
and `.spec/adr/0003-decouple-workspaces-vaults-and-index-sources.md`.

## Current limits

- Vector search requires `OPENROUTER_API_KEY`; local docs checks use plain
  `sync` and BM25 search.
- LadybugDB is loaded through a shared library in local development. The docs
  commands set `LD_LIBRARY_PATH` to Dune's copied library directory.
- `.nema/db*` and `.nema/lock` are derived state. They are not documentation.
- Docs must match current behavior. If a command changes, update these files in
  the same change.

## Why this way

Nema promises to help with Markdown knowledge bases. Its own documentation is a
small but realistic source set with frontmatter, links, tags, tables, code
blocks, and search queries. That gives every documentation edit both a parser
checkpoint and a workspace index/search checkpoint.
