---
kind: requirement
tags: [health, readiness]
---
# Health and readiness

## Intent
The service reports its own health and readiness so a client can tell whether
results are trustworthy and fresh. Health inspection is read-only and never
mutates state. The service does not present itself as ready until it can serve
a validated, committed Corpus generation. Readiness and Corpus health are
separate: isolated file errors degrade health without disabling queries.

## Requirements
- The service shall expose a read-only health facility that never creates, deletes, indexes, embeds, rebuilds, or otherwise mutates state. ^doct-35ot
- The service shall expose that facility only as `GET /health` and shall not expose separate `/status` or `/doctor` HTTP endpoints. ^doct-http
- Each machine-readable health check shall have stable `id`, `status`, `severity`, `message`, and `remediation` fields. ^doct-nfze
- The `GET /health` response shall contain process identity, process liveness, structural readiness, Corpus health, the last committed Corpus generation, embedding state, embedding coverage, and an array of machine-readable health checks. ^doct-iqoj
- The top-level `GET /health` object shall contain exactly `pid`, `instance_id`, `ready`, `corpus`, `watcher`, `embedding`, and `checks`. ^doct-shp1
- Health `corpus` shall contain `status`, `generation`, `current_documents`, `stale_documents`, and `unindexed_documents`, and may contain `last_error`. ^doct-csh1
- Health `watcher` shall contain `status` and may contain `last_event_at` and `last_error`. ^doct-wsh1
- Health `embedding` shall contain `status`, `covered_chunks`, `total_chunks`, `queue_size`, and `worker_state`, and may contain `next_batch_at` and `last_error`. ^doct-esh1
- Embedding `worker_state` shall be exactly `idle`, `waiting`, `running`, `backoff`, or `unavailable`. ^doct-wkst
- Worker state `waiting` shall mean queued demand remains inside its quiet period, `backoff` that a retry cycle is scheduled, and `unavailable` that the worker cannot call the provider. ^doct-wkse
- Every timestamp in the health response shall use RFC 3339 UTC. ^doct-time
- The top-level health `ready` field shall be a boolean. ^doct-rdy1
- Corpus health status shall be exactly `healthy`, `degraded`, or `unavailable`. ^doct-cor1
- Watcher status shall be exactly `healthy` or `degraded`. ^doct-wat1
- Embedding status shall be exactly `ready`, `incomplete`, or `unavailable`. ^doct-emb1
- An individual health-check status shall be exactly `healthy`, `unhealthy`, or `skipped`. ^doct-sta1
- Health shall distinguish reconciliation errors and watcher degradation from embedding-configuration and embedding-provider failures. ^doct-rec1
- Health shall report the embedding queue size, worker state, next scheduled batch time when known, and last embedding error. ^doct-7dc7
- When `nema doctor` runs, the CLI shall obtain detailed checks, errors, embedding coverage, worker state, and remediation from the Service health facility. ^doct-xnqa
- When `nema status` runs, the CLI shall render a compact subset of `GET /health`; when `nema doctor` runs, it shall render the full check array. ^doct-cli1
- The service shall not report itself ready until database validation and the initial reconciliation have completed. ^doct-s6nm
- While a validated Corpus generation is committed, the service shall report itself ready even when isolated file errors make Corpus health degraded. ^doct-xe40
- If no validated Corpus generation exists or the Vault cannot be completely enumerated, then the service shall report itself not ready. ^doct-auwf
