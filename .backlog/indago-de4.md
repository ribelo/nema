---
id: indago-de4
title: "Q1: indago cypher QUERY — raw Cypher escape hatch"
status: open
priority: 1
issue_type: task
created_at: 2026-05-30T00:09:20.177Z
created_by: backlog
updated_at: 2026-05-30T00:09:26.899Z
dependencies:
  - issue_id: indago-de4
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-30T00:09:26.899Z
    created_by: backlog
---

# Q1: indago cypher QUERY — raw Cypher escape hatch

## description

Hard graph/state questions can't all be expressed as compositions of typed verbs (search/graph/note). Examples that fall outside the current verb set: filter notes by frontmatter predicates (Q1, Q3, Q6, Q7 from the gap analysis); section-level graph traversals (Q2); shortest paths (Q4); compound predicates (Q5). Building a typed verb for each is unbounded work; agents need an escape hatch to run arbitrary read-only queries against the indexed graph. Schema is already locked by .spec/invariants.md (inv-g0ac, inv-g0ae, inv-g0ag, inv-g0ah, inv-g0ai, inv-g0al); exposing it as a queryable surface costs nothing — agents read the spec each session anyway.

## design

New cmdliner verb `indago cypher QUERY [--param NAME=VALUE]…` in bin/indago/main.ml. The QUERY positional is the Cypher source. `--param NAME=VALUE` is repeatable; values use FP1's parsing rules (bare scalar, comma-list, [[wikilink]] quoted). Read-only contract: indago rejects QUERY containing tokens CREATE, MERGE, DELETE, SET, REMOVE, DROP, COPY (case-insensitive, word-boundary match) at parse time with a Usage_error before touching the DB. Mutations exist exclusively through markdown-files-on-disk (inv-fs9k); Cypher must not bypass that. Read-only queries are concurrent-safe (inv-ibfn) and don't acquire the vault lock. Output: each result row is one JSONL record per inv-o4sa, with column names from the RETURN clause as JSON object keys; values converted via the existing Output.Json shape. TTY mode: pretty-printed table per inv-o1px. Errors (parse, schema mismatch, runtime) exit 64 with structured stderr per inv-o6uc. Help text documents the schema reference (point at .spec/invariants.md sections) and warns that the schema is a versioned contract per inv-g0al.

## acceptance criteria

`indago cypher 'MATCH (n:Note) WHERE n.state = $state RETURN n.id, n.title' --param state=unresolved` returns ghost notes as JSONL. `--param tags=foo,bar` produces a list parameter. Mutating Cypher (CREATE, MERGE, DELETE, SET, REMOVE, DROP, COPY) is rejected at parse time with Usage_error before DB access — verifiable by attempting a CREATE in a test. RETURN column names map to JSON object keys; multi-row results emit one JSONL line per row (inv-o4sa). TTY mode produces a readable table; --json forces JSONL on TTY (inv-o2qy). Schema mismatch (Meta version, dimensions) propagates per inv-g0al. Help text documents schema location and version invariant. Unit tests cover: simple MATCH+RETURN, parameterized MATCH, mutation-keyword rejection, TTY vs JSONL output, schema-mismatch error path. dune build and dune runtest pass.
