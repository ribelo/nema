---
id: indago-vu9
title: Search and graph CLI verbs
status: open
priority: 3
issue_type: epic
created_at: 2026-05-27T14:01:52.762Z
created_by: backlog
updated_at: 2026-05-28T22:24:03.343Z
dependencies:
  - issue_id: indago-vu9
    depends_on_id: indago-rx1
    type: blocks
    created_at: 2026-05-27T14:02:08.246Z
    created_by: backlog
  - issue_id: indago-vu9
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-27T14:02:08.347Z
    created_by: backlog
---

# Search and graph CLI verbs

## description

Implement the two query verb families: indago search QUERY (RRF retrieval over BM25 + vector, returns ranked Section hits) and indago graph subcommands (links, backlinks, tagged, orphans, neighborhood — pure graph queries). Honor inv-s1bj, inv-s2ck, inv-s4em, inv-s5fn. Indago performs no LLM synthesis; callers consume search results and synthesize themselves if they want prose.

## design

Depends on the indexer epic (schema and data populated). Search hot path makes no LLM calls (inv-s2ck — Indago never calls an LLM). Graph queries are pure Cypher against the LadybugDB tables, no embeddings, no LLM (inv-s4em). Tasks decompose during refinement: query embedder for vector retrieval, BM25 query path, RRF fusion, top-K + pagination, graph subcommands one by one.

## acceptance criteria

indago search returns deterministic ranked results (inv-s5fn) for identical input. indago graph links/backlinks/tagged/orphans/neighborhood return correct results against fixture vaults. --input-type CLI flag overrides asymmetric default per inv-c8tg. Both verbs honor TTY-aware output per inv-o1px.
