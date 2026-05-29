---
id: indago-s4w
title: "D0: Eta LadybugDB integration smoke test + lib/indago/db scaffold"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-28T14:37:57.340Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.178Z
closed_at: 2026-05-28T22:16:32.178Z
close_reason: D0 done — lib/indago/db is the eta_ladybug wrapper with
  ensure_extensions; smoke tests pass.
dependencies:
  - issue_id: indago-s4w
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:52.865Z
    created_by: backlog
comments:
  - id: 1
    issue_id: indago-s4w
    author: backlog
    text: "Eta commit db01f816a (feat: add ladybug extension helpers) lands the
      Extension lifecycle (install/load/update/uninstall/list) and explicit
      transactions (begin/commit/rollback + Connection.transaction +
      Pool.transaction). D0 scope tightened: no Db.with_transaction wrapper, no
      LOAD-EXTENSION-via-exec; consume Eta's surface directly. ensure_extensions
      is the only Indago-side ergonomic helper. Remaining D0 probes: Param.list
      for FLOAT[N] vector columns; Decode for JSON-column values; query_string
      semantics; one-statement-per-exec assumption; Pool/Effect interop
      ergonomics; error_category accuracy."
    created_at: 2026-05-28T17:58:55.862Z
---

# D0: Eta LadybugDB integration smoke test + lib/indago/db scaffold

## description

Wire Eta's eta_ladybug into Indago. Open an in-memory database, install + load the json/fts/vector extensions via Eta's Extension API (commit db01f816a in eta), define a small schema, exercise transactions via Connection.transaction, exercise the Pool API. Deliverables: (a) lib/indago/db.{ml,mli} as Indago's thin re-export of eta_ladybug with Indago-flavored error mapping, (b) a smoke-test that exercises every API surface we plan to consume, (c) a list of remaining gaps filed as separate bug tasks tagged eta-binding so the Eta maintainer can fix them. This task is the first sanity check that the binding can do what the rest of the indexer needs. Note that as of eta@db01f816a the extension lifecycle and transactions are native APIs; we do NOT write our own LOAD EXTENSION-via-exec or BEGIN/COMMIT-via-exec wrappers.

## design

Add eta to dune-project depends list. Create lib/indago/db.{ml,mli} as a thin re-export layer over eta_ladybug, exposing: Db.Extension (re-exports Eta_ladybug.Extension), Db.Connection (re-exports Eta_ladybug.Connection), Db.Pool, Db.Database, plus an Indago error type that wraps Eta_ladybug.error with operation context so callers don't import eta_ladybug directly. One ergonomic helper: val ensure_extensions : Connection.t -> Extension.official list -> (unit, error) result that calls loaded_extensions, computes the diff, install_extension + load_extension for each missing, returns Ok once all are loaded (idempotent). No transaction wrapper — Connection.transaction already exists in eta. Smoke test in lib/indago/test/test_db.ml exercises: Database.open_memory; Connection.connect; ensure_extensions for [json; fts; vector]; CREATE NODE TABLE Foo(id STRING PRIMARY KEY, name STRING); CREATE REL TABLE Bar(FROM Foo TO Foo); insert via parametrized exec; query via Query builder + Decode; Connection.transaction wrapping a multi-row insert with rollback path; Pool.create + Pool.query + Pool.transaction; CALL CREATE_FTS_INDEX after json+fts loaded; CALL CREATE_VECTOR_INDEX with a small FLOAT[4] column. Each surprising behavior, missing API, ergonomic friction, or undocumented edge is filed as a separate `bug` issue with title prefixed 'eta-binding:' and a comment on indago-s4w linking to it. Remaining unknowns to probe: Connection.exec for one-statement-per-call semantics; Param.list for fixed-dim FLOAT[N] vector columns; Decode for JSON-column values returned by FTS/vector queries; query_string semantics (returns serialized JSON?); Pool blocking_pool ergonomics; error_category accuracy on real LadybugDB failures; multi-extension install ordering.

## acceptance criteria

lib/indago/db.{ml,mli} exists as a thin re-export of eta_ladybug plus the ensure_extensions helper. The smoke test in lib/indago/test/test_db.ml passes: opens an in-memory DB; ensures json/fts/vector are loaded via the Extension API; defines a small schema; inserts and queries data via both Connection and Pool APIs; runs and rolls back transactions via Connection.transaction; creates an FTS BM25 index and an HNSW vector index on a tiny FLOAT[4] column. Every gap encountered is filed as a separate `bug` task with title prefixed 'eta-binding:' and a comment on indago-s4w linking to it. dune build and dune runtest pass. ensure_extensions is idempotent — running it twice produces no errors and no duplicate work.
