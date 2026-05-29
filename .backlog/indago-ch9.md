---
id: indago-ch9
title: "S3: Vector query wrapper"
status: open
priority: 1
issue_type: task
created_at: 2026-05-28T23:11:36.408Z
created_by: backlog
updated_at: 2026-05-28T23:11:50.880Z
dependencies:
  - issue_id: indago-ch9
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:50.880Z
    created_by: backlog
---

# S3: Vector query wrapper

## description

Wrap LadybugDB's CALL QUERY_VECTOR_INDEX into a typed Indago helper. Given a query vector and top-K, returns top-K (section_id, distance) pairs ordered by ascending distance (closer = better).

## design

Extend lib/indago/search.{ml,mli} with: val vector : Db.Connection.t -> query_vec:float array -> top_k:int -> ((string * float) list, error) result. Implementation runs CALL QUERY_VECTOR_INDEX('Section', 'hnsw_section_embedding', $vec, $k) RETURN node.id, distance via Connection.query. The vector is bound via Param.list with Value.Float entries (D0 confirmed FLOAT[N] params work; if not, file an eta-binding bug). Vector dimensionality MUST equal Config.embedding_dimensions; mismatch is an Invalid_value error before the call. Empty result is Ok [].

## acceptance criteria

Search.vector on a fixture vault with a representative query vector returns top-K (section_id, distance) pairs ordered by ascending distance. Mismatched vector length returns an error before hitting the DB. Missing HNSW index returns a schema error pointing at inv-i7bj. dune runtest passes.
