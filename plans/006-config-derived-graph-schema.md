# Plan 006: Config-derived graph schema and neutral defaults

> **Executor instructions**: Read this plan fully before starting. It is a
> **behavior-changing** schema refactor, not a perf pass — outputs and tests
> *will* change, and that is expected. Run every verification command. If a
> "STOP condition" occurs, stop and report. When done, update the status row
> in `plans/README.md`.
>
> **Context you do not otherwise have**: this plan is the output of a design
> session. The full rationale, alternatives, and the decisions you must not
> re-litigate are in [`.spec/adr/0004-config-derived-graph-schema.md`](../.spec/adr/0004-config-derived-graph-schema.md).
> Read the ADR first. The invariants this plan enforces are already written
> into [`.spec/invariants.md`](../.spec/invariants.md) (search the IDs listed
> under each phase). If code and an invariant disagree, the invariant wins;
> if you believe an invariant is wrong, stop and report rather than diverge.
>
> **Drift check (run first)**:
> `git diff --stat HEAD -- lib/nema/schema.ml lib/nema/config.ml lib/nema/indexer_note_writer.ml lib/nema/indexer.ml lib/nema/graph_query.ml lib/nema/search.ml`
> All line numbers below are against the commit this plan was written at. On
> any mismatch, re-locate the code by symbol name before editing.

## Status

- **Priority**: P2
- **Effort**: L (multi-file, schema + indexer + query surface)
- **Risk**: HIGH (schema-shape change; ghost promotion and dynamic-relation
  queries are the sharp edges)
- **Depends on**: none
- **Category**: architecture / feature-enablement

## Goal in one sentence

Make Nema's LadybugDB schema derive from the selected config — one `Note`
table, one REL TABLE per configured relation, one typed `Note` column per
declared scalar field — and ship **zero** opinionated default kinds, so any
project (a backlog among them) is purely a configuration of Nema.

## Verification baseline

- Build: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build`
- Tests: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force`
- (Nix equivalents: `nix develop -c dune build`, `nix develop -c dune runtest --force`.)

Expect test churn: tests that asserted the compiled `note`/`task`/`epic`
defaults, the `NoteRelation` table, or all-frontmatter `NoteField` rows must
be rewritten to the new contract. Update them deliberately; do not delete
coverage to make the suite green.

---

## The contract you are implementing

(Authoritative form lives in the invariants; this is the working summary.)

1. **No compiled default kinds.** `Config.default.note_kinds = []`. Kind
   resolution still requires a configured kind or `note.kindless_kind` naming
   one (inv-k0aa, inv-k0af unchanged). A fresh `init` therefore indexes no
   notes until kinds are declared — accepted.

2. **One `Note` node table, `kind` stays a property.** No per-kind tables.

3. **One REL TABLE per configured relation name.** Remove the generic
   `NoteRelation` table. Each relation table is
   `FROM Note TO Note` and keeps the edge properties
   `source STRING, field STRING, path STRING, field_id STRING, ordinal INT64`
   (the old `relation` property is dropped — the table name *is* the
   relation).

4. **Declared scalar field → typed nullable `Note` column.**
   `string`/`enum` → `STRING`, `number` → the float type already used by
   `NoteField.number_value` (match `schema.ml`'s `FLOAT`), `bool` → `BOOL`.
   The `Note` column set built at init/rebuild is: the fixed built-in columns
   **plus** the union of all declared scalar-field columns across all kinds.
   `enum` validation stays in config (it already runs at index time); the
   column is plain `STRING`.

5. **`link`/`link_list` fields are relations, never columns.** They already
   produce relation edges; now those edges land in the per-relation table.

6. **Undeclared fields** (legal only when the kind sets
   `extra_fields = true`) stay in `Note.frontmatter` JSON and keep populating
   `NoteField` EAV rows. **Declared scalar fields populate only their typed
   column** — do not also write them to `NoteField`. `Note.frontmatter` keeps
   the full original frontmatter unchanged (inv-g0ak, inv-g0an).

7. **Global-name typing rule (config-load validation).** Across all kinds:
   - the same field name must declare the same type → else config error;
   - the same relation name must declare the same endpoint shape → else
     config error;
   - a declared field name equal to a structural `Note` column
     (`id`, `kind`, `path`, `filename`, `zk_id`, `content_hash`, `state`,
     `mtime_ms`, `frontmatter`, `inline_fields`) → config error;
   - a declared field name equal to a universal key column
     (`title`, `created`, `modified`, `aliases`) → reuse the existing column,
     do not create a duplicate (validate the declared type is compatible).

8. **Schema regenerates from config.** `index_rules_hash` already folds
   `note_kinds` (`config.ml:997`), so a config change forces `nema rebuild`
   via the existing `Meta` mismatch path (inv-g0al). No in-place migration —
   fail loudly.

---

## Current state (read these before editing)

### `lib/nema/schema.ml` — the fixed schema
- `node_tables ~embedding_dimensions` returns a **static** list including
  `Note` (fixed columns) and `NoteField`.
- `rel_tables` is a **static** list including `NoteRelation`
  (`schema.ml:166`, properties `source/field/path/relation/field_id/ordinal`).
- `ddl ~embedding_dimensions` concatenates node DDL + rel DDL + indexes.
- `node_ddl` / `rel_ddl` already render from the `node_table` / `rel_table`
  records, so generating extra tables/columns is a matter of feeding them a
  config-derived list — the renderers do not need changing.

### `lib/nema/config.ml` — the bug + the validation home
- `default_note_kind` / `default_task_kind` / `default_epic_kind` and
  `default_note_kinds = [note; task; epic]` (≈`config.ml:119-160`).
- `default.note_kinds = default_note_kinds` (in the `default : t` record).
- `default_config_toml` (≈`config.ml:216`) writes `note`/`task`/`epic` into a
  fresh `config.toml`.
- `index_rules_hash` (`config.ml:997`) already canonicalises and folds
  `note_kinds`; schema-shape changes are covered by it.
- The config loader is where the global-name validation (contract item 7)
  must run, after all kinds are parsed.

### `lib/nema/indexer.ml` — field projection
- `build_note_fields ~note_id frontmatter.fields` (called at ≈`indexer.ml:1020`)
  flattens **every** frontmatter key into `NoteField` rows. This must change
  to skip declared scalar fields (they go to columns) while still emitting
  rows for undeclared fields.
- `resolve_frontmatter_kind` (≈`indexer.ml:293`) already errors on unknown /
  missing kind — unchanged, but with no default kinds it now fires for any
  note in an unconfigured workspace (expected).

### `lib/nema/indexer_note_writer.ml` — the writes (sharpest edges)
- `create_fields` / `create_has_fields` (≈line 194/220): `NoteField` + `HasField`.
- `create_relations` (≈line 230) writes the single `NoteRelation` edge
  (`indexer_note_writer.ml:247`). Must target the relation-named table.
- **Ghost promotion** (`indexer_note_writer.ml:776-778`): one query redirects
  `NoteRelation` edges from a promoted ghost. Must now run **once per relation
  table**.
- **Cleanup on re-index** (`:788-789`): `DELETE` the note's outgoing
  `NoteRelation` edges. Must delete from every relation table.
- **Re-key / dependent sources** (`:918-919`): reads dependent `NoteRelation`
  sources for edge redirection on id change (inv-g9rz). Must span every
  relation table.
- The `Note` upsert writes the fixed columns + `frontmatter`/`inline_fields`
  (≈`:159-169`). It must also set the declared scalar-field columns for the
  note's kind (null for fields the note does not carry).

### Query surface that hard-codes `NoteRelation`
- `lib/nema/search.ml:303` — backlinks union
  `[r:LinksTo|Embeds|NoteRelation]`. Must become
  `LinksTo|Embeds|<each configured relation table>`, generated from config.
- `lib/nema/graph_query.ml:63,81,116,117` — four `NoteRelation` queries
  (`links`, `backlinks`, orphan computation). Same: enumerate relation tables
  from config. `graph_query` functions currently take only a `Connection`;
  they will need the configured relation-name list threaded in (the CLI
  already has `vault.config` at every call site in `bin/nema/main.ml`).

---

## Phases

Execute in order. Build after each phase; the suite goes red mid-refactor and
returns green at the end — that is fine, but each phase must at least compile
before the next where noted.

### Phase 1 — Strip compiled default kinds (the bug)
- `Config.default.note_kinds = []`. Delete `default_note_kind`,
  `default_task_kind`, `default_epic_kind`, `default_note_kinds`.
- Rewrite `default_config_toml` to write a kindless starter config
  (`default_vault`, the `[vaults.*]` root, `[files]`, `[embedding]`) with a
  commented pointer to the `nema` skill for declaring kinds. Ship **no**
  `[note.kinds.*]`.
- Enforces: inv-k0ae (rewritten), inv-k0ab (now literally true).
- **Verify**: builds; tests asserting the three default kinds now fail —
  rewrite them to assert an empty default and a kindless starter.

### Phase 2 — Config-load global-name validation (contract item 7)
- After kind parsing, fold all `(field_name, type)` and
  `(relation_name, endpoint shape)` pairs; return a `Config.error` on any
  conflict or reserved-structural-name collision; accept universal-key reuse.
- Add focused config tests: conflicting field types across kinds → error;
  conflicting relation shapes → error; field named `id`/`path` → error; field
  named `title` → accepted (reuses column).
- Enforces: inv-k0ag, inv-k0ah.

### Phase 3 — Config-derived schema (`schema.ml`)
- Change `node_tables` to take the config (or a derived field set) and append
  the union of declared scalar-field columns to the `Note` table.
- Replace the static `NoteRelation` entry with one `rel_table` per configured
  relation name (`FROM Note TO Note`, properties
  `source/field/path/field_id/ordinal`). Keep all other rel tables.
- Thread config into the schema-creation path (`db.ml` open/init builds DDL).
- Treat the changed physical shape as the only schema and recreate the
  disposable derived database; do not add a version or migration path.
- Enforces: inv-g0ac (now dynamic), inv-g0aj (NoteRelation removed,
  per-relation tables added), inv-g6mu, inv-g0ap, inv-g0aq.
- **Verify**: `nema init` on a config with a `depends_on` relation + a
  `status` enum field creates tables `depends_on` and a `Note` table with a
  `status` column (inspect via a probe query or a `schema`-dump test).

### Phase 4 — Indexer writes (`indexer.ml`, `indexer_note_writer.ml`)
- `build_note_fields`: skip declared scalar fields; emit `NoteField` rows only
  for undeclared fields. (Pass the kind's declared-field set in.)
- `Note` upsert: set each declared scalar-field column for the note's kind
  (null when absent), with correct typed params.
- `create_relations`: `MERGE` into the relation-named table; drop the
  `relation` property from the edge.
- Ghost promotion, re-index cleanup, and re-key dependent-source reads: run
  per relation table (iterate the configured relation names).
- Enforces: inv-g0ai (NoteField = undeclared only), inv-g0ak (declared →
  column), inv-g0ar (per-relation edges), inv-g9px/inv-g9rz (promotion/re-key
  across relation tables), inv-g0as (declared scalar not duplicated to
  NoteField).
- **Verify**: index a 2-note vault where note A `depends_on` note B and has
  `status: open`; assert `A.status` column = `open`, a `depends_on` edge A→B
  exists, and no `NoteField {key:'status'}` row for A.

### Phase 5 — Query surface (`search.ml`, `graph_query.ml`, callers)
- Thread the configured relation-name list into `graph_query` and `search`
  backlink queries; build the rel-label union from it.
- Update `bin/nema/main.ml` call sites to pass `vault.config`'s relation names.
- Enforces: inv-g0aj consumer side (no code matches a removed `NoteRelation`).
- **Verify**: `nema graph links`/`backlinks` and `nema search` backlinks
  return the same logical edges as before for an equivalent configured vault.

### Phase 6 — Tests, docs, invariants close-out
- Rewrite `lib/nema/test/test_db.ml` schema/relation/field assertions to the
  new contract; add the Phase-2/3/4 guard tests above.
- Confirm `.spec/invariants.md` matches the shipped behavior (it was edited
  alongside this plan; reconcile any drift).
- **Out of scope for this plan but required follow-ups** (file as separate
  backlog items, do not bundle):
  - **`nema` skill rewrite** — make it the authoritative, instructive setup
    guide: declaring kinds/fields/relations, the global-name rule, and a
    complete copy-paste **backlog config** (`task`/`epic` kinds, `status`,
    `depends_on`, `part_of`, `priority`) plus the Cypher recipes for `ready`
    / `blocked` / `children` / `status`.
    (`/home/ribelo/.pi/agent/skills/knowledge/nema/SKILL.md`)
  - **Planning reference** in `docs/` (`docs/planning.md`) — same backlog
    config + recipes, vault-facing.

## Done criteria (machine-checkable where possible)

- [ ] `dune build` exits 0.
- [ ] `dune runtest --force` passes; default-kind/`NoteRelation`/all-frontmatter
      `NoteField` tests rewritten, not deleted, with equivalent coverage.
- [ ] `rg -n "NoteRelation" lib bin` returns **zero** matches outside tests.
- [ ] `rg -n "default_task_kind|default_epic_kind|default_note_kinds" lib`
      returns zero matches.
- [ ] A workspace configured with a `status` enum field and a `depends_on`
      relation: `Note` table has a `status` column, a `depends_on` REL TABLE
      exists, declared `status` is not in `NoteField`, and
      `MATCH (t:Note {kind:'task'})-[:depends_on]->(b) WHERE t.status='open'`
      runs.
- [ ] Opening a DB that does not satisfy the one fixed physical shape fails
      loudly and asks for `nema rebuild`.
- [ ] `.spec/invariants.md` and ADR 0004 agree with the code.

## STOP conditions (stop and report; do not improvise)

- LadybugDB rejects a `CREATE REL TABLE` whose name comes from config (e.g.
  reserved word, case rules) — relation-name sanitisation needs a design call.
- LadybugDB cannot add arbitrary typed columns to `Note`, or the float type
  for `number` fields differs from `NoteField.number_value`'s — column type
  mapping needs a design call.
- Ghost promotion across many relation tables cannot be expressed without a
  per-table loop that breaks an existing transaction/locking assumption.
- The drift check shows any of the listed files already mid-refactored.
