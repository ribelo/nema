---
kind: requirement
tags: [reconciliation, freshness, indexing, embeddings]
---
# Reconciliation and freshness

## Intent
The live Corpus is kept in agreement with the current Vault through
reconciliation. In V1, reconciliation is triggered on Service startup, by
automatic recursive Vault watching, and by explicit `sync`. Reconciliation
commits whole generations so queries never observe a half-updated Vault.
Indexing has a cheap structural phase and an expensive embedding phase;
structural results never depend on the embedding provider being available. A
malformed file is isolated: it never aborts valid changes or causes its last
successfully indexed representation to be deleted.

## Requirements
- On startup, before making query endpoints available, the service shall perform a complete reconciliation of the Vault; when an interrupted in-place Rebuild must resume, the service shall first bind HTTP and keep health and job-status endpoints available while that Rebuild performs the required reconciliation and mutation. ^rcn-48pn
- Before beginning startup Vault enumeration, the service shall establish watches for the Vault and every supported symlink target and shall buffer events received during reconciliation. ^rcn-wsta
- After committing the startup-discovered Corpus generation, the service shall reconcile the buffered startup change manifest before declaring startup reconciliation complete. ^rcn-wbuf
- While the Service is running, when a `.md` file beneath the Vault is added, modified, moved, or deleted outside `.obsidian/`, the system shall automatically reconcile the change without requiring a client request. ^rcn-zcoj
- When one or more filesystem events are pending, the system shall coalesce them into a change manifest and reconcile only the added, modified, deleted, and moved Vault paths named by that manifest. ^rcn-oydo
- While filesystem events continue to arrive, the system shall wait until 500 milliseconds after the latest event before starting the triggered reconciliation. ^rcn-0lc1
- When no watcher work, maintenance job, embedding-demand change, or retry, quiet-period, or recovery deadline is due, the Service background maintenance fiber shall block until an inotify event, durably accepted job, due deadline, or shutdown signal wakes it, and shall not poll LadybugDB periodically. ^rcn-qies
- When `nema sync` is invoked, the system shall enumerate the Vault to detect additions, modifications, moves, and deletions, but shall parse and structurally reindex only Documents whose current filesystem state differs from the committed Corpus. ^rcn-uy5j
- During startup reconciliation and explicit Sync, the system shall content-hash every eligible Markdown file even when its filesystem metadata is unchanged. ^rcn-hash
- During watcher-triggered reconciliation, the system shall content-hash only paths in the coalesced change manifest. ^rcn-whsh
- A watcher-triggered reconciliation shall not rescan, reparse, delete, or recreate an unaffected Document. ^rcn-inc1
- When an added, deleted, or moved Document can change reference resolution, the system shall recompute the affected stored Reference resolutions without reparsing unaffected Documents. ^rcn-ref1
- If the filesystem watcher reports an overflow or otherwise loses event completeness, then the system shall mark watcher health degraded and perform an authoritative Vault enumeration comparing current file identities and hashes with the committed Corpus. ^rcn-ovfl
- While recovering watcher completeness, the system shall continue serving the previous committed Corpus generation and shall reconcile only Documents found to be added, changed, moved, or deleted rather than rebuild the database. ^rcn-ovrc
- When `POST /sync` receives an empty JSON object, the service shall return `202 Accepted` with `{ "kind": "sync", "id": STRING, "state": STATE }` without waiting for reconciliation or embedding completion. ^sync-x62d
- While a Sync request is accepted or running, when another `POST /sync` is accepted, the service shall return the existing active Sync id rather than create duplicate work. ^sync-9ciw
- The service shall expose the accepted, running, completed, or failed state of a Sync request by its Sync id. ^sync-x0b4
- When `GET /sync/{id}` addresses a retained Sync record, the service shall return its job-status object. ^sync-get1
- The system shall not expose cancellation for an accepted or running Sync request in V1. ^sync-0tck
- The service shall persist the active Sync record and the latest 100 terminal Sync records across Service restarts. ^sync-7ib5
- When a newer Corpus generation supersedes embedding work while a Sync request is running, the system shall keep that request running until complete embeddings are published for the latest generation reached after the request was accepted. ^sync-amhj
- If embedding work for a Sync request fails, then the system shall honor the provider's `Retry-After` instruction or otherwise make at most three attempts with exponential backoff and jitter before marking the request failed with the last error, while preserving queued demand for later automatic retry. ^sync-sjvr
- While a Sync embedding retry is scheduled, service-state shall carry typed Sync-retry operational state containing non-negative integer `attempts_in_cycle`, RFC 3339 UTC `not_before`, nullable RFC 3339 UTC `retry_after_until`, Boolean `bypass_quiet`, and the last provider message; the common job `error` is reserved for terminal failures. The service shall durably persist and restore the operational state across restart and clear it after a successful retry. When a bounded cycle fails, the failed Sync shall retain the retry state alongside its terminal error and coverage details until the queued-demand cooldown expires. ^sync-rdur
- After a bounded embedding retry cycle fails, the system shall start another bounded cycle for the durable queued demand after five minutes or after a longer provider `Retry-After` delay. ^sync-rty5
- The five-minute automatic embedding retry cooldown shall not be configurable in V1. ^sync-ncfg
- A reconciliation shall apply one coalesced change manifest as an atomic Corpus generation, and a query shall observe either the previous or the next committed generation, never a partial mixture. ^rcn-79q2
- While reconciliation is building a candidate generation, the system shall continue serving queries from the previous committed Corpus generation without blocking readers. ^rcn-9whh
- If a required complete Vault enumeration cannot be completed, then the system shall abort that reconciliation, retain the previous committed generation, and report the Vault as unavailable without applying any deletions. ^rcn-gnzn
- If a Vault file cannot be parsed, then the system shall retain its last successfully indexed representation, if any, and shall not reconcile it as a deletion. ^rcn-jw5f
- If a Vault file cannot be parsed, then the system shall report the file path and parse error while continuing to commit valid changes from that reconciliation. ^rcn-6sa6
- The system shall reconcile in two phases: a structural phase that populates the graph and full-text index without calling any embedding provider, and an embedding phase. ^rcn-4oyf
- When reconciliation changes a Document, the system shall commit its structural graph and BM25 state without waiting for embedding work. ^rcn-441c
- The service shall perform filesystem enumeration, file parsing, candidate construction, and embedding-provider calls without holding the exclusive publication gate. ^rcn-gate
- When publishing a Corpus generation or compatible embedding set, the service shall allow active queries to finish, acquire the exclusive publication gate, commit the changed rows and generation state, and then admit new queries. ^rcn-pub1
- Structural, cached-vector, and provider-batch Corpus publications shall construct lazy typed Eta effects; no Ladybug transaction shall begin before the corresponding effect is interpreted. ^rcn-eff1
- Document-hash enumeration, committed-source enumeration, and resolution-index loading shall construct named lazy Eta effects; their Ladybug queries shall not execute while reconciliation work is assembled. ^rcn-reff1
- Embedding readiness verification, pending-batch selection, and queued-demand inspection shall construct named lazy Eta effects; worker scheduling shall interpret them through the Service runtime. ^emb-reff1
- While publication holds the exclusive gate, a newly arriving query shall wait rather than observe intermediate row or index state. ^rcn-wait
- The system shall not maintain a second structural database or generation-specific table set for normal Corpus publication. ^rcn-nshd
- A normal changed-Document reconciliation shall rely on LadybugDB's incremental FTS and vector-index maintenance and shall not drop and recreate either index. ^rcn-idx1
- When replacing an indexed SearchChunk embedding, the system shall transactionally detach-delete the SearchChunk, recreate it under the same id with its replacement vector, and recreate its `HasSearchChunk` relationship rather than update the indexed vector property in place. ^rcn-vec1
- During structural publication, the system shall preserve a SearchChunk vector only when its embedding key is unchanged, shall populate the vector immediately from an existing EmbeddingCache entry, and shall otherwise store a null vector. ^rcn-3hkd
- While embedding readiness is false, the Embedding worker may prepare vectors by transactionally materializing EmbeddingCache rows and replacing corresponding SearchChunk rows without making vector or hybrid search available. ^rcn-32o2
- Before setting embedding readiness true, the system shall recheck the Corpus generation, every current SearchChunk embedding key and vector, and active vector-index compatibility under the exclusive publication gate. ^rcn-cg4r
- The system shall recompute a SearchChunk's embedding only when its embedding key is absent from the embedding cache. ^rcn-d05w
- The embedding phase shall be resumable such that an interrupted run is completed by the next run. ^rcn-u42g
- While the embedding provider is unavailable, structural search and graph queries shall remain available. ^rcn-n79h
- If the Vault is unavailable during a full database rebuild, then the system shall fail the rebuild without replacing the existing database state. ^rcn-viu8
- Before taking the publication gate for a Rebuild, the service shall complete Vault-source enumeration, configuration validation, and required-extension validation. ^rbld-pre1
- When a Rebuild is ready to mutate the database, the service shall allow active queries to finish and shall then rebuild the database in place without constructing or serving a second database. ^rbld-inpl
- While an in-place Rebuild owns the publication gate, query endpoints shall return a typed `rebuild_in_progress` error, while `GET /health`, `GET /sync/{id}`, and `GET /rebuild/{id}` remain available. ^rbld-avl1
- If an in-place Rebuild fails after database mutation begins, then the service shall mark the Rebuild failed, remain structurally unready, keep the partial database inaccessible to queries, and require another Rebuild. ^rbld-fail
- After an in-place Rebuild fails, the service shall not silently reopen the previous or partial database state and shall not restore it from a second database. ^rbld-nold
- During a Rebuild, the system shall index every valid Document and shall omit each malformed Document from the new database because no valid representation of its current bytes exists there. ^rbld-mal1
- When a Rebuild omits one or more malformed Documents, the system shall complete the Rebuild with degraded Corpus health and report an explicit error for each omitted path. ^rbld-mal2
- When `POST /rebuild` receives an empty JSON object, the service shall return `202 Accepted` with `{ "kind": "rebuild", "id": STRING, "state": STATE }` without waiting for rebuild completion. ^rbld-9clu
- While a Rebuild request is accepted or running, when another `POST /rebuild` is accepted, the service shall return the existing active Rebuild id rather than create duplicate work. ^rbld-coal
- The service shall expose the accepted, running, completed, or failed state of a Rebuild request by its Rebuild id. ^rbld-2okr
- A Rebuild shall complete when its replacement structural schema, factual rows, FTS index, and embedding demand are durably committed and the Service is structurally ready. ^rbld-done
- Rebuild completion shall not wait for remote embeddings; Embedding readiness shall remain independent, and Sync shall remain the operation whose completion waits for complete current embeddings. ^rbld-nemb
- When `GET /rebuild/{id}` addresses a retained Rebuild record, the service shall return its job-status object. ^rbld-get1
- The system shall not expose cancellation for an accepted or running Rebuild request in V1. ^rbld-ncan
- The service shall persist the active Rebuild record and the latest 100 terminal Rebuild records across Service restarts. ^rbld-hist
- The service shall use one global maintenance execution slot and shall never run Sync and Rebuild concurrently. ^jobs-z8bg
- While one job kind is running, when a request for the other kind is accepted, the service shall persist the new job in `accepted` state and shall not start it until the running job terminates. ^jobs-fx3w
- The service shall not preempt a running Sync or Rebuild to start an accepted job of the other kind. ^jobs-m9n1
- When the maintenance slot becomes free, the service shall start the waiting job with the earliest `accepted_at`, using Rebuild before Sync only when accepted timestamps are equal. ^jobs-a6v1
- After a Service crash or restart, the service shall resume the previously running Sync or Rebuild under its existing id before starting an accepted waiter, and shall preserve that waiter's id and accepted state. ^jobs-rsm1
- When resuming a running Sync or Rebuild, the service shall preserve its original `started_at`. ^jobs-rsta
- If no persisted job was running after a Service crash or restart, then the service shall select persisted accepted jobs by the normal earliest-acceptance and Rebuild-tie ordering. ^jobs-snev
- When resuming an active Sync, startup reconciliation shall satisfy its pending structural work and the service shall then continue its durable embedding demand. ^sync-rsm1
- When resuming an interrupted in-place Rebuild, the service shall continue that Rebuild before reporting structural readiness. ^rbld-rsm1
- The service shall never report an interrupted Sync or Rebuild as completed unless its normal completion condition is subsequently satisfied. ^jobs-ncmp
- Every Sync or Rebuild job-status object shall contain `kind`, `id`, `state`, and an RFC 3339 UTC `accepted_at`, shall contain `started_at` after work starts and `finished_at` after work terminates, and shall contain `generation`, `summary`, and `error` when applicable. ^jobs-shp1
- A terminal Sync summary shall contain exactly `generation`, `documents_added`, `documents_updated`, `documents_deleted`, `documents_failed`, `embedded_chunks`, and `total_chunks`. ^sync-sum1
- A terminal Rebuild summary shall contain exactly `generation`, `documents_indexed`, `documents_failed`, `sections_indexed`, `search_chunks_indexed`, and `embedding_queue_size`. ^rbld-sum1
- Every job-summary count shall be a non-negative integer, and a failed job may expose its last complete partial summary together with the common error object. ^jobs-sum1
- The service shall persist a job's accepted state before returning HTTP `202`, its running state before beginning work, and its terminal state before exposing that state through status. ^jobs-dur1
- `Job_store` shall own the service-state mutex and expose only typed job lookup, acceptance, start, checkpoint, retry, completion, and failure operations; each operation shall serialize load, validation, mutation, and durable replacement, and `Service` shall neither receive mutable service-state records nor compose separate load and save primitives. ^jobs-txn1
- A durable job shall store one closed phase—accepted, running progress, completed summary, or failed failure—rather than independent optional lifecycle fields. Typed transitions shall reject completion or failure before running, restart or repeated termination of terminal jobs, incompatible operational state, and generation-summary disagreement before persistence. ^jobs-typ1
- Before destructive Rebuild mutation begins, the running Rebuild shall durably record typed `Rebuild_mutation_started` operational evidence. A failed Rebuild shall retain that evidence when its mutation may have left partial derived state; until a later Rebuild completes, startup shall require Rebuild instead of serving that corpus. ^jobs-rrec1
- Durable service-state and operation slots shall be privately constructible; instance registration, active-job installation, terminal-history publication, and restored history shall pass through validating smart operations before save or in-memory publication. ^jobs-st1
- `Maintenance` shall own the durable `Job_store`, interpretation of its Eta transactions, and the background wake generation; `Service` shall coordinate Sync/Rebuild work only through typed Maintenance results and signals. ^jobs-own1
- `Watch_intake` shall own the inotify handle, watcher health, debounce and retry clocks, overflow flag, and coalesced path manifest; `Service` shall consume snapshots and invoke named intake transitions rather than mutate watcher state. ^rcn-wown1
- `Corpus_state` shall own availability, health snapshots, reconciliation and unindexed errors, tag catalog, and resolution index; successful structural publication shall replace the tag catalog and resolution index together. ^corp-own1
- `Embedding_worker` shall own embedding-index compatibility together with worker availability, retry attempts and randomness, demand, and wall/monotonic deadlines; `Service` shall not duplicate those mutable facts. ^emb-own1
- `Corpus_store` shall expose structural mutation only through atomic `publish_structural` and embedding mutation only through atomic cache materialization, `publish_embedding_batch`, or `publish_embedding_state`; every publication shall be a named lazy Eta effect, while row-level Document, stale, delete, reference-resolution, tag-display, readiness, and generation mutators remain private implementation details. ^corp-api1
- When a job terminates, the service shall move it from active to newest-first history and persist both changes in the same atomic service-state replacement. ^jobs-hist
- A Sync or Rebuild job state shall be exactly `accepted`, `running`, `completed`, or `failed`. ^jobs-sta1
- If `GET /sync/{id}` or `GET /rebuild/{id}` addresses an unknown or expired id, then the service shall return HTTP `404`. ^jobs-404x
