---
kind: doc
title: Nema documentation
tags: [docs, start]
---

# Nema documentation

Nema is an OCaml library and CLI for parsing Obsidian-style Markdown vaults,
building a derived graph/search index, and querying linked notes.

The documentation in this directory is also a Nema vault. It exists to dogfood
the parser, indexer, graph model, frontmatter handling, and search commands on
the kind of Markdown Nema is meant to manage.

## Start here

| Need | Read |
| --- | --- |
| Install and run commands | [[user-manual]] |
| Understand CLI behavior | [[cli-reference]] |
| Understand system shape | [[architecture]] |
| Understand Markdown support | [[parser-and-markdown]] |
| Work on the codebase | [[developer-guide]] |
| See decisions and open questions | [[qa]] |
| Rebuild this docs vault | [[dogfooding]] |

## Copy/paste check

Run these commands from the repository root:

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- rebuild --vault docs --no-embed
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- search --vault docs parser --top 5
```

The first command recreates the derived docs index. The second command searches
the indexed documentation with BM25.

## Current limits

- Vector search requires `OPENROUTER_API_KEY`; local docs checks use
  `--no-embed` and BM25 search.
- LadybugDB is loaded through a shared library in local development. The docs
  commands set `LD_LIBRARY_PATH` to Dune's copied library directory.
- `.nema/db*` and `.nema/lock` are derived state. They are not documentation.
- Docs must match current behavior. If a command changes, update these files in
  the same change.

## Why this way

Nema promises to help with Markdown knowledge bases. Its own documentation is a
small but realistic vault with frontmatter, wikilinks, tags, tables, code
blocks, and search queries. That gives every documentation edit a parser and
indexer checkpoint.
