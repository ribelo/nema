---
kind: doc
title: Dogfooding
tags: [docs, dogfood]
---

# Dogfooding

Point Nema at a Vault of real Markdown (this repo's `docs/` is a good start)
and exercise the Service end-to-end.

## Setup

```sh
nix develop -c dune build
export LD_LIBRARY_PATH="$PWD/_build/default/bin/nema:${LD_LIBRARY_PATH:-}"

# Use an absolute Vault path
nix develop -c dune exec bin/nema/main.exe -- init "$PWD/docs"
nix develop -c dune exec bin/nema/main.exe -- serve
```

In another shell:

```sh
export LD_LIBRARY_PATH="$PWD/_build/default/bin/nema:${LD_LIBRARY_PATH:-}"
nix develop -c dune exec bin/nema/main.exe -- status --json
nix develop -c dune exec bin/nema/main.exe -- search "architecture" --json
nix develop -c dune exec bin/nema/main.exe -- graph orphans --json
```

## Rebuild

```sh
nix develop -c dune exec bin/nema/main.exe -- rebuild
nix develop -c dune exec bin/nema/main.exe -- rebuild status <ID> --json
```

## Parser-only checks (no Service)

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/architecture.md
```

## Notes

- Derived state is under `$XDG_STATE_HOME/nema/`, never under the Vault.
- Vector search needs `OPENROUTER_API_KEY` and complete embedding coverage.
- BM25 and graph work without embeddings.
