---
id: indago-5x1
title: "S2: BM25 query wrapper"
status: open
priority: 1
issue_type: task
created_at: 2026-05-28T23:11:36.307Z
created_by: backlog
updated_at: 2026-05-28T23:11:51.081Z
dependencies:
  - issue_id: indago-5x1
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:51.081Z
    created_by: backlog
---

# S2: BM25 query wrapper

## description

Wrap LadybugDB's CALL QUERY_FTS_INDEX into a typed Indago helper. Given a query string and top-K, returns ranked (section_id, score) pairs ordered by descending BM25 score.

## design

Add lib/indago/search.{ml,mli} (new module shared with S3+S4+S5). Public surface for this slice: val bm25 : Db.Connection.t -> query:string -> top_k:int -> ((string * float) list, error) result. Implementation runs CALL QUERY_FTS_INDEX('Section', 'fts_section_text', $query, top_k := $k) RETURN node.id, score via Connection.query with parametrized binding. Decode via Decode.tuple2 Decode.string Decode.float. Surface errors from missing FTS index as a clear schema-out-of-date error. Empty result is Ok [].

## acceptance criteria

Search.bm25 on a fixture vault returns ranked (section_id, score) pairs. top_k limit is honored. Empty query string returns Ok []. Missing FTS index returns a schema error pointing at inv-i7bj. dune build and dune runtest pass.
