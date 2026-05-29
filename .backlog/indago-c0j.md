---
id: indago-c0j
title: "D5: Indexer vault walker, lock, freshness check"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-28T14:37:56.931Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D5 done — Indexer.index_vault walks vault, holds flock, hash+mtime
  freshness check; lock contention exits 64 with holder PID, repeated --no-embed
  skips fresh files.
dependencies:
  - issue_id: indago-c0j
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:53.190Z
    created_by: backlog
  - issue_id: indago-c0j
    depends_on_id: indago-xuc
    type: blocks
    created_at: 2026-05-28T14:38:56.621Z
    created_by: backlog
  - issue_id: indago-c0j
    depends_on_id: indago-73j
    type: blocks
    created_at: 2026-05-28T14:38:59.520Z
    created_by: backlog
---

# D5: Indexer vault walker, lock, freshness check

## description

Vault-level orchestration on top of D4. Acquire the vault flock per inv-iaem. Walk the vault per file scope rules inv-f1as–inv-f6fx (consumes indago-xuc's file walker). Check per-file freshness via mtime+content_hash per inv-i6ai. For each changed file, call D4's index_file inside the same outer transaction-or-no-transaction strategy. Per-file errors logged structured to stderr per inv-icgp; batch never aborts on a single bad file. Emits a summary record on stdout when complete.

## design

Extend lib/indago/indexer.{ml,mli} with val index_vault : Connection.t -> vault_root:string -> ?force:bool -> unit -> (summary, error) Effect.t where summary records files_scanned, files_indexed, files_skipped, files_failed. Implementation: Eio.Path.with_lock_file <vault>/.indago/lock for the duration; file_walker.iter (from indago-xuc) yielding paths; for each path query existing Note.content_hash and modified, compare against current; if stale or force, call D4.index_file and accumulate the result; structured stderr error per failure; never re-raise. Flock contention exits Usage_error with the holder PID per inv-iaem.

## acceptance criteria

index_vault walks a fixture vault, identifies stale files via mtime+hash, indexes them via D4, logs per-file failures but continues. force:true reindexes everything. Concurrent index_vault on the same vault aborts loudly with the holder's PID. Freshness check skips unchanged files (zero DB writes for a clean vault). The returned summary record matches actual outcomes. dune runtest passes.
