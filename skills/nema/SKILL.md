---
name: nema
description: nema — query, search, and manage a linked-note markdown vault as an indexed database. Use when the user wants to search notes (BM25/vector), trace wikilinks/backlinks/tags or inspect the knowledge graph, run read-only Cypher, create or update notes, configure a new vault (kinds/fields/relations), or use markdown as a backlog/planning/docs/Obsidian database. Prefer over the obsidian skill when indexing, search, or graph relations matter; obsidian is raw file CRUD only.
---

# Nema knowledge base

Nema turns a **linked-note markdown vault into a queryable database**: parse,
index, search, traverse a graph, manage notes. Nema is **use-case agnostic** —
it ships no built-in note kinds. You declare the kinds, fields, and relations a
vault needs in config; "backlog", "docs store", "Obsidian vault" are all just
configurations over the same engine.

## Core model (read before doing anything)

- Markdown files on disk are the **source of truth**; `.nema/db` is **derived
  state**, rebuilt via `sync`/`rebuild`. Git is the history of record.
- Read commands (`search`, `vsearch`, `query`, `graph`, `cypher`) read the
  existing index — they do **not** see file edits until `sync`/`rebuild` runs.
- A **workspace** is the root containing `.nema/`. A **vault** is a configured
  markdown directory source; an **indexed file** is a configured single file.
- Schema is **derived from config**: a note's `kind` is a property (`n.kind`);
  a declared scalar field becomes a typed `Note` column (`n.status`); a
  declared relation becomes its own edge table (`-[:depends_on]->`); undeclared
  frontmatter stays in `n.frontmatter` JSON + the `NoteField` table.
- The DB schema is pinned at creation/rebuild time. If a Cypher query using a
  declared column or relation table fails with `connection_query: unknown`,
  first suspect a stale DB or stale `nema` binary; check `Meta.schema_version`
  and run `nema rebuild` with the current Nema.

## Run & select workspace

Run Nema inside the Nix dev shell so `ETA_LADYBUG_LIBRARY` is set:

```sh
nix develop -c nema COMMAND [OPTIONS]
```

From a Nema repo checkout, prefer the checkout binary when debugging current
code or schema behavior:

```sh
nix develop -c dune exec bin/nema/main.exe -- COMMAND [OPTIONS]
```

Do not mix them silently: inside the dev shell, `nema` may resolve to an
installed opam binary that is older than the checkout.

Nema discovers the workspace by walking up from cwd for `.nema/`. Override with
`--workspace=PATH` or `--global`. `--json` forces compact output on a TTY;
`--pretty` pretty-prints. Structured commands emit JSONL; `cypher` emits one
JSON object per returned row using the query's `RETURN ... AS ...` aliases.

## Command surface (common to every use case)

```sh
nema search QUERY [--top N]      # BM25 full-text over note sections
nema vsearch QUERY               # vector similarity (needs embeddings)
nema query QUERY                 # BM25 + vector fusion
nema cypher 'MATCH (n:Note) RETURN n.id AS id LIMIT 5'   # read-only
nema graph links|backlinks|neighborhood NOTE_ID
nema graph tagged TAG | orphans
nema note new "Title" --kind KIND [--frontmatter K=V] [--edit]
nema note show NOTE_ID
nema note update NOTE_ID --frontmatter status=done       # merges frontmatter
nema sync                        # incremental reindex after file edits/moves
nema rebuild                     # after config/schema changes (kinds/fields/relations)
nema doctor                      # health checks; run first when something is off
```

`cypher` allows `MATCH`/`OPTIONAL MATCH`/`WITH`/`UNWIND`/`RETURN`/`CALL` (no
mutation, no `UNION`); every `RETURN` item needs `AS`. Bind with
`--param=NAME=VALUE`.

**sync vs rebuild:** file edits/moves → `sync` (incremental). Schema changes
(kinds, fields, relations, embedding dimensions) → `rebuild`; Nema fails loud
with a schema mismatch until you do. Embeddings are config-driven (no embedding
flags): when `[embedding] enabled`, `sync` re-embeds changed sections and
`rebuild` re-embeds the **whole** vault (expensive) — both need
`OPENROUTER_API_KEY`.

## Setup & use-case guides

A fresh workspace has **no kinds** and indexes nothing until you configure it.
Pick the guide for the task — each is self-contained:

**Existing repo docs quick path:** ordinary Markdown usually lacks Nema
frontmatter. Add this before the first real index/rebuild, or those files are
rejected as missing `kind`:

```toml
[note]
kindless_kind = "doc"

[note.kinds.doc]
folder = "docs"
extra_fields = true
```

- **Configure a vault** (init, kinds/fields/relations, the schema mapping,
  rebuild rules, embeddings): [references/configuration.md](references/configuration.md).
  Read this first for any new vault.
- **Backlog / issue tracking** (task & epic kinds, dependencies, status, and the
  `ready`/`blocked`/`children` Cypher recipes):
  [references/backlog.md](references/backlog.md).
- **Planning workflow** (refining work into epics/tasks with acceptance criteria
  on top of the backlog model): [references/planning.md](references/planning.md).
- **Obsidian vault** (index an existing vault: wikilinks, tags, callouts, daily
  notes, backlinks): [references/obsidian.md](references/obsidian.md).
- **Documentation repo** (index docs/ADRs/PRDs, search across docs):
  [references/documentation.md](references/documentation.md).

When something is off, run `nema doctor` first, then see the troubleshooting
table in [references/configuration.md](references/configuration.md).

## Installing this skill

Nema bundles this skill (and its references) and writes them into a skills
directory, overwriting existing copies. The target directory is mandatory:

```sh
nix develop -c dune exec bin/nema/main.exe -- skills install DIR
# writes DIR/nema/SKILL.md and DIR/nema/references/
```

Point `DIR` at your skills root (e.g. a category dir like
`~/.dotfiles/skills/knowledge`); Nema assumes no default location. Use the
checkout command above when updating the skill from source so the installed
skill matches the code you just edited.
