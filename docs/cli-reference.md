---
kind: doc
title: CLI reference
tags: [docs, cli]
---

# CLI reference

Development entry point:

```sh
export LD_LIBRARY_PATH="$PWD/_build/default/bin/nema:${LD_LIBRARY_PATH:-}"
nix develop -c dune exec bin/nema/main.exe -- COMMAND
```

Installed builds expose the same surface as `nema COMMAND`.

## Commands

| Command | Purpose | Opens DB | Contacts Service |
| --- | --- | --- | --- |
| `init PATH` | Write user-level config for an absolute Vault | No | No |
| `parse FILE` | Parse one Markdown file locally | No | No |
| `serve` | Run Service in the foreground | Yes | — |
| `daemon` | Start Service in the background | Yes | — |
| `status` | Process liveness, HTTP health, and registry identity | No | Yes |
| `doctor` | Full health checks | No | Yes |
| `stop` | Stop identity-verified daemon | No | Yes |
| `restart` | Restart daemon | No | Yes |
| `sync` | Accept async Sync job | No | Yes |
| `sync status ID` | Sync job status | No | Yes |
| `rebuild` | Accept async Rebuild job | No | Yes |
| `rebuild status ID` | Rebuild job status | No | Yes |
| `search QUERY` | BM25 search | No | Yes |
| `vsearch QUERY` | Vector search | No | Yes |
| `query QUERY` | Hybrid RRF search | No | Yes |
| `note show REF` | Note frontmatter + body | No | Yes |
| `cypher QUERY` | Read-only Cypher | No | Yes |
| `graph links\|backlinks\|tagged\|orphans\|neighborhood` | Graph ops | No | Yes |

There is no `--workspace`, `--global`, `note new`, or `note update` in V1.

## Config and state

| Path | Role |
| --- | --- |
| `$XDG_CONFIG_HOME/nema/config.toml` | Vault path, bind, embedding settings |
| `$XDG_STATE_HOME/nema/db` | Disposable LadybugDB index |
| `$XDG_STATE_HOME/nema/service-state.json` | Instance identity and job history |
| `$XDG_STATE_HOME/nema/db.lock` | Single-Service lock |

The Vault directory is never written by Nema and never contains `.nema/`.

## Output

| Mode | When |
| --- | --- |
| JSONL | non-TTY stdout, or `--json` |
| Human-readable | TTY stdout, or `--pretty` |

Results go to stdout. Logs, warnings, and errors go to stderr.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success |
| 64 | `invalid_request`, `not_found`, `ambiguous_reference`, `cypher_not_read_only` |
| 65 | `embedding_incomplete`, `rebuild_required` |
| 69 | connection failure, `embedding_provider_unavailable`, `rebuild_in_progress`, `service_unavailable`, `cypher_timeout` |
| 70 | `internal_error` or invalid Service response |

## Embeddings

Provider is OpenRouter only. Key: `OPENROUTER_API_KEY` (environment only).
Defaults: model `qwen/qwen3-embedding-4b`, dimensions `2560`, quiet period
300 seconds. Vector and hybrid search are complete-or-unavailable.

## Read-only Cypher

```sh
nema cypher 'MATCH (d:Document) RETURN d.path AS path ORDER BY path'
```

Mutating statements are rejected via Ladybug's prepared-statement classifier
(with a READ ONLY transaction fallback when prepare cannot classify).

## Footguns

- Query verbs require a running Service.
- `vsearch`/`query` fail until embeddings are complete and compatible.
- File edits are picked up by the watcher or `nema sync`; the CLI does not
  open the database itself for search.
- Local Ladybug builds need `LD_LIBRARY_PATH` for `liblbug`.
