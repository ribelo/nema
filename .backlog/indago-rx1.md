---
id: indago-rx1
title: LadybugDB schema and indexer pipeline
status: closed
priority: 2
issue_type: epic
created_at: 2026-05-27T14:01:52.360Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: "Epic complete — D0-D7 all shipped. 14 LadybugDB/indexer tests
  pass. CLI smokes verified: init=0, schema-dim mismatch exits 64, missing
  OPENROUTER_API_KEY exits 64, lock contention exits 64 with holder PID,
  repeated index --no-embed skips fresh files."
dependencies:
  - issue_id: indago-rx1
    depends_on_id: indago-8we
    type: blocks
    created_at: 2026-05-27T14:02:08.144Z
    created_by: backlog
  - issue_id: indago-rx1
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-27T14:02:08.648Z
    created_by: backlog
comments:
  - id: 1
    issue_id: indago-rx1
    author: backlog
    text: "Eta now exposes eta_ladybug
      (Database/Connection/Pool/Query/Decode/Param). Decomposing into 8 tasks.
      Removing epic-level blocker on indago-xuc since D0/D1/D2/D4/D6 don't need
      vault discovery — only D3 (init) and D5 (walker/lock) do, and those carry
      their own task-level blockers. Per user: gaps in eta_ladybug surface
      during this work get filed back as bug tasks tagged eta-binding."
    created_at: 2026-05-28T14:36:08.779Z
---

# LadybugDB schema and indexer pipeline

## description

Connect the parser AST to LadybugDB. Define the canonical schema (every Note/Section/Block/Tag table and every relationship table per Graph schema invariants). Implement the two-phase indexer: structural phase (synchronous, populates nodes/edges/FTS) and embedding phase (queued, resumable). Honor inv-i9dl (per-file transactional), inv-iaem (vault flock), inv-icgp (parse errors don't abort batch), inv-i7bj (FTS+HNSW indexes), inv-cavi (oversized section truncation).

## design

Depends on parser sub-epic (indago-8we) being far enough along that a Document.t can be walked. Depends on Eta's LadybugDB binding for connection management and Cypher execution. Depends on Eta's embeddings module for the embedding phase. Tasks decompose during refinement once the parser lands and the Eta surface is concrete. Key tasks already foreseen: schema bootstrap, Note row writer, Section row writer with embedding column, Block writer, Tag writer + edges, link-resolution edge writer (with ghost-node creation per inv-g9px), FTS index creation, vector index creation, embedding queue with content-hash cache (inv-i3xf, inv-i4yg), embedding worker with truncation, vault lock acquisition, mtime-based freshness check (inv-i6ai).

## acceptance criteria

indago index walks the vault per file scope rules, parses each .md file, and writes a transactional record per file. Notes, Sections (including synthetic level-0 per inv-g0am), Blocks, and Tag edges are populated. Wikilinks resolve per inv-l1qy through inv-l5uc and produce real or ghost edges per inv-g8ow / inv-g9px. FTS index on Section.text and HNSW vector index on Section.embedding are created and kept fresh. Embedding queue processes pending sections; (content_hash, model_id) cache prevents redundant calls. Concurrent indexing aborts loudly per inv-iaem. Per-file parse errors log to stderr and don't abort the batch.
