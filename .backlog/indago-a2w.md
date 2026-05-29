---
id: indago-a2w
title: "S5: indago search QUERY CLI verb"
status: open
priority: 1
issue_type: task
created_at: 2026-05-28T23:11:36.609Z
created_by: backlog
updated_at: 2026-05-28T23:11:51.989Z
dependencies:
  - issue_id: indago-a2w
    depends_on_id: indago-c9w
    type: blocks
    created_at: 2026-05-28T23:11:51.284Z
    created_by: backlog
  - issue_id: indago-a2w
    depends_on_id: indago-ch9
    type: blocks
    created_at: 2026-05-28T23:11:51.586Z
    created_by: backlog
  - issue_id: indago-a2w
    depends_on_id: indago-5x1
    type: blocks
    created_at: 2026-05-28T23:11:51.687Z
    created_by: backlog
  - issue_id: indago-a2w
    depends_on_id: indago-1kc
    type: blocks
    created_at: 2026-05-28T23:11:51.787Z
    created_by: backlog
  - issue_id: indago-a2w
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:51.989Z
    created_by: backlog
---

# S5: indago search QUERY CLI verb

## description

User-facing search verb. Resolves vault, opens connection, embeds query, runs BM25 + vector retrieval in parallel, fuses via RRF, hydrates section/note metadata, emits JSONL hits to stdout. Honors --vault, --global, --top, --input-type, --json/--pretty.

## design

Add a cmdliner sub-command in bin/indago/main.ml: indago search QUERY. Flags: --vault PATH, --global (per inv-vh4s/vj1t), --top N (default 20), --input-type {document|query|none} (per inv-c8tg, default query for search), --json/--pretty (per inv-o2qy). Verb body: Vault.resolve → Db.open_vault with configured embedding_dimensions; on Schema_mismatch exits Usage_error per inv-g0al. Run Query_embed.embed and Search.bm25 in Effect.par; pass results to Search.rrf with top_k from --top; for each fused (section_id, score) MATCH (s:Section {id: $sid})<-[:HAS_SECTION]-(n:Note) RETURN section + note metadata (heading, heading breadcrumb, byte range, parent note title + relative_path); emit one JSONL record per hit via Output.Json with fields {kind:"hit", score, section_id, note_id, note_title, note_path, heading, heading_breadcrumb, byte_start, byte_end}. Missing OPENROUTER_API_KEY → Usage_error per inv-c6re. Empty query string → Usage_error.

## acceptance criteria

dune exec indago -- search "some query" against an indexed fixture vault returns ranked JSONL hits. --top N caps results. --json/--pretty work as in other verbs. Missing OPENROUTER_API_KEY exits 64 with structured stderr per inv-c6re. Schema mismatch exits 64 per inv-g0al. Empty query exits 64. Identical input on identical vault state produces byte-identical output (inv-s5fn). dune build + dune runtest pass.
