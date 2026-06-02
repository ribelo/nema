# Indago invariants

This file records the current design invariants for Indago, a personal
knowledge management CLI built around Obsidian-compatible markdown vaults,
LadybugDB-backed graph + FTS + vector search, and the Eta framework.

Each invariant has a stable short ID. References from code, ADRs, and
review threads cite invariants by ID, never by line number.

## Central invariant

inv-fs9k — Markdown files on disk are the source of truth for vault content.
inv-q3xt — LadybugDB is a derived index; it can be discarded and rebuilt from files without data loss.
inv-7m2p — Indexing is explicit. Read-only `indago` CLI invocations such as
`search`, `vsearch`, `query`, and `graph` serve the current derived index
without refreshing file mtimes or mutating vault state.
inv-d8wn — Indago is a parser, indexer, and query tool. It writes to user files only via explicit user-invoked commands (`note new`, future refactor verbs); `index`, `search`, and `graph` never modify files in the vault. Indago owns no state outside its derived index and ephemeral CLI output.

## Vault location and discovery

inv-v4bz — A vault is a directory containing `.indago/` at its root.
inv-vk7r — `.indago/` holds the LadybugDB database and indago-owned local state.
inv-vp2m — Vault discovery walks up from cwd; the first ancestor containing
`.indago/` is the active local vault.
inv-vg9c — When walk-up finds no marker, commands fall back to the global vault.
inv-vh4s — `--vault PATH` overrides discovery and selects an explicit vault root.
inv-vj1t — `--global` ignores discovery and selects the global vault.
inv-vn5d — The global vault lives at `$XDG_DATA_HOME/indago/`
(fallback `~/.local/share/indago/`).
inv-vc8e — Per-vault configuration lives at `<vault>/.indago/config.toml`.
inv-vu6f — Global configuration lives at `$XDG_CONFIG_HOME/indago/config.toml`
(fallback `~/.config/indago/config.toml`).
inv-vw3g — A repo-root `.indago/config.toml` may declare `vault_root = "<subdir>"`,
in which case the actual vault root is `<repo>/<subdir>` and walking up from
inside `<subdir>` resolves to the same vault.

inv-vx4h — Effective configuration is the per-vault config layered over the
global config, key by key. Any key set in `<vault>/.indago/config.toml`
overrides the same key in `$XDG_CONFIG_HOME/indago/config.toml`. Unset keys
fall through to the global value, then to Indago's compiled-in defaults.

## File scope

inv-f1as — Vault scope is files matching `*.md` or `*.markdown` recursively
under the vault root.

inv-f2bt — The following paths are excluded from indexing: `.indago/`,
`.git/`, `.obsidian/`, `node_modules/`, and any directory whose name starts
with `.`.

inv-f3cu — Symlinks within the vault are not followed during walk; they are
logged once to stderr and skipped.

inv-f4dv — Files are decoded as UTF-8. Non-UTF-8 files are skipped with a
structured stderr warning naming the path; indexing continues.

inv-f5ew — Files larger than 10 MB are skipped with a structured stderr
warning naming the path and size; indexing continues.

inv-f6fx — Indago reads only files under the active vault root. Wikilinks
that resolve outside the vault (via `..` segments or absolute paths) are
rejected at resolution time and produce a structured stderr warning.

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
text. Indago does not infer a table AST or table-specific index records.
inv-p4do — HTML blocks are a small raw-block subset: comments, processing
instructions, declarations, and paired raw tags recognized by the parser.
Indago does not claim full CommonMark HTML block coverage.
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
declared via `CREATE NODE TABLE` / `CREATE REL TABLE` at vault initialization.
Indago does not treat the database as schemaless.

inv-g0ab — Required LadybugDB extensions are loaded on every connection open:
`json`, `fts`, `vector`. Missing extensions are a startup error, not a runtime
fallback.

inv-g0ac — The `Note` table has columns: `id STRING PRIMARY KEY`,
`title STRING`, `relative_path STRING`, `filename STRING`, `zk_id STRING`,
`created TIMESTAMP`, `modified TIMESTAMP`, `mtime_ms INT64`, `content_hash STRING`,
`state STRING`, `aliases STRING[]`, `frontmatter JSON`, `inline_fields JSON`.
`Note.relative_path` uses forward slashes and is taken from the vault root
without a leading separator. Absolute paths are computed at runtime as
`vault_root / relative_path`.

inv-g0ad — `Note.id` is the value of `frontmatter.id` if present, else the
vault-relative path without the `.md` extension. Re-keying a note's `id`
requires a re-index of every edge that references it.

inv-g0ae — The `Section` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `level INT8`, `heading STRING`, `heading_id STRING`,
`byte_start INT64`, `byte_end INT64`, `content_hash STRING`,
`embedding FLOAT[<EMBEDDING_DIM>]`, `embedding_model_id STRING`,
`embedding_config_hash STRING`, `text STRING`.

inv-g0af — `Section.embedding` has a fixed dimensionality set at schema
creation. If `embedding.dimensions` is later changed, Indago refuses to open
the database and instructs the operator to delete `.indago/` and re-init.
Indago does not migrate.

inv-g0ag — The `Block` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `block_id STRING`, `byte_start INT64`, `byte_end INT64`,
`text STRING`.

inv-g0ah — The `Tag` table has columns: `name STRING PRIMARY KEY`,
`parent STRING`. Nested tags (`project/work`) populate `parent` with the
immediate ancestor.

inv-g0ai — Relationship tables and their endpoints are: `LinksTo` (Note→Note),
`Embeds` (Note→Note), `LinksToSection` (Note→Section),
`LinksToBlock` (Note→Block), `Tagged` (Note→Tag, with `source STRING`
distinguishing 'frontmatter' / 'inline'), `HasSection` (Note→Section),
`HasBlock` (Note→Block), `ParentSection` (Section→Section).

inv-g0aj — Frontmatter and Dataview inline fields are persisted as the JSON
columns `Note.frontmatter` and `Note.inline_fields` respectively. The
distinction is preserved so query intent ('declared metadata' vs 'inline
annotation') remains expressible.

inv-g0ak — Universal frontmatter keys (`id`, `title`, `created`, `aliases`)
are extracted at index time into their typed `Note` columns. The full
original frontmatter remains in `Note.frontmatter` unchanged.

inv-g0al — A `Meta` node table holds a single row with `schema_version INT64`,
the indexed embedding config fields, and `embedding_config_hash STRING`. On
connection open, Indago compares stored schema and embedding dimensions to its
compiled and configured values. Any mismatch fails loudly and instructs the
operator to run `indago rebuild`. Indago does not migrate in place.

inv-g0am — Every note has at least one Section row. A note's pre-heading
body and headingless notes occupy a synthetic Section with `level = 0`,
`heading = ""`, `heading_id = ""`.

inv-g1hp — Node tables are `Note`, `Tag`, `Section`, and `Block`.
inv-g2iq — A `Note` row exists for every parsed markdown file in the vault,
plus ghost rows for unresolved wikilink targets.
inv-g3jr — A `Section` row exists for every heading-section in a `Note`.
inv-g4ks — A `Block` row exists for every block carrying an explicit `^id`.
inv-g5lt — A `Tag` row exists for every unique tag string used in the vault.
inv-g6mu — The relationship tables enumerated in `inv-g0ai` are the complete
set of edge types. Indago does not introduce ad-hoc edges outside that
list.
inv-g7nv — Sections form a tree per `Note` via `parent_heading`; the tree's
shape mirrors the heading levels in the source.
inv-g8ow — `links_to` and `embeds` always have a defined target node, including
ghost `Note` nodes for unresolved targets.
inv-g9px — A ghost `Note` carries `state = unresolved`; on file appearance the
same row is promoted in place to `state = indexed` and gains content fields.

## Link resolution

inv-l1qy — Wikilink targets match against filename (without `.md`), frontmatter
`aliases`, or H1 text, case-insensitively, in that priority order.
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

inv-c3ob — `embedding.model` and `embedding.dimensions` are configurable per
vault in `<vault>/.indago/config.toml`; both fall through to
`$XDG_CONFIG_HOME/indago/config.toml`, then to the compiled-in defaults
(`inv-c1mz`, `inv-c2na`).

inv-c4pc — The configured `embedding.dimensions` is baked into the
`Section.embedding` column type at vault initialization (`inv-g0af`).
If `embedding.dimensions` changes after init, Indago refuses normal database
operation and instructs the operator to run `indago rebuild`. Indago does not
migrate in place.

inv-c5qd — v1 supports a single embedding backend: `openrouter`. Provider
selection exists in the config schema but accepts only `"openrouter"`.

inv-c5qe — The live effective vault config is the desired embedding config.
The indexed embedding config stored in `Meta` records which config produced
the current vectors. Different vaults may use different live and indexed
embedding configs.

inv-c6re — The OpenRouter API key is read exclusively from the
`OPENROUTER_API_KEY` environment variable. Indago never reads it from a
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

inv-cavi — Sections whose payload exceeds Indago's configured embedding payload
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
LadybugDB capabilities, not a contract Indago exposes.

inv-i9dl — Per-file indexing is one DB transaction: structural writes for
the `Note` row, its Sections, Blocks, Tag edges, and link edges commit
together or roll back together.

inv-iaem — Indexing acquires an exclusive `flock` on `<vault>/.indago/lock`
for the duration of structural and embedding write phases. A second
concurrent `indago index` aborts with a structured stderr error naming the
holding PID; it does not queue.

inv-ibfn — Read-only commands (`search`, `vsearch`, `query`, `graph`,
`cypher`, `note show`) do not acquire any lock and tolerate concurrent
indexing or note edits.

inv-ibga — `indago note new` does not acquire any lock. It creates files
atomically with `O_CREAT | O_EXCL` and on `EEXIST` increments the `-N`
suffix per `inv-n1go` and retries. Two concurrent `note new` invocations
can never produce two files at the same path.

inv-ibhb — `indago note update <ref>` acquires an exclusive `flock` on
`<vault>/.indago/notes-lock` for the read-modify-write window. The lock is
separate from `<vault>/.indago/lock` (which is held by `init` and `index`)
so note edits do not block on indexing. The rewrite is atomic via
`<path>.tmp` + `Unix.rename`. A second concurrent `note update` waits on
the lock; it does not abort.

inv-ibic — `note new` and `note update` do not coordinate with `index`
through locking. They coexist via filesystem atomicity: `index` reading a
file mid-write either sees the pre-rename inode (old content) or the
post-rename inode (new content), never partial bytes. Stale content is
recaptured on the next index pass via mtime comparison (`inv-i6ai`).

inv-icgp — Per-file parse errors are logged to stderr as structured records
and indexing continues for remaining files. The whole batch never aborts on
a single bad file.

inv-irdb — `indago rebuild` is the normal operator-facing recovery path for
schema, embedding dimension, model, or embedding config changes. It recreates
Indago-owned derived database/index state from markdown files and never edits
user notes.

## Search pipeline

inv-s1bj — `indago search QUERY` returns BM25-ranked `Section` hits,
`indago vsearch QUERY` returns vector-ranked `Section` hits, and
`indago query QUERY` returns Reciprocal Rank Fusion of BM25 and vector
retrieval. All hits are paired with their parent `Note`.
inv-s1bk — BM25 query text is treated as conservative literal token search:
control characters are rejected, whitespace separates terms, and each term
is quoted before it is passed to LadybugDB FTS. Phrase, prefix, boolean, and
field-specific FTS syntax are not user-facing query language in v1.
inv-s2ck — Indago never makes LLM calls. Synthesis, summarization, and answer
generation are the caller's responsibility; Indago returns retrieval results
and graph data, nothing more.
inv-s4em — `indago graph` exposes pure graph queries (links, backlinks, tagged,
orphans, neighborhood); it does not call any embedding provider.
inv-s5fn — Search results are deterministic given identical vault state,
identical configuration, and deterministic ordered results from LadybugDB for
the underlying BM25/vector operators.
inv-s6gh — `indago vsearch` and `indago query` fail with a rebuild instruction
when the live embedding config hash differs from the indexed hash in `Meta`.
`indago search` and `indago graph` remain available when only vector
compatibility is unhealthy.

inv-s7hq — `indago cypher QUERY [--param NAME=VALUE]…` runs an arbitrary
read-only Cypher query against the active vault DB. Mutating keywords
(CREATE, MERGE, DELETE, SET, REMOVE, DROP, COPY) and mutating procedure
calls (CALL followed by a procedure name starting with DROP_, CREATE_,
ALTER_, TRUNCATE_, or DELETE_) are rejected at parse time with a usage
error before any DB access; read-only procedures such as
CALL QUERY_FTS_INDEX or CALL QUERY_VECTOR_INDEX are accepted.
Mutations exist only through markdown files on disk (`inv-fs9k`).

inv-s8ir — `indago cypher` does not acquire the vault lock (`inv-ibfn`) and
is safe to run alongside `indago index`. The schema it queries is the
versioned contract pinned by `inv-g0ac`, `inv-g0ae`, `inv-g0ag`, `inv-g0ah`,
`inv-g0ai`, `inv-g0al`; agents detect drift via `Meta.schema_version`.

inv-s9js — Each row returned by `indago cypher` is one JSONL record
(`inv-o4sa`); RETURN-clause column names become JSON object keys.

inv-sakt — Search hits emitted by `search`, `vsearch`, and `query` carry a
`backlinks` field — a list of `{note_id, note_title}` records representing
the hit's parent Note's incoming `LinksTo` and `Embeds` edges. The list is
capped at `search.backlinks_cap` (default 5, configurable per vault per
`inv-vx4h`) and ordered ascending by `note_title` for determinism
(`inv-s5fn`). A note with no incoming edges emits an empty list, not a
missing field.

## Health

inv-h1dc — `indago doctor` is read-only. It never creates, deletes, indexes,
embeds, rebuilds, or mutates vault state.
inv-h2dc — `indago doctor` reports vault discovery, config layering, database
presence, schema compatibility, embedding config compatibility, embedding
coverage, FTS/vector index presence, and `OPENROUTER_API_KEY` presence.
inv-h3dc — `indago doctor --json` emits machine-readable check records with
stable check IDs, status, severity, message, and remediation.
inv-h4dc — `indago doctor` exits 0 when diagnosis completed by default, even
if checks are unhealthy. `--strict` exits nonzero when critical checks are
unhealthy.

## Note creation

inv-n1go — New note filenames follow the Zettelkasten pattern
`YYYYMMDDHHMM-<slug>.md`, where the timestamp is the creation moment in local
time and `<slug>` is a kebab-cased title. When the natural name already
exists, `indago note new` appends the smallest positive integer `n ≥ 2` as
`YYYYMMDDHHMM-<slug>-<n>.md` until the path is free. Generated filenames
(stems) are therefore unique within the vault by construction.

inv-n7tu — Note CLI verbs that operate on an existing note (`note show`,
`note update`) accept a `<ref>` argument that resolves in priority order:
(1) an existing filesystem path (absolute or relative to cwd); (2) a
filename stem matched against `.md` files under the active vault root.
Stem resolution is unambiguous by `inv-n1go`. A `<ref>` that resolves to
zero or more than one file is a usage error.
inv-n2hp — Every new note carries frontmatter `id` (the timestamp), `created`
(ISO 8601), and `aliases: [<original title>]`.
inv-n3iq — Every new note begins with an H1 line matching the original title.
inv-n4jr — Templates are plain markdown files in
`<vault>/.indago/templates/<name>.md` or `$XDG_CONFIG_HOME/indago/templates/<name>.md`.
inv-n5ks — Template substitution is restricted to `{{title}}`, `{{date:FMT}}`,
`{{time:FMT}}`, and `{{uuid}}`; no control flow or expressions are interpreted.
inv-n6lt — `indago note new` prints the new note's absolute path to stdout and
exits 0; `--edit` additionally opens `$EDITOR` on the file.

inv-n8vw — `indago note new` accepts two mutually exclusive input modes per
invocation: a flag mode (positional `TITLE` plus repeatable
`--frontmatter KEY=VALUE`) and a JSON mode (`--json <JSON>` or `--json -`
for stdin). The JSON object has shape `{title, frontmatter, body}` where
`title` is required, `frontmatter` is optional and merged with
auto-generated id/created/aliases, and `body` is optional and replaces the
default H1+template body when present.

inv-n9wx — `indago note update <ref>` accepts two mutually exclusive input
modes per invocation: flag mode (repeatable `--frontmatter KEY=VALUE`) and
JSON mode (`--json <JSON>` or `--json -`). The update JSON shape is
`{frontmatter, body}` (no `title` — retitling would change filename and is
out of scope for v1). `frontmatter` merges into existing fields key by key;
`body` when present replaces the post-frontmatter content entirely. At
least one of `--frontmatter` or `--json` is required.

inv-naxy — `indago note show <ref>` emits one record per note. JSON output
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

inv-o6uc — Exit codes: `0` success, `64` user error (`EX_USAGE`), `70`
internal error (`EX_SOFTWARE`). Other exit codes are reserved.

inv-o7vd — Each CLI invocation is short-lived. Indago has no daemon,
watcher, or persistent process.

## External dependencies

inv-x1tb — The LadybugDB binding lives in Eta; Indago consumes it as a library
and never links the database driver directly. The binding is responsible for
opening the database, loading the `json`, `fts`, and `vector` extensions, and
failing fast if any extension is unavailable.
inv-x2uc — The embedding provider lives in Eta; Indago consumes it through
a single provider-agnostic interface. v1 supports only the `openrouter`
backend (`inv-c5qd`).
inv-x4we — Indago does not bundle model weights, HTTP clients, or database
drivers of its own. Indago may depend directly on Eta-provided HTTP,
embedding, and database libraries (`eta_http`, `eta_ai_*`, `eta_ladybug`) for
runtime construction and integration.
