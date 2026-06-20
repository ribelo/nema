---
name: nema
description: nema — query, search, and manage a linked-note markdown vault as an indexed database. Use when the user wants to search notes (BM25/vector), trace wikilinks/backlinks/tags or inspect the knowledge graph, run read-only Cypher, create or update notes, configure a new vault (kinds/fields/relations), or use markdown as a backlog/planning database (tasks, dependencies, ready/blocked). Prefer over the obsidian skill when indexing, search, or graph relations matter; obsidian is raw file CRUD only.
platforms: [linux, macos]
disable-model-invocation: false
---

# Nema knowledge base

Nema turns a **linked-note markdown vault into a queryable database**: parse,
index, search, traverse a graph, and manage notes. Nema is **use-case
agnostic** — it ships no built-in note kinds. You declare the kinds, fields,
and relations your vault needs in config; "backlog", "ADR store", "reading
list" are all just configurations.

## Nema vs obsidian skill

- **nema** (this skill): the *indexed query + structure layer* — configured
  kinds/fields/relations, a derived graph/search index, BM25/vector search,
  link/backlink/tag traversal, read-only Cypher, note create/update.
- **obsidian**: raw file CRUD (read/list/edit/grep) with no index or graph.

For "find / search / relate / connect / plan / track", use nema.

## Core model (read before doing anything)

- Markdown files on disk are the **source of truth**; `.nema/db` is **derived
  state**, rebuilt via `sync`/`rebuild`. Git is the history of record.
- Read commands (`search`, `graph`, `cypher`, `vsearch`, `query`) read the
  existing index — they do **not** see file edits until `sync`/`rebuild` runs.
- A **workspace** is the root containing `.nema/`. A **vault** is a configured
  markdown directory source; an **indexed file** is a configured single file.

### How config maps to the graph

The schema is **derived from your config** at `init`/`rebuild`:

- Every note is a `Note` node; its `kind` is a **property** (`n.kind`), not a
  label. Query a kind with `WHERE n.kind = '...'`.
- A declared **scalar field** (`string`/`number`/`bool`/`enum`) becomes a
  typed column on `Note` — e.g. `status` is queryable as `n.status`.
- A declared **relation field** (`link`/`link_list`) becomes its **own edge
  table** named for the relation — e.g. `depends_on` is `-[:depends_on]->`.
- **Undeclared** frontmatter (only allowed when the kind sets
  `extra_fields = true`) stays in `n.frontmatter` (JSON) and the generic
  `NoteField` table; it is still queryable, just not as a typed column.
- **Names are global and typed:** the same field name across kinds must have
  one type; the same relation name one shape. Conflicts, or a field colliding
  with a structural column, are **config errors** at load.

## Run & select workspace

If `nema` is on PATH, use it directly: `nema COMMAND [OPTIONS]`. Otherwise,
from a nema repo checkout (LadybugDB needs the shared-lib path):

```sh
nix develop -c env LD_LIBRARY_PATH="$PWD/_build/default/bin/nema" \
  dune exec bin/nema/main.exe -- COMMAND
```

Nema discovers the workspace by walking up from cwd for `.nema/`. Override with
`--workspace=PATH`, or `--global`. `--json` forces compact output on a TTY;
`--pretty` pretty-prints.

## First-time setup

A fresh workspace ships **no kinds**, so it indexes nothing until you declare
them. Setup is: init → declare kinds in `config.toml` → sync.

```sh
nema init .            # create .nema/ + a kindless starter config + db
```

Then edit `<workspace>/.nema/config.toml` to declare the kinds you need. A
minimal generic note kind:

```toml
default_vault = "root"

[vaults.root]
path = "."

[note.kinds.note]
folder = "notes"        # where `note new --kind note` writes
extra_fields = true     # allow arbitrary extra frontmatter
```

For an existing docs repo whose markdown has no `kind` frontmatter, classify it
without rewriting files:

```toml
[note]
kindless_kind = "doc"

[note.kinds.doc]
folder = "."
extra_fields = true
```

Then index:

```sh
nema sync                       # local structural index (no network)
nema search "parser" --top 5    # BM25 section search
```

- Directory sources respect the workspace `.gitignore` by default. Set
  `[files] respect_gitignore = false` to index ignored markdown.
- Changing kinds/fields/relations changes the schema → run `nema rebuild`
  (Nema fails loudly with "run nema rebuild" on a stale db; it never migrates).
- Embeddings are optional/off. Set `[embedding] enabled = true` before using
  `sync --embed`, `vsearch`, or `query`; those need `OPENROUTER_API_KEY`.
- `rebuild` and mutating `sync` hold the DB lock; let them exit before running
  `doctor`, `search`, `cypher`, or another index command.

## Output format

`search`, `graph`, `cypher`, and `doctor` emit **JSONL** (one JSON object per
line, each with a `kind` field). Pipe through `jq`; don't eyeball long output.

## Find things

```sh
nema search QUERY [--top N]      # BM25 full-text over note sections
nema vsearch QUERY               # vector similarity (needs embeddings)
nema query QUERY                 # BM25 + vector fusion
nema cypher 'MATCH (n:Note) RETURN n.id AS id, n.title AS title LIMIT 5'
```

`cypher` is **read-only** (allows `MATCH`/`OPTIONAL MATCH`/`WITH`/`UNWIND`/
`RETURN`/`CALL`; rejects mutating keywords; no `UNION`). Every `RETURN` item
needs an `AS` alias. Bind values with repeatable `--param=NAME=VALUE`.

## Traverse the graph

Note IDs are slug-style (`README`, `docs/architecture`); resolve the exact id
from `search`/`cypher` output first if unsure.

```sh
nema graph tagged TAG            # notes carrying a tag
nema graph orphans               # notes with no edges
nema graph links NOTE_ID         # outgoing links (incl. configured relations)
nema graph backlinks NOTE_ID     # incoming links
nema graph neighborhood NOTE_ID  # reachable notes
```

## Manage notes

```sh
nema note new "Title" --kind doc --frontmatter tags=meeting --edit
nema note show NOTE_ID
nema note update NOTE_ID --frontmatter status=done   # merges; preserves other keys
```

`note new`: `--kind KIND` (required), `--frontmatter KEY=VALUE` (repeatable),
`--edit` (open `$EDITOR`), `--json JSON` (`-` for stdin). `note update` merges
frontmatter (supplied keys overwrite, others kept); `--body` **replaces** the
body. Note commands re-index what they write.

## Use nema as a backlog / planning database

A backlog is just a configuration. Declare `task` and `epic` kinds with a
`status` enum, a `depends_on` relation, and an `epic` parent relation:

```toml
[note.kinds.epic]
folder = "epics"
extra_fields = true

[note.kinds.task]
folder = "tasks"
extra_fields = true
required = ["status"]

[note.kinds.task.fields.status]
type = "enum"
values = ["open", "blocked", "done", "dropped"]

[note.kinds.task.fields.priority]
type = "number"

[note.kinds.task.fields.depends_on]
type = "link_list"
relation = "depends_on"     # → -[:depends_on]-> edges

[note.kinds.task.fields.epic]
type = "link"
relation = "part_of"        # → -[:part_of]-> edge to the epic
```

Create and transition items with `note new`/`note update`, then `sync`. Derive
the backlog views with read-only Cypher (no special verbs — Nema stays
generic):

```sh
# All open tasks, highest priority first
nema cypher "MATCH (t:Note) WHERE t.kind='task' AND t.status='open'
             RETURN t.id AS id, t.priority AS priority, t.title AS title
             ORDER BY priority"

# READY: open tasks whose every depends_on target is done
nema cypher "MATCH (t:Note) WHERE t.kind='task' AND t.status='open'
             OPTIONAL MATCH (t)-[:depends_on]->(b:Note)
             WITH t, collect(b.status) AS blockers
             WHERE NONE(s IN blockers WHERE s <> 'done')
             RETURN t.id AS id"

# BLOCKED: open tasks with at least one unfinished blocker
nema cypher "MATCH (t:Note)-[:depends_on]->(b:Note)
             WHERE t.kind='task' AND t.status='open' AND b.status <> 'done'
             RETURN DISTINCT t.id AS id"

# CHILDREN of an epic
nema cypher "MATCH (t:Note)-[:part_of]->(e:Note {id: \$epic})
             RETURN t.id AS id, t.status AS status" --param=epic=epics/my-epic

# STATUS rollup
nema cypher "MATCH (t:Note) WHERE t.kind='task'
             RETURN t.status AS status, count(t) AS n"
```

`description`, `design`, and acceptance criteria live in the note **body** as
markdown headings — fully BM25/vector searchable via `search`/`query`.

## Health & troubleshooting

```sh
nema doctor   # structured health checks. Run first when something is off.
```

| Symptom | Fix |
| --- | --- |
| `workspace is not initialized` | `nema init` (or `nema rebuild` if db exists) |
| every note errors `unknown kind` / `missing kind` | declare the kind in `config.toml`, or set `[note] kindless_kind`, then `nema rebuild` |
| `run nema rebuild` / schema mismatch | config changed the schema; `nema rebuild` |
| search/graph empty or stale | `nema sync` / `nema rebuild` first |
| config error: conflicting field/relation type | a name is declared with two types/shapes, or collides with a built-in column; rename or unify it |
| `OPENROUTER_API_KEY is required` | set the key, or drop the enabled embedding path |
| `workspace is locked` | wait for the running `sync`/`rebuild` to exit, then retry |
| `liblbug` linker error | use the `LD_LIBRARY_PATH` dev-build form above |

## Installing this skill

Nema bundles this skill and can write it into a skills directory (overwriting
an existing copy). The target directory is mandatory:

```sh
nema skills install DIR      # writes DIR/nema/SKILL.md
```

Point `DIR` at your skills root (e.g. a category dir like
`~/.dotfiles/skills/knowledge`); Nema assumes no default location.
