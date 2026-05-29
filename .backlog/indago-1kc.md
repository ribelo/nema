---
id: indago-1kc
title: "S4: Reciprocal Rank Fusion"
status: open
priority: 1
issue_type: task
created_at: 2026-05-28T23:11:36.711Z
created_by: backlog
updated_at: 2026-05-28T23:11:51.486Z
dependencies:
  - issue_id: indago-1kc
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:51.486Z
    created_by: backlog
---

# S4: Reciprocal Rank Fusion

## description

Pure function combining the BM25 and vector ranked lists into a single top-K list via Reciprocal Rank Fusion. Industry-standard k constant is 60. Deterministic per inv-s5fn.

## design

Extend lib/indago/search.{ml,mli} with: val rrf : ?k:int -> bm25:(string * float) list -> vector:(string * float) list -> top_k:int -> (string * float) list. The k parameter is the RRF constant (default 60), distinct from top_k (the output limit). For each section_id appearing in either input list, the RRF score is sum over each list it appears in of 1.0 /. (float (k + rank)) where rank is 1-indexed. Sort descending by RRF score; tiebreak alphabetically on section_id for determinism. Truncate to top_k. Pure function — no I/O, no Effect.t.

## acceptance criteria

Search.rrf on representative ranked lists produces correct RRF scores (verifiable by hand against a small fixture). Identical input always yields identical output (determinism). Sections appearing in only one list still appear in the output. Empty inputs return []. top_k cap is honored. Tiebreak is alphabetical on section_id. Pure unit tests in test_search.ml cover the math. dune runtest passes.
