---
id: indago-1tn
title: "D2: Vault connection management + Meta version check"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-28T14:37:55.600Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D2 done — Db.open_vault/open_fresh with Meta version +
  embedding_dimensions check; schema dimension mismatch exits 64 in CLI smoke.
dependencies:
  - issue_id: indago-1tn
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:53.917Z
    created_by: backlog
  - issue_id: indago-1tn
    depends_on_id: indago-s4w
    type: blocks
    created_at: 2026-05-28T14:38:58.198Z
    created_by: backlog
---

# D2: Vault connection management + Meta version check

## description

Build the open-vault flow on top of D0's primitives and D1's schema. open_vault opens an existing .indago/db, loads extensions, reads the Meta row, compares stored schema_version and embedding_dimensions against compiled+configured values per inv-g0al — fails loudly on mismatch with text instructing 'delete .indago/ and re-init'. open_fresh creates a new .indago/db, loads extensions, runs Schema.ddl, inserts the Meta row.

## design

Extend lib/indago/db.{ml,mli} with: val open_vault : path:string -> embedding_dimensions:int -> (Connection.t, error) result and val open_fresh : path:string -> embedding_dimensions:int -> (Connection.t, error) result. Both call Database.open_, Connection.connect, and ensure_extensions [json; fts; vector] (from D0). open_vault then runs MATCH (m:Meta) RETURN m.schema_version, m.embedding_dimensions, decodes via Decode, compares against Schema.schema_version (from D1) and the supplied embedding_dimensions; on mismatch returns a Schema_mismatch error with text instructing 'delete .indago/ and re-init' per inv-g0al. open_fresh wraps the bootstrap in Connection.transaction: runs each statement from Schema.ddl in order via Connection.exec (one statement per call), then inserts the single Meta row via CREATE (m:Meta {schema_version: $sv, embedding_dimensions: $dim}). Error type extended with Schema_mismatch and Bootstrap_failed variants over the underlying Eta_ladybug.error.

## acceptance criteria

Db.open_fresh on a clean path creates the full schema and the Meta row. Db.open_vault on a freshly-opened DB returns Ok. Db.open_vault on a DB with a different schema_version returns Schema_mismatch with the exact message format. Db.open_vault on a DB with different embedding_dimensions returns Schema_mismatch. Tests cover: fresh open, normal reopen, version mismatch, dimension mismatch, missing Meta row (treated as corruption). dune runtest passes.
