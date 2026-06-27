# Configuring a Nema vault

The foundation for every use case. A fresh workspace ships **no kinds** and
indexes nothing until you declare them. Setup is: `init` → edit `config.toml` →
`rebuild`. After that, use `sync` for ordinary file edits.

## Initialize

```sh
nema init .            # create .nema/ + starter config + db
```

This writes `<workspace>/.nema/config.toml` with a vault but no kinds and
creates the DB from that config. Editing kinds/fields/relations after `init` is
a schema change, so run `nema rebuild` after editing config. If you pre-create
`.nema/config.toml` before `init`, `init` uses that config for the first DB.

## Declare kinds

Every indexed note carries a frontmatter `kind`. Each kind is configured under
`[note.kinds.<kind>]`:

```toml
default_vault = "root"

[vaults.root]
path = "."                 # vault directory, relative to the workspace root

[note.kinds.note]
folder = "notes"           # where `note new --kind note` writes files
extra_fields = true        # allow arbitrary extra frontmatter keys
# required = ["status"]    # frontmatter keys that must be present
# template = "note.md"     # optional template in .nema/templates/
```

Kind names are arbitrary strings — Nema does not special-case any name.

## Field types and how they map to the graph

Declare typed fields under `[note.kinds.<kind>.fields.<name>]`:

| `type`        | Frontmatter shape        | Becomes in the graph                                  |
| ------------- | ------------------------ | ----------------------------------------------------- |
| `string`      | scalar                   | typed `Note` column `n.<name>`                        |
| `number`      | scalar                   | typed `Note` column `n.<name>`                        |
| `bool`        | scalar                   | typed `Note` column `n.<name>`                        |
| `enum`        | scalar (validated)       | `Note` column `n.<name>` (STRING); values checked     |
| `link`        | one `[[wikilink]]`       | one edge in a table named by `relation`               |
| `link_list`   | list of `[[wikilink]]`   | one edge per item in a table named by `relation`      |

```toml
[note.kinds.task.fields.status]
type = "enum"
values = ["open", "blocked", "done", "dropped"]

[note.kinds.task.fields.depends_on]
type = "link_list"
relation = "depends_on"     # → -[:depends_on]-> edges, queryable in Cypher
```

So a declared `status` is queryable as `n.status`; `depends_on` is traversed as
`-[:depends_on]->`. **Undeclared** frontmatter (only allowed when the kind sets
`extra_fields = true`) is not a column — it stays in `n.frontmatter` (JSON) and
the generic `NoteField` table, still queryable, just not typed.

## Naming rules (validated at config load, fail loud)

- A field **name** has one type across the whole workspace; the same name
  declared by two kinds with different types is a config error.
- A relation **name** has one shape across the workspace; conflicting endpoints
  are a config error.
- A declared field colliding with a structural `Note` column (`id`, `kind`,
  `path`, `filename`, `zk_id`, `content_hash`, `state`, `mtime_ms`,
  `frontmatter`, `inline_fields`) is a config error.
- A declared field matching a universal key (`title`, `created`, `modified`,
  `aliases`) reuses that existing column.

## Existing markdown without a `kind`

To index a repo whose files have no Nema frontmatter, classify them without
rewriting the files. Add this before the first real index/rebuild, or sync will
reject those files as missing `kind`:

```toml
[note]
kindless_kind = "doc"      # must name a configured kind

[note.kinds.doc]
folder = "."
extra_fields = true
```

`note new` still requires an explicit `--kind`.

## File scope

- Directory sources respect the workspace `.gitignore` by default. Set
  `[files] respect_gitignore = false` to index ignored markdown.
- The walk skips `.nema/`, `.git/`, `.obsidian/`, `node_modules/`, and any
  dotfile/dir. Files over 10 MB and non-UTF-8 files are skipped with a warning.
- Index a single file outside a vault with `[index.files.<name>]`:
  ```toml
  [index.files.readme]
  path = "README.md"
  kind = "doc"
  ```

## Embeddings (optional, off by default)

```toml
[embedding]
enabled = true
```

Embeddings are **driven entirely by config — there is no `--embed`/`--no-embed`
flag.** When `[embedding] enabled = true`, both `sync` and `rebuild` populate
vectors and require `OPENROUTER_API_KEY` (they fail with an actionable error if
it is unset). `vsearch` and `query` then work. When embeddings are disabled,
every command stays fully local.

- `sync` embeds **only new/changed** sections (incremental, cheap).
- `rebuild` re-embeds **every** section in the vault (full provider cost; can
  be slow on a large vault).

## Keeping the index fresh

Use `sync` for content; use `rebuild` when the schema changes.

- `nema sync` (alias `index`) — incremental reindex of changed files. Use it
  for ordinary file **edits, additions, and moves**. `--check` reports
  staleness without mutating; `--force` reindexes every file.
- `nema rebuild` — discards and recreates derived state, reindexing every file.
  **Required after any config change that alters the schema**: adding/changing
  kinds, fields, relations, or embedding dimensions. With embeddings enabled it
  also re-embeds the whole vault (expensive) — see above.
- Nema folds the kind rules into a hash and **fails loud** ("run nema rebuild")
  when the db is stale against config. It never migrates in place.
- `rebuild` and mutating `sync` hold the DB lock; let them exit before running
  `doctor`, `search`, `cypher`, or another index command.
- If `cypher` reports `connection_query: unknown` for a declared column such as
  `n.status` or a declared relation such as `-[:depends_on]->`, verify that the
  DB was rebuilt with the current Nema. Old DBs may still store scalar fields in
  `NoteField` and configured relations in generic `NoteRelation`.

## Troubleshooting

Run `nema doctor` first — it checks config, schema, and embedding coverage.

| Symptom | Fix |
| --- | --- |
| `workspace is not initialized` | `nema init` (or `nema rebuild` if db exists) |
| every note errors `unknown kind` / `missing kind` | declare the kind, or set `[note] kindless_kind`, then `nema rebuild` |
| `run nema rebuild` / schema mismatch | config changed the schema; `nema rebuild` |
| search/graph empty or stale | `nema sync` / `nema rebuild` first |
| config error: conflicting field/relation type | a name has two types/shapes or collides with a built-in column; rename or unify |
| `OPENROUTER_API_KEY is required` | set the key, or disable embeddings |
| `workspace is locked` | wait for the running `sync`/`rebuild` to exit |
| `connection_query: unknown` for `n.status` / `-[:depends_on]->` | stale DB or stale binary; run `nema doctor`, check `Meta.schema_version`, then `nema rebuild` with current Nema |
| `liblbug` linker error | run through `nix develop -c ...` so `ETA_LADYBUG_LIBRARY` is set |
