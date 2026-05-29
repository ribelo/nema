---
id: indago-uw0
title: "D7: `indago index` CLI verb"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-28T14:37:57.440Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D7 done — indago index CLI verb with --no-embed and --force flags;
  missing OPENROUTER_API_KEY exits 64; structural+embedding summaries on stdout.
dependencies:
  - issue_id: indago-uw0
    depends_on_id: indago-afj
    type: blocks
    created_at: 2026-05-28T14:38:56.720Z
    created_by: backlog
  - issue_id: indago-uw0
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:57.632Z
    created_by: backlog
  - issue_id: indago-uw0
    depends_on_id: indago-zn9
    type: blocks
    created_at: 2026-05-28T14:38:58.770Z
    created_by: backlog
  - issue_id: indago-uw0
    depends_on_id: indago-c0j
    type: blocks
    created_at: 2026-05-28T14:38:59.420Z
    created_by: backlog
---

# D7: `indago index` CLI verb

## description

Wire D5 + D6 into a CLI verb. Default: structural phase always; embedding phase always. Flags: --no-embed (skip embedding phase), --force (ignore freshness, reindex everything), --vault PATH and --global per inv-vh4s/vj1t. Output: progress to stderr, final summary record to stdout per inv-o5tb.

## design

cmdliner sub-command in bin/indago/main.ml: indago index. Resolves vault via the same vault-resolution module D3 uses. Calls Db.open_vault with the configured embedding_dimensions; on Schema_mismatch exits Usage_error per inv-g0al. Calls Indexer.index_vault then (unless --no-embed) Indexer.embed_pending. Emits one structural-summary JSONL record and one embedding-summary JSONL record to stdout via Output module. Failures during walk are summarized but do not change the exit code; failures during DB open exit Internal_error.

## acceptance criteria

dune exec indago -- index runs structural + embedding phases against the resolved vault. --no-embed skips the embedding phase. --force ignores freshness. Progress lines go to stderr; summary records go to stdout. Schema-mismatch exit and concurrent-index exit codes are correct per inv-g0al / inv-iaem. dune build + dune runtest pass.
