---
kind: doc
title: User manual
tags: [docs, usage]
---

# User manual

Nema V1 is a single-Vault knowledge Service. Configure one absolute Vault path
in user-level config, start the Service, and query it with the thin CLI.

## Build

```sh
nix develop -c dune build
```

Set `LD_LIBRARY_PATH` to the built binary directory when opening LadybugDB:

```sh
export LD_LIBRARY_PATH="$PWD/_build/default/bin/nema:${LD_LIBRARY_PATH:-}"
```

## Initialize config

```sh
nix develop -c dune exec bin/nema/main.exe -- init /absolute/path/to/vault
```

Writes `$XDG_CONFIG_HOME/nema/config.toml` (or `~/.config/nema/config.toml`)
with the Vault path and default bind `127.0.0.1:6362`. Optional embedding
settings:

```toml
[embedding]
model = "qwen/qwen3-embedding-4b"
dimensions = 2560
quiet_period_seconds = 300
```

There is no `.nema/` directory inside the Vault. Derived DB and locks live under
`$XDG_STATE_HOME/nema/`.

## Start the Service

```sh
nix develop -c dune exec bin/nema/main.exe -- serve   # foreground
nix develop -c dune exec bin/nema/main.exe -- daemon  # background
nix develop -c dune exec bin/nema/main.exe -- status --json
nix develop -c dune exec bin/nema/main.exe -- doctor --json
```

On startup the Service reconciles the Vault, then serves HTTP on the configured
loopback bind. Watcher events keep the index fresh while running.

## Sync and rebuild

```sh
nix develop -c dune exec bin/nema/main.exe -- sync
nix develop -c dune exec bin/nema/main.exe -- rebuild
nix develop -c dune exec bin/nema/main.exe -- sync status <ID>
nix develop -c dune exec bin/nema/main.exe -- rebuild status <ID>
```

Both submit asynchronous jobs (`202` acceptance). They do not wait for
completion. `sync` bypasses the embedding quiet period for queued demand.
`rebuild` wipes corpus rows in place and reindexes from Markdown.

## Search and graph

```sh
nix develop -c dune exec bin/nema/main.exe -- search "architecture" --top 5 --json
nix develop -c dune exec bin/nema/main.exe -- vsearch "architecture" --json
nix develop -c dune exec bin/nema/main.exe -- query "architecture" --json
nix develop -c dune exec bin/nema/main.exe -- note show hub.md --json
nix develop -c dune exec bin/nema/main.exe -- graph links hub.md --json
nix develop -c dune exec bin/nema/main.exe -- cypher 'MATCH (d:Document) RETURN d.path AS path' --json
```

`--json` forces JSONL; `--pretty` forces human-readable output. Without either,
TTY stdout is human-readable and non-TTY is JSONL.

## Parse one file locally

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/architecture.md
```

Does not contact the Service or open the database.

## Embeddings

Provider is always OpenRouter. The API key is read only from
`OPENROUTER_API_KEY`. If the key is absent at Service start, structural
readiness still proceeds and the embedding worker reports unavailable.
Vector/hybrid search fail closed until coverage is complete and compatible.

## Failure modes

| Failure | Cause | Fix |
| --- | --- | --- |
| connection failure | Service not running | `nema serve` or `nema daemon` |
| `service_unavailable` | Service not ready yet | Wait for startup reconciliation |
| `rebuild_in_progress` | In-place rebuild owns the write gate | Wait; health/job status remain available |
| `embedding_incomplete` | Vector/hybrid before full coverage | Wait for worker or run `nema sync` |
| `rebuild_required` | Embedding/physical schema incompatible or a partial rebuild was recorded | `nema rebuild` |
| `OPENROUTER_API_KEY` missing | Vector path needs provider | Set key or use BM25/graph only |
| derived schema mismatch | Required fixed tables or columns cannot be read | `nema rebuild` |
| parse errors | Malformed Markdown | Fix source; last good index is retained as stale |

## Why this way

Markdown in the Vault is authoritative. The database is disposable derived
state. The CLI is a thin client of the Service, not a second indexer.
