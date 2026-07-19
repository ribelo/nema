# 0004 — Config-derived graph schema and neutral defaults

- Status: superseded by ADR-0005
- Date: 2026-06-20
- Touches: inv-g0ac, inv-g0ai, inv-g0aj, inv-g0ak, inv-g0al, inv-g6mu,
  inv-k0ab, inv-k0ac, inv-k0ad, inv-k0ae, and new inv-k0ag, inv-k0ah,
  inv-g0ap, inv-g0aq, inv-g0ar, inv-g0as

## Context

Nema is meant to be a generic parser/indexer/query engine: any project can
configure note kinds, fields, and relations and use the result as task
backlog, ADR store, ticker database, reading list, or anything else. The
question that forced this decision was whether Nema can serve as a drop-in
replacement for an AI-agent-facing backlog tool, given that LadybugDB is
schema-first (not schemaless).

Investigation showed two problems with the current design:

1. **A product-code opinion leaks in.** `Config.default.note_kinds` is
   compiled to `[note; task; epic]`, with `task` carrying a `status` enum
   (`open`/`blocked`/`done`/`dropped`), a `depends_on` `link_list`, and an
   `epic` `link` named `part_of`. Any workspace whose `config.toml` omits
   `note_kinds` silently inherits a task-tracker model from OCaml. This
   violates the spirit of inv-k0ab.

2. **The generic projection is queryable but inconvenient.** Every node is
   labelled `:Note`; every configured relation is one `NoteRelation` table
   distinguished by a `relation` string property; every non-universal field
   is an EAV row in `NoteField`. So "open tasks whose blockers are all done"
   is a join into `NoteField {key:'status'}` plus a property-filtered
   `NoteRelation` walk. It works, but it is verbose and the relation/field
   contract is invisible to the schema.

Git is the history of record; no event log or audit table is in scope.

## Decision

Nema derives its LadybugDB graph schema from the selected workspace config,
keeping a single `Note` node table but promoting the *declared* contract to
first-class schema.

- Product code ships **no** note kinds. `Config.default.note_kinds = []`.
  A fresh workspace declares its own kinds; `task`/`epic`/backlog are a
  documented config example, never compiled in.
- One `Note` node table is retained; `kind` stays a property (no per-kind
  node tables, no node relabelling, no multi-pair structural edges).
- Each configured **relation name** becomes its own `CREATE REL TABLE
  <relation>(FROM Note TO Note, …)`. The generic `NoteRelation` table is
  removed.
- Each configured **scalar field** (`string`/`number`/`bool`/`enum`) becomes
  a typed, nullable column on `Note`, named for the field. `enum` maps to
  `STRING` with value validation kept in config, not DDL.
- **Undeclared** fields (only legal when the kind sets `extra_fields = true`)
  stay in `Note.frontmatter` JSON and continue to populate `NoteField` EAV
  rows. Declared scalar fields populate their typed column only and are not
  duplicated into `NoteField`.
- Field names and relation names are **workspace-global typed identifiers**:
  the same field name across kinds must share one type; the same relation
  name must share one endpoint shape; collisions are a config-load error.
  Declared names that collide with structural `Note` columns are config
  errors; declared names matching universal keys reuse those columns.
- The schema shape is rebuilt from config at `init`/`rebuild`. Changing
  kinds, fields, or relations already changes `Meta.index_rules_hash`
  (`config.ml:997` folds `note_kinds` in), so a mismatched database fails
  loudly and asks for `nema rebuild`. No in-place migration.

## Consequences

- `MATCH (t:Note {kind:'task'})-[:depends_on]->(b:Note) WHERE t.status = 'open'`
  is the natural query shape — relation labels and field columns are real.
  Filtering a declared field is a typed column scan, not an EAV join.
  (Note: Nema creates only an FTS index today; declared fields are typed
  columns, not separately indexed unless LadybugDB later supports secondary
  indexes.)
- "Literally everything" stays representable: undeclared fields remain fully
  queryable via `Note.frontmatter` and `NoteField`.
- Generic queries that previously matched the single `NoteRelation` label
  (`search.ml:303`, `graph_query.ml`) must enumerate the configured relation
  table names from config; Nema knows them at query time.
- Ghost-promotion and re-key edge redirection
  (`indexer_note_writer.ml:776`, `:918`) must iterate every relation table
  instead of one.
- This supersedes the part of ADR 0002 that named `NoteField`/`NoteRelation`
  as the sole stable projection for configurable frontmatter. ADR 0002's core
  decision (kinds are config, product code does not branch on names) stands
  and is reinforced: removing the compiled defaults makes it literally true.
- A fresh `init` indexes no notes until kinds are declared. This is accepted;
  the `nema` skill becomes the authoritative, instructive setup guide.

## Alternatives considered

**Keep the fixed meta-schema (option a).** Rejected: it forces every backlog
query through EAV joins and a property-filtered single edge table, and hides
the declared contract from the schema. Generic but inconvenient.

**Per-kind node tables (option b1, true `:task` labels).** Rejected: ghost and
kindless nodes have no kind and would need a fallback table plus node
relabelling on promotion (LadybugDB cannot relabel a node); every structural
edge (`HasSection`, `HasField`, `LinksTo`, `Embeds`, `Tagged`) becomes a
config-generated multi-pair rel table enumerating every kind, regenerated on
config change, and depends on unconfirmed LadybugDB multi-FROM/TO support.
The blast radius dwarfs the `:task` sugar it buys.

**Event-sourced backlog tables / audit log.** Rejected: out of scope. Git is
the history; Nema indexes the current file state.

**Lifecycle verbs in Nema (`ready`, `blocked`, `dep add`, `close`).**
Rejected: those are use-case-specific. Read views are documented Cypher
recipes; mutations are `note new`/`note update`. Nema stays generic.
