# Nema invariants

This file records the current design invariants for Nema, a personal
knowledge management CLI built around configured markdown workspaces,
vault directories, explicit indexed files, LadybugDB-backed graph + FTS +
vector search, and the Eta framework.

Each invariant has a stable short ID. References from code, ADRs, and
review threads cite invariants by ID, never by line number.

## Central invariant

inv-fs9k — Markdown files on disk are the source of truth for indexed content.
inv-q3xt — LadybugDB is a derived index; it can be discarded and rebuilt from files without data loss.
inv-7m2p — Index mutation happens only through explicit write/index commands.
Read-only `nema` CLI invocations such as `search`, `vsearch`, `query`, and
`graph` serve the current derived index without refreshing file mtimes or
mutating indexed content. Note-writing commands index the notes they write
before reporting success.
inv-d8wn — Nema is a parser, indexer, and query tool. It writes to user files only via explicit user-invoked commands (`note new`, `note update`, future refactor verbs); `sync`, `index`, `search`, and `graph` never modify indexed content. Nema owns no state outside its workspace `.nema/` directory and ephemeral CLI output.

## Workspace, vaults, and source discovery

inv-v4bz — A Nema workspace is the control root containing `.nema/`. The
workspace is where Nema stores configuration, locks, templates, and the single
derived database. A workspace is not automatically a vault.
inv-vk7r — `<workspace>/.nema/` holds only Nema control state for that
workspace: the LadybugDB database, locks, templates, and workspace config.
inv-vk8s — There is exactly one database per workspace and it lives at
`<workspace>/.nema/db`. There is no per-vault database and no implicit global
database under `$XDG_DATA_HOME/nema`.
inv-vp2m — Local workspace discovery walks up from cwd; the first ancestor
containing `.nema/config.toml` or `.nema/` is the active local workspace. If
no local workspace exists, commands use the globally configured workspace.
inv-vh4s — A workspace may configure one or more named vaults. A vault is a
directory source containing markdown content; it is not required to contain
`.nema/`. A configured vault path may be `.`, meaning the workspace root
itself is intentionally treated as a recursive vault source.
inv-vj1t — The workspace config must declare exactly one default vault. Note
creation commands use the default vault unless the caller explicitly selects
another configured vault by name.
inv-vn5d — The global config may declare the real workspace root used by
`--global`. If that key is absent, global commands fail with an actionable
configuration error. The global config does not create a global database.
inv-vn6rq — Workspace initialization is explicit. `nema init` without `PATH`
or a configured `--global` workspace is a usage error, because cwd is usually
a project checkout, shell scratch directory, or nested path rather than an
intentional workspace root.
inv-vc8e — Workspace configuration lives at
`<workspace>/.nema/config.toml`. Vaults and explicit indexed files are
declared in that workspace config.
inv-vu6f — Global configuration lives at `$XDG_CONFIG_HOME/nema/config.toml`
(fallback `~/.config/nema/config.toml`). It may declare exactly one global
workspace root plus defaults for commands run with `--global`.
inv-vw3g — Every configured vault path and explicit indexed file path is
resolved relative to the workspace root unless absolute paths are accepted by a
future invariant. The resolved real path must stay inside the workspace root.
Paths containing `..` or symlink escapes are refused.
inv-vx4h — Effective configuration is selected from one workspace context at a
time: nearest local workspace, global config fallback, explicit workspace
selection, or forced `--global`. Workspace config overrides compiled-in
defaults for that invocation. Global config supplies only the fallback
workspace and its defaults; it is not layered into local commands.

## File scope

inv-f1as — Index scope is exactly the configured source set: markdown files
under configured vault directories plus configured individual markdown files.
Nema does not recursively index cwd merely because cwd contains `.nema/`.

inv-f2bt — Recursive vault directory scans exclude `.nema/`, `.git/`,
`.obsidian/`, `node_modules/`, and any file or directory whose name starts
with `.`. Explicit indexed files are not discovered by the recursive scanner;
they must be named in config and still must be markdown files inside the
workspace.

inv-f3cu — Symlinks within configured vault directories are not followed during
walk; they are logged once to stderr and skipped. Explicit indexed files and
vault roots are canonicalised and refused if they are symlinks that resolve
outside the workspace.

inv-f4dv — Files are decoded as UTF-8. Non-UTF-8 files are skipped with a
structured stderr warning naming the path; indexing continues.

inv-f5ew — Files larger than 10 MB are skipped with a structured stderr
warning naming the path and size; indexing continues.

inv-f7gy — The source walk distinguishes per-file exclusions from enumeration
failures. Skipping an individual entry (symlink, non-UTF-8, oversized,
dotfile) keeps the listing complete and indexing continues. If a configured
vault directory cannot be enumerated (`readdir` fails), the listing is
incomplete: the source walk returns an error and the indexer aborts before
reconciling, so a partial scan is never mistaken for deletions of missing
notes.

inv-f6fx — Nema reads/indexes only configured source files under the active
workspace root. Note-writing commands write only inside configured vault
directories. Path-shaped wikilinks and local markdown-note links that escape
the workspace are rejected with a structured warning; filesystem paths handed
to indexing or note operations are canonicalised with realpath and refused
when they escape the workspace root.

## Parser

inv-p1ay — `Parser.parse : string -> (Document.t, Parse_error.t) result` is pure.
inv-p2bh — The parser produces a full inline AST faithful enough that
parse → emit → parse is stable on its own output.
inv-p3ck — The parser is single-pass: tokenization, block parsing, and inline
parsing are integrated, not separately materialized.
inv-p4dl — Parser scope is CommonMark inline + Obsidian core (wikilinks,
frontmatter, tags, block IDs, callouts, embeds) + Dataview inline fields +
Mermaid + math + footnotes + Excalidraw detection.
inv-p4dm — Wikilink syntax is the Obsidian-core subset
`[[target#heading|alias]]`, `[[target#^block|alias]]`, and embeds with the
same body grammar. Literal `|`, `#`, or `]]` inside wikilink targets,
fragments, or aliases are unsupported and must remain literal text rather
than being interpreted through an escaping grammar.
inv-p4dn — Pipe tables are unsupported in v1 and remain ordinary paragraph
text. Nema does not infer a table AST or table-specific index records.
inv-p4do — HTML blocks are a small raw-block subset: comments, processing
instructions, declarations, and paired raw tags recognized by the parser.
Nema does not claim full CommonMark HTML block coverage.
inv-p4dp — Blockquotes require each quoted line to carry an explicit `>`
marker. CommonMark lazy continuation and unquoted blank continuation are
outside the v1 parser subset.
inv-p4dr — Lists support explicit space-separated unordered markers, ordered
markers, task markers, nested list items, indented code, and continuation
blocks covered by parser fixtures. Full CommonMark tab expansion and every
edge case of list interruption/continuation are outside the v1 parser subset.
inv-p4dq — A trailing block ID may be extracted through simple inline
formatting containers and wikilink/embed aliases. The inline container
position remains the original syntactic source span, while the container's
content after extraction omits the trailing `^id`.
inv-p5em — Math, Mermaid, and Excalidraw contents are stored as opaque strings
on their containing block; the parser does not interpret them.
inv-p6fn — Frontmatter is a supported YAML subset that round-trips through
JSON: scalars, ISO dates, lists, and nested objects. Unsupported YAML features
such as anchors, aliases, tags, and block scalars are rejected with a parse
error pointing at the line.
inv-p7go — Every AST node carries a byte-range `Position.t` referring to the
original source. Positions are byte offsets in the UTF-8 source, not
character counts.

## Graph schema

inv-g0aa — LadybugDB is schema-first; all node and relationship tables are
declared via `CREATE NODE TABLE` / `CREATE REL TABLE` at workspace initialization.
Nema does not treat the database as schemaless.

inv-g0ab — Required LadybugDB extensions are loaded on every connection open:
`json`, `fts`, `vector`. Missing extensions are a startup error, not a runtime
fallback.

inv-g0ac — The `Note` table has the fixed built-in columns
`id STRING PRIMARY KEY`, `kind STRING`, `title STRING`, `path STRING`,
`filename STRING`, `zk_id STRING`, `created TIMESTAMP`,
`modified TIMESTAMP`, `mtime_ms INT64`, `content_hash STRING`,
`state STRING`, `aliases STRING[]`, `frontmatter JSON`,
`inline_fields JSON`, plus one typed nullable column per declared scalar
field across all configured kinds (see inv-g0ap). The full `Note` column set
is derived from config at init/rebuild; it is not static. `Note.path` is the
canonical absolute filesystem path of the indexed markdown file. Ghost notes
use `path = ""` because no source file exists yet.

inv-g0ad — `Note.id` is the value of `frontmatter.id` if present, else the
workspace-relative path without the `.md` extension with any leading
Zettelkasten timestamp (`YYYYMMDDHHMM-`, see inv-n9xe) stripped from the
filename stem. The timestamp is filesystem ordering only, never identity, so
`kb/tickers/202606191451-nbis.md` has id `kb/tickers/nbis`. Re-keying a note's
`id` requires a re-index of every edge that references it.

inv-g0ae — The `Section` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `level INT8`, `heading STRING`, `heading_fold STRING`,
`heading_id STRING`, `byte_start INT64`, `byte_end INT64`,
`content_hash STRING`, `embedding FLOAT[<EMBEDDING_DIM>]`,
`embedding_model_id STRING`, `embedding_config_hash STRING`, `text STRING`.

inv-g0af — `Section.embedding` has a fixed dimensionality set at schema
creation. If `embedding.dimensions` is later changed, Nema refuses to open
the database and instructs the operator to delete `.nema/` and re-init.
Nema does not migrate.

inv-g0ag — The `Block` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `block_id STRING`, `byte_start INT64`, `byte_end INT64`,
`text STRING`.

inv-g0ah — The `Tag` table has columns: `name STRING PRIMARY KEY`,
`parent STRING`. Nested tags (`project/work`) populate `parent` with the
immediate ancestor.

inv-g0ai — The `NoteField` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `key STRING`, `path STRING`, `ordinal INT64`,
`value_type STRING`, `string_value STRING`, `number_value FLOAT`,
`bool_value BOOL`, `json_value JSON`. It is the typed, flattened EAV
projection of **undeclared** frontmatter fields only — fields not named in
the note's configured kind. Declared scalar fields go to their typed `Note`
column (inv-g0ap) and are not duplicated here (inv-g0as). `NoteField` rows
exist only for kinds with `extra_fields = true`. The markdown file remains
the source of truth.

inv-g0aj — Built-in relationship tables and their endpoints are: `LinksTo`
(Note→Note), `Embeds` (Note→Note), `LinksToSection` (Note→Section),
`LinksToBlock` (Note→Block), `Tagged` (Note→Tag, with `source STRING`
distinguishing 'frontmatter' / 'inline'), `HasField` (Note→NoteField),
`HasSection` (Note→Section), `HasBlock` (Note→Block),
`ParentSection` (Section→Section). Configured relations are **not** a single
generic table: each configured relation name is its own REL TABLE (inv-g0ar).
The generic `NoteRelation` table does not exist.

inv-g0ao — `LinksTo` is the note-reference edge for both Obsidian wikilinks
and normal Markdown links whose destination clearly names markdown note
content: `*.md`, `*.markdown`, or a same-note fragment. Markdown note-link
paths are resolved relative to the source note's workspace-relative directory;
`.` and `..` path segments are normalized, and paths that escape the workspace
are rejected. Markdown links to external URLs and non-markdown assets do not
create note graph edges. Markdown fragments reuse wikilink fragment semantics:
`#Heading` resolves to `LinksToSection`, and `#^block` resolves to
`LinksToBlock`.

inv-g0ak — Frontmatter and Dataview inline fields are persisted as the JSON
columns `Note.frontmatter` and `Note.inline_fields` respectively, always
holding the full original content unchanged. A declared scalar field is
additionally projected to its typed `Note` column (inv-g0ap); an undeclared
frontmatter field is additionally projected to `NoteField` rows (inv-g0ai);
configured relation fields populate the per-relation REL TABLE (inv-g0ar).
The declared/undeclared and frontmatter/inline distinctions are preserved so
query intent stays expressible.

inv-g0an — Universal frontmatter keys (`kind`, `id`, `title`, `created`,
`aliases`, `tags`, `tag`) are extracted at index time into typed columns
or standard tag edges where applicable. The full original frontmatter remains
in `Note.frontmatter` unchanged.

inv-g0ap — Each scalar field (`string`, `number`, `bool`, `enum`) declared by
any configured kind is projected to a typed, nullable column on the `Note`
table, named for the field: `string`/`enum` → `STRING`, `number` → the same
float type as `NoteField.number_value`, `bool` → `BOOL`. `enum` validation
stays in config at index time; the column carries no DDL constraint. A note
leaves columns for fields its kind does not declare as `NULL`.

inv-g0aq — The full graph schema (the `Note` column set and the per-relation
REL TABLE set) is derived from the selected config at init/rebuild, not
static. Schema-shape inputs are folded into `Meta.index_rules_hash`
(inv-g0al), so changing kinds, fields, or relations forces `nema rebuild` and
fails loudly on a stale database. Nema does not migrate in place.

inv-g0ar — Each configured relation name is its own REL TABLE
`FROM Note TO Note` carrying `source STRING`, `field STRING`, `path STRING`,
`field_id STRING`, `ordinal INT64`. The relation identity is the table name,
not a property. `link` fields create one edge; `link_list` fields create one
edge per list item (inv-k0ad). Generic queries over configured relations
enumerate the relation table names from config rather than matching one
generic label.

inv-g0as — A declared scalar field is written only to its `Note` column
(inv-g0ap); it is never also written to `NoteField`. `NoteField` holds
undeclared fields only (inv-g0ai).

inv-g0al — A `Meta` node table holds a single row with `schema_version INT64`,
the indexed embedding config fields, `embedding_config_hash STRING`, and
`index_rules_hash STRING`. On connection open, Nema compares stored schema,
embedding dimensions, embedding config, and index rules to its compiled and
configured values. Any mismatch fails loudly and instructs the operator to run
`nema rebuild`. Nema does not migrate in place.

inv-g0am — Every note has at least one Section row. A note's pre-heading
body and headingless notes occupy a synthetic Section with `level = 0`,
`heading = ""`, `heading_id = ""`.

inv-g1hp — Node tables are `Note`, `NoteField`, `Section`, `Block`,
`Tag`, `Meta`, and `EmbeddingCache`.
inv-g2iq — A `Note` row exists for every parsed markdown file in the configured source set,
plus ghost rows for unresolved wikilink and local markdown-note link targets.
inv-g3jr — A `Section` row exists for every heading-section in a `Note`.
inv-g4ks — A `Block` row exists for every block carrying an explicit `^id`.
inv-g5lt — A `Tag` row exists for every unique tag string used in the configured source set.
inv-g6mu — The built-in relationship tables enumerated in `inv-g0aj` plus the
config-derived per-relation tables (inv-g0ar) are the complete set of edge
types. Nema does not introduce ad-hoc edges outside that set.
inv-g7nv — Sections form a tree per `Note` via `parent_heading`; the tree's
shape mirrors the heading levels in the source.
inv-g8ow — `LinksTo`, `Embeds`, and every configured relation edge (inv-g0ar)
always have a defined target node, including ghost `Note` nodes for
unresolved targets.
inv-g9px — A ghost `Note` carries `state = unresolved`; on file appearance the
same row is promoted in place to `state = indexed` and gains content fields.
Edges that pointed at the ghost (`LinksTo`, `Embeds`, and every configured
relation table per inv-g0ar) are redirected to the promoted note across all
relation tables, not a single generic edge table.
inv-g9rz — Reindexing a file is identified by its absolute `Note.path`, not
its canonical `Note.id`. When a file's frontmatter `id` changes, the old
`Note` row is replaced and incoming note-level `LinksTo`/`Embeds` edges are
redirected to the new id, so links that resolved to the file by name are not
lost without reindexing the linking files.

## Kind rules and frontmatter

inv-k0aa — Every indexed markdown note must either declare explicit
frontmatter `kind` or be covered by explicit `note.kindless_kind` policy
(`inv-k0af`). Missing `kind` without that policy, an unknown kind, or a kind
whose frontmatter violates the selected workspace config is an indexing error
for that file. Nema does not infer a default kind from path, title, tags, or
command context.

inv-k0af — A selected config may explicitly declare `note.kindless_kind` to
classify existing markdown files that have no frontmatter `kind` without
rewriting those files. The value must name a configured kind, participates in
`Meta.index_rules_hash`, and applies only at indexing/query time. `note new`
still requires explicit kind selection.

inv-k0ab — Note kinds are configured only in TOML under
`[note.kinds.<kind>]`. Kind names are arbitrary non-empty strings. Product
code does not special-case kind names such as `note`, `task`, or `epic`,
and ships no compiled-in default kinds (inv-k0ae); their behavior comes
entirely from configuration.

inv-k0ac — A kind rule declares its vault-relative `folder`, optional
`template`, `required` frontmatter fields, `extra_fields` policy, and named
`fields`. A configured field has a type (`string`, `number`, `bool`,
`enum`, `link`, or `link_list`) and may declare a `relation` name.

inv-k0ad — Configured relation fields are the only source of configured
relation edges (the per-relation REL TABLEs of inv-g0ar). `link` fields create
one edge; `link_list` fields create one edge per list item. Relation targets
use normal wikilink note resolution and must point to notes, not sections or
blocks.

inv-k0ag — Field names and relation names are workspace-global typed
identifiers, validated at config load. The same field name declared by more
than one kind must declare the same type; the same relation name must declare
the same endpoint shape. A conflict is a config-load error, not a silent
reconciliation.

inv-k0ah — A declared scalar field name that collides with a structural `Note`
column (`id`, `kind`, `path`, `filename`, `zk_id`, `content_hash`, `state`,
`mtime_ms`, `frontmatter`, `inline_fields`) is a config-load error. A declared
name matching a universal-key column (`title`, `created`, `modified`,
`aliases`) reuses that existing column rather than creating a duplicate, and
its declared type must be compatible.

inv-k0ae — Product code ships no default kinds: compiled
`Config.default.note_kinds` is empty, and `nema init` writes a kindless
starter `config.toml`. A fresh workspace indexes no notes until kinds are
declared (inv-k0aa). Backlog/task/epic configurations are documented examples
in the `nema` skill and `docs/`, never compiled in.

## Link resolution

inv-l1qy — Wikilink targets match against the clean filename stem (without
`.md` and with a leading `YYYYMMDDHHMM-` timestamp stripped per inv-n9xe), the
raw filename stem, frontmatter `aliases`, or H1 text, case-insensitively, in
that priority order. So `[[nbis]]` resolves a note stored as
`202606191451-nbis.md`.
inv-l2rz — On multiple candidate matches, the shortest-unique-path candidate
wins; alphabetical order breaks remaining ties.
inv-l3sa — `[[note#Heading]]` resolves to the first `Section` node in document
order whose heading text matches case-insensitively within the resolved
`Note`.
inv-l4tb — `[[note#^id]]` resolves to a `Block` node by `^id` match within the
resolved `Note`.
inv-l5uc — `[[folder/note]]` restricts candidate matches to those under the
named path before applying the rules above.

## Embedding configuration

inv-c1mz — The default embedding model is `qwen/qwen3-embedding-4b` served
through OpenRouter.

inv-c2na — The default embedding dimensionality is 2560 (the native
dimensionality of `qwen/qwen3-embedding-4b`).

inv-c3ob — `embedding.model` and `embedding.dimensions` are configurable in
the selected workspace context. Local commands read
`<workspace>/.nema/config.toml`; `--global` commands read
`$XDG_CONFIG_HOME/nema/config.toml` for the globally configured workspace.
Unset embedding keys fall through to Nema's compiled-in defaults
(`inv-c1mz`, `inv-c2na`).

inv-c4pc — The configured `embedding.dimensions` is baked into the
`Section.embedding` column type at workspace initialization (`inv-g0af`).
If `embedding.dimensions` changes after init, Nema refuses normal database
operation and instructs the operator to run `nema rebuild`. Nema does not
migrate in place.

inv-c5qd — v1 supports a single embedding backend: `openrouter`. Provider
selection exists in the config schema but accepts only `"openrouter"`.

inv-c5qe — The live effective workspace config is the desired embedding
config. The indexed embedding config stored in `Meta` records which config
produced the current vectors. Different workspaces may use different live and
indexed embedding configs.

inv-c6re — The OpenRouter API key is read exclusively from the
`OPENROUTER_API_KEY` environment variable. Nema never reads it from a
config file. Missing key at any operation that requires it is a clear
startup error naming the variable.

inv-c7sf — At indexing time, sections are embedded with
`input_type: search_document`. At query time, queries are embedded with
`input_type: search_query`. This asymmetric retrieval pattern is the
default.

inv-c8tg — Search commands do not expose an input-type override. Document and
query embedding input policy is part of the embedding config and vector
meaning.

inv-c9uh — The per-section embedding payload is
`<note title>\n<heading breadcrumb>\n\n<section body>`, where breadcrumb is
the ancestor headings joined by ` > ` (e.g. `H1 > H2 > H3`). For synthetic
level-0 sections the breadcrumb is empty and the payload is
`<note title>\n\n<section body>`.

inv-cavi — Sections whose payload exceeds Nema's configured embedding payload
byte limit are truncated at a byte boundary; truncation emits a structured
stderr warning naming the section ID and the truncated byte count.

inv-cbvh — `embedding_config_hash` is the canonical compatibility key for
vectors. It includes provider, model, dimensions, document/query input policy,
and payload format version.

## Indexing

inv-i1vd — Indexing has two phases: structural (synchronous, cheap) and
embedding (queued, expensive).
inv-i2we — The structural phase populates `Note`, `Tag`, `Section`, `Block`,
all edges, and FTS columns; it does not call any embedding provider.
inv-i2wf — `nema sync` is the normal drift-control command. Plain `sync`
runs only the local structural phase. `sync --embed` additionally runs the
embedding phase and may call the configured embedding provider. `sync --check`
is non-mutating drift inspection and exits `65` when configured source files or
requested embedding coverage are stale. `sync --force` structurally reindexes
all configured source files. `nema index` is an alias for `nema sync`.
inv-i3xf — The embedding phase computes a vector for every `Section` whose
`(content_hash, embedding_config_hash)` pair is not already present in the
cache.
inv-i4yg — `(content_hash, embedding_config_hash)` is the embedding cache key;
changing the configured model or other vector-meaning config invalidates
vectors transparently and makes vector/hybrid search unhealthy until rebuild.
inv-i5zh — Embedding work is resumable: an interrupted run leaves the queue
in a state where the next run completes the remaining sections.
inv-i6ai — A file is fresh when its mtime is older than the indexed mtime and
its content_hash matches the indexed `Note` value; otherwise the file is
re-parsed and its sections are re-queued for embedding as needed.

inv-i7bj — Derived LadybugDB indexes are created after their source rows are
current: the structural phase creates/rebuilds the FTS BM25 index on
`Section.text`, and the embedding phase creates/rebuilds the HNSW vector index
on `Section.embedding`.

inv-i8ck — FTS and vector indexes are kept in sync with their underlying
columns; query operators never see a stale index. Whether this happens via
incremental insertion or full rebuild is an implementation choice driven by
LadybugDB capabilities, not a contract Nema exposes.

inv-i9dl — Per-file indexing is one DB transaction: structural writes for
the `Note` row, its Sections, Blocks, Tag edges, and link edges commit
together or roll back together.

inv-iaem — Indexing acquires an exclusive `flock` on
`<workspace>/.nema/lock`
for the duration of structural and embedding write phases. A second
concurrent `nema sync`/`nema index` aborts with a structured stderr error
naming the holding PID; it does not queue.

inv-ibfn — Read-only commands (`search`, `vsearch`, `query`, `graph`,
`cypher`, `note show`) do not acquire any lock and tolerate concurrent
indexing or note edits.

inv-ibga — `nema note new` does not acquire any lock. It creates files
atomically with `O_CREAT | O_EXCL` and on `EEXIST` increments the `-N`
suffix per `inv-n1go` and retries. Two concurrent `note new` invocations
can never produce two files at the same path.

inv-ibhb — `nema note update <ref>` acquires an exclusive `flock` on
`<workspace>/.nema/notes-lock` for the read-modify-write window. The lock is
separate from `<workspace>/.nema/lock` (which is held by `init`, `sync`,
`index`, and `rebuild`) so note edits do not block on indexing. The rewrite is
atomic via
`<path>.tmp` + `Unix.rename`. A second concurrent `note update` waits on
the lock; it does not abort.

inv-ibic — `note new` and `note update` complete the filesystem write first,
then run the normal structural workspace sync before reporting success. The
sync step uses the normal workspace index lock (`inv-iaem`). A write whose
sync step fails is reported as a failed command with the written path and
indexing error; Nema does not silently leave newly written notes unindexed.

inv-icgp — Per-file parse errors are logged to stderr as structured records
and indexing continues for remaining files. The whole batch never aborts on
a single bad file.

inv-irdb — `nema rebuild` is the normal operator-facing recovery path for
schema, embedding dimension, model, or embedding config changes. It recreates
Nema-owned derived database/index state from markdown files and never edits
user notes.

## Search pipeline

inv-s0ai — Search commands resolve exactly one workspace database per
invocation. Without `--global` or explicit workspace selection, they use the
nearest local workspace; if no local workspace exists, they use the globally
configured workspace. If the selected workspace has no configured or
initialized database, the command fails loudly.

inv-s1bj — `nema search QUERY` returns BM25-ranked `Section` hits,
`nema vsearch QUERY` returns vector-ranked `Section` hits, and
`nema query QUERY` returns Reciprocal Rank Fusion of BM25 and vector
retrieval. All hits are paired with their parent `Note` and include the
matched indexed section text as `text`, plus note identity, path, heading,
breadcrumb, and source byte offsets for navigation.
inv-s1bk — BM25 query text is treated as conservative literal token search:
control characters are rejected, whitespace separates terms, and each term
is quoted before it is passed to LadybugDB FTS. Phrase, prefix, boolean, and
field-specific FTS syntax are not user-facing query language in v1.
inv-s2ck — Nema never makes LLM calls. Synthesis, summarization, and answer
generation are the caller's responsibility; Nema returns retrieval results
and graph data, nothing more.
inv-s4em — `nema graph` exposes pure graph queries (links, backlinks, tagged,
orphans, neighborhood); it does not call any embedding provider.
inv-s5fn — Search results are deterministic given identical workspace state,
identical configuration, and deterministic ordered results from LadybugDB for
the underlying BM25/vector operators.
inv-s6gh — `nema vsearch` and `nema query` fail with a rebuild instruction
when the live embedding config hash differs from the indexed hash in `Meta`.
`nema search` and `nema graph` remain available when only vector
compatibility is unhealthy.

inv-s7hq — `nema cypher QUERY [--param NAME=VALUE]…` runs an arbitrary
read-only Cypher query against the active workspace DB. Only queries beginning
with a read-only clause (`MATCH`, `OPTIONAL MATCH`, `WITH`, `UNWIND`,
`RETURN`, `CALL`) are accepted; every other leading clause — including
`ATTACH`, `DETACH`, `INSTALL`, `LOAD`, `UNINSTALL`, `USE`, `EXPORT`,
`IMPORT`, `EXPLAIN`, `PROFILE` — is rejected at parse time with a usage
error before any DB access. Mutating keywords mid-query (`CREATE`, `MERGE`,
`DELETE`, `SET`, `REMOVE`, `DROP`, `COPY`) and mutating procedure calls
(`CALL` followed by a procedure name starting with `DROP_`, `CREATE_`,
`ALTER_`, `TRUNCATE_`, or `DELETE_`) remain rejected as defense-in-depth.
Read-only procedures such as
CALL QUERY_FTS_INDEX or CALL QUERY_VECTOR_INDEX are accepted.
Mutations exist only through markdown files on disk (`inv-fs9k`).

inv-s8ir — `nema cypher` does not acquire the workspace lock (`inv-ibfn`) and
is safe to run alongside `nema sync`. The schema it queries is the
versioned contract pinned by `inv-g0ac`, `inv-g0ae`, `inv-g0ag`, `inv-g0ah`,
`inv-g0ai`, `inv-g0aj`, `inv-g0al`; agents detect drift via
`Meta.schema_version`.

inv-s9js — Each row returned by `nema cypher` is one JSONL record
(`inv-o4sa`); RETURN-clause column names become JSON object keys.

inv-sakt — Search hits emitted by `search`, `vsearch`, and `query` carry a
`backlinks` field — a list of `{note_id, note_title}` records representing
the hit's parent Note's incoming `LinksTo` and `Embeds` edges. The list is
capped at `search.backlinks_cap` (default 5, configurable per workspace per
`inv-vx4h`) and ordered ascending by `note_title` for determinism
(`inv-s5fn`). A note with no incoming edges emits an empty list, not a
missing field.

## Health

inv-h1dc — `nema doctor` is read-only. It never creates, deletes, indexes,
embeds, rebuilds, or mutates workspace state.
inv-h2dc — `nema doctor` reports target resolution, selected config path,
selected workspace root, configured source set, database presence, schema
compatibility, embedding config compatibility, embedding coverage, FTS/vector
index presence, and `OPENROUTER_API_KEY` presence.
inv-h3dc — `nema doctor --json` emits machine-readable check records with
stable check IDs, status, severity, message, and remediation.
inv-h4dc — `nema doctor` exits 0 when diagnosis completed by default, even
if checks are unhealthy. `--strict` exits nonzero when critical checks are
unhealthy.

## Note creation

inv-n1go — New note filenames follow the Zettelkasten pattern
`YYYYMMDDHHMM-<slug>.md`, where the timestamp is the creation moment in local
time and `<slug>` is a kebab-cased title. When the natural name already
exists, `nema note new` appends the smallest positive integer `n ≥ 2` as
`YYYYMMDDHHMM-<slug>-<n>.md` until the path is free. Generated filenames
(stems) are therefore unique within the selected configured vault by
construction.
inv-n9xe — A leading Zettelkasten timestamp on a filename stem
(`YYYYMMDDHHMM-`, the pattern from inv-n1go) is filesystem ordering only, not
note identity. `Slug.clean_stem` strips it when deriving `Note.id` and when
resolving wikilink/ref targets. Identity, linking, and Cypher note ids use the
clean stem; the on-disk filename keeps the timestamp. Two notes that share a
clean stem but differ only in timestamp collide on id and are disambiguated by
the resolver's tie-break (inv-l2rz); rename to resolve.
inv-n1gn — `nema note new` resolves exactly one target vault per invocation.
It first resolves a workspace, then uses the workspace's default vault unless
the caller explicitly selects another configured vault by name. The selected
vault determines the writable content root; explicit indexed files are never
write targets for `note new`.
inv-n1hp — New notes are created only through an explicitly selected configured
kind. In flag mode, `nema note new` requires `--kind KIND`; in JSON mode, the
JSON object requires top-level `kind`. The kind must exist in the selected
workspace config and determines the destination folder, template, required fields,
extra-field policy, and configured field validation.
inv-n1hq — `nema note new` never writes relative to cwd unless cwd is part of
the selected workspace and the selected vault plus configured kind folder
resolves there. Cwd is only an input to workspace discovery, not a note
destination.

inv-n7tu — Note CLI verbs that operate on an existing note (`note show`,
`note update`) accept a `<ref>` argument that resolves in priority order:
(1) an existing filesystem path (absolute or relative to cwd); (2) a
filename stem matched against indexed markdown files in the active workspace.
Stem resolution is unambiguous by `inv-n1go`. A `<ref>` that resolves to
zero or more than one file is a usage error. In all cases the resolved
file must lie within the workspace root and, for writes, inside a configured
vault directory after canonicalisation (realpath, so `..` and symlinks cannot
escape); a ref resolving outside the workspace is refused and never read or
written.
inv-n2hp — Every new note carries frontmatter `id` (the clean filename stem
per inv-n9xe: the stem chosen in inv-n1go with the `YYYYMMDDHHMM-` timestamp
removed, keeping any disambiguating `-<n>` suffix), `kind`, `created` (ISO
8601), and `aliases: [<original title>]`. The on-disk filename keeps the
timestamp prefix (inv-n1go); only the `id` is clean. User-supplied frontmatter
may not include `kind`; it is set only from the explicit kind selection.
inv-n3iq — Every new note begins with an H1 line matching the original title.
inv-n4jr — Templates are plain markdown files in
`<workspace>/.nema/templates/<name>.md` or `$XDG_CONFIG_HOME/nema/templates/<name>.md`.
inv-n5ks — Template substitution is restricted to `{{title}}`, `{{date:FMT}}`,
`{{time:FMT}}`, and `{{uuid}}`; no control flow or expressions are interpreted.
inv-n6lt — `nema note new` prints the new note's absolute path to stdout and
exits 0; `--edit` additionally opens `$EDITOR` on the file.

inv-n8vw — `nema note new` accepts two mutually exclusive input modes per
invocation: a flag mode (positional `TITLE`, required `--kind KIND`, plus
repeatable `--frontmatter KEY=VALUE`) and a JSON mode (`--json <JSON>` or
`--json -` for stdin). The JSON object has shape
`{kind, title, frontmatter, body}` where `kind` and `title` are required,
`frontmatter` is optional and merged with auto-generated id/kind/created/
aliases, and `body` is optional and replaces the default H1+template body
when present.

inv-n9wx — `nema note update <ref>` accepts two mutually exclusive input
modes per invocation: flag mode (repeatable `--frontmatter KEY=VALUE`) and
JSON mode (`--json <JSON>` or `--json -`). The update JSON shape is
`{frontmatter, body}` (no `title` — retitling would change filename and is
out of scope for v1). `frontmatter` merges into existing fields key by key;
`body` when present replaces the post-frontmatter content entirely. At
least one of `--frontmatter` or `--json` is required. A body-only update
preserves the note's frontmatter structure: a note that has no frontmatter
stays that way (no empty `---`/`---` block is synthesized).

inv-naxy — `nema note show <ref>` emits one record per note. JSON output
(piped or `--json`) is `{path, frontmatter, body}` where `body` is the raw
markdown bytes after the frontmatter close marker (or all bytes when no
frontmatter is present). The shape is the read-side counterpart of
`inv-n8vw`'s create shape minus `title` plus `path`.

## Effect placement

inv-e1mu — `Effect.t` is reserved for I/O, embedding calls, time, randomness,
and DB access at runtime boundaries. Low-level DB helpers may return plain
`result` when the caller already owns the effectful boundary.
inv-e2nv — Pure functions (parsing, AST transformations, ranking math)
return plain values or `result` and never `Effect.t`.
inv-e3ow — The I/O boundary is the only place that lifts pure results into
`Effect.t`.

## Output

inv-o1px — Stdout emits JSONL (one record per line) when not a TTY, and
pretty colored output when a TTY.
inv-o2qy — `--json` forces JSONL; `--pretty` forces pretty regardless of TTY.
inv-o3rz — Errors are written to stderr regardless of stdout format and
regardless of `--json` / `--pretty`.
inv-o4sa — Each JSONL record is exactly one logical unit (one search hit,
one graph row, one note); records do not span lines.

inv-o5tb — Logs, warnings, and progress reporting go to stderr. Stdout is
reserved for results.

inv-o6uc — Exit codes: `0` success, `64` user error (`EX_USAGE`), `65`
sync required (`EX_DATAERR`) for stale `sync --check`, and `70` internal error
(`EX_SOFTWARE`). Other exit codes are reserved.

inv-o7vd — Each CLI invocation is short-lived. Nema has no daemon,
watcher, or persistent process.

## External dependencies

inv-x1tb — The LadybugDB binding lives in Eta; Nema consumes it as a library
and never links the database driver directly. The binding is responsible for
opening the database, loading the `json`, `fts`, and `vector` extensions, and
failing fast if any extension is unavailable.
inv-x2uc — The embedding provider lives in Eta; Nema consumes it through
a single provider-agnostic interface. v1 supports only the `openrouter`
backend (`inv-c5qd`).
inv-x4we — Nema does not bundle model weights, HTTP clients, or database
drivers of its own. Nema may depend directly on Eta-provided HTTP,
embedding, and database libraries (`eta_http`, `eta_ai_*`, `eta_ladybug`) for
runtime construction and integration.
