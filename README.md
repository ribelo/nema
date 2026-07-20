---
kind: doc
title: Nema
tags: [docs, start]
---

# Nema

Nema is Obsidian as a service: a persistent, programmable HTTP query layer over
one Obsidian-compatible Markdown Vault, without an interactive editing UI.

V1 is **query-only**. The Service owns one Vault, one disposable LadybugDB
index, and loopback HTTP. The thin CLI talks to that Service (except local
`parse` and lifecycle commands).

## Start here

| Need | Read |
| --- | --- |
| Install and run commands | [User manual](docs/user-manual.md) |
| Understand CLI behavior | [CLI reference](docs/cli-reference.md) |
| Understand system shape | [Architecture](docs/architecture.md) |
| Understand Markdown support | [Parser and Markdown](docs/parser-and-markdown.md) |
| Work on the codebase | [Developer guide](docs/developer-guide.md) |
| Design invariants | [.spec/invariants.md](.spec/invariants.md) |
| Dogfood a Vault | [Dogfooding](docs/dogfooding.md) |

## Quick start

```sh
# Build
nix develop -c dune build

# Configure a Vault (user-level config; no state inside the Vault)
nix develop -c dune exec bin/nema/main.exe -- init /absolute/path/to/vault

# Run the Service (foreground)
export LD_LIBRARY_PATH="$PWD/_build/default/bin/nema:${LD_LIBRARY_PATH:-}"
nix develop -c dune exec bin/nema/main.exe -- serve

# In another shell: query
nix develop -c dune exec bin/nema/main.exe -- search "architecture" --json
nix develop -c dune exec bin/nema/main.exe -- status --json
```

Local parse without the Service:

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty README.md
```

## Current limits

- Vector/hybrid search needs complete embeddings and `OPENROUTER_API_KEY`.
- BM25, graph, note show, and read-only Cypher work without embeddings.
- Derived state lives under `$XDG_STATE_HOME/nema/` (not inside the Vault).
- Linux inotify support is required; startup fails if recursive watches cannot be armed.

## Why this way

Markdown in the Vault is authoritative. The database is disposable derived
state. Applications own note authoring and multi-Vault orchestration; Nema owns
parsing, indexing, search, and graph query.
