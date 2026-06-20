# Configuring a Nema vault

The foundation for every use case. A fresh workspace ships **no kinds** and
indexes nothing until you declare them. Setup is always: `init` → declare kinds
in `config.toml` → `sync`.

## Initialize

```sh
nema init .            # create .nema/ + a kindless starter config + db
```

This writes `<workspace>/.nema/config.toml` with a vault but no kinds. Edit it,
then `nema sync`.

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

To index a repo whose files have no `kind` frontmatter, classify them without
rewriting the files:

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

Embeddings need `OPENROUTER_API_KEY`. With them enabled, `sync --embed`
populates vectors; `vsearch` and `query` then work. Plain `sync`/`rebuild` stay
local while embeddings are disabled.

## Keeping the index fresh

- `nema sync` (alias `index`) does an incremental local structural index.
- `nema rebuild` recreates derived state from scratch.
- **Changing kinds/fields/relations changes the schema.** Nema folds the kind
  rules into a hash and **fails loudly** ("run nema rebuild") when the db is
  stale. It never migrates in place — rebuild.
- `rebuild` and mutating `sync` hold the DB lock; let them exit before running
  `doctor`, `search`, `cypher`, or another index command.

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
| `liblbug` linker error | use the `LD_LIBRARY_PATH` dev-build form (see SKILL.md) |
