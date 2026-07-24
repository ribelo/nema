---
kind: requirement
tags: [service, transport, http, process]
---
# Service and transport

## Intent
Nema gives a user and their AI agent one persistent local endpoint for querying
one Obsidian Vault: Obsidian as a service. The single long-running service owns
the one derived index and graph. The CLI and any AI agent are thin HTTP clients of that service; no
client touches the database directly. There is one transport (loopback HTTP),
no MCP, and no Unix socket. Obsidian remains the human-facing editor; Nema does
not provide an interactive note-taking interface. Vault file creation and
editing through the service remain outside the current query-only scope.
The redesign changes database ownership and transport, not the meaning of
Nema's existing read capabilities.

**Authentication, authorization, and all permission/security concerns are an
explicit non-goal — not deferred, not "for V1," but out of scope entirely.**
The service binds loopback as a transport choice, not a security control.

## Requirements
- The service shall be a single long-running local process that exclusively owns the derived index and graph. ^svc-h4ro
- The system shall not provide an interactive note-taking user interface. ^svc-4o5w
- The system shall not implement Obsidian plugin APIs. ^svc-qou2
- The service shall not modify files in the Vault. ^svc-mbyn
- The service shall expose its capabilities over exactly one transport: HTTP bound to a loopback address. ^svc-8hih
- The service shall not expose a Unix-domain socket or an MCP interface. ^svc-1ead
- The CLI and AI agents shall obtain index data only as HTTP clients of the service, and no client shall open the database directly. ^svc-nxi7
- When `nema serve` runs, the service shall run in the foreground and log to stderr. ^svc-7h0k
- The foreground Service shall be constructed with its Eta maintenance observer already installed; watcher, inotify, job, and embedding work shall run inside named spans carrying applicable job identity, generation, worker state, pending-path counts, overflow state, and operation status rather than empty attributes. ^svc-otel
- The Service shall be constructed with one immutable runtime containing its Eta effect runners, planner runner, monotonic clock, and either a complete embedding provider or an explicit unavailable reason; production code shall not install those dependencies through post-construction setters or expose transient "not configured" states. ^svc-run1
- Structural availability shall be one closed state: starting, serving, rebuilding, or unavailable with a Vault, rebuild-required, or Corpus reason. The Service shall derive health and query gating from that state rather than independently mutable readiness, rebuild, Vault, and rebuild-required flags. ^svc-avl1
- When `nema daemon` runs, the service shall start as a self-managed background process and persist its PID, unique instance id, base URL, and state location for later management. ^svc-ddft
- Operational instance and job ids shall obtain 128 bits of OS entropy only when a lazy typed Eta effect is interpreted; they shall not depend on wall time, PID concatenation, or process-global pseudo-random state. ^svc-id1
- When `nema daemon` succeeds, the service shall be identity-verified and structurally ready without requiring complete embedding coverage. ^svc-5fot
- While starting a daemon, the parent shall wait until the directly spawned child becomes identity-verified and structurally ready, that exact child exits, or the identity-verified child reports that a Rebuild is required; it shall not report an arbitrary timeout or signal a process identified only by stale registry state, and in the Rebuild-required case it shall leave the Service running so `nema rebuild` can be submitted. ^svc-dwait
- When `nema status` runs, the CLI shall report process liveness, HTTP health, and whether the running Service's instance id matches the persisted registry. ^svc-fj31
- When `nema restart` runs, the system shall stop the identity-verified Service and start a new self-managed background Service. ^svc-wii5
- The CLI shall provide `nema stop` and shall direct it only at the identity-verified Service recorded in the persisted instance registry. ^svc-stop
- The Service health response shall include the process id and unique instance id used by lifecycle commands to verify process identity. ^svc-wret
- While one service instance owns the database, the system shall prevent a second instance from starting against the same database. ^svc-c0dj
- On startup, the service shall acquire single-instance ownership before replacing persisted instance identity. ^svc-own1
- After acquiring ownership, the service shall atomically replace service-state `instance` with the new instance id, process id, base URL, and start time while preserving terminal job history and every active job id. ^svc-norm
- The service shall persist its new instance identity before accepting HTTP traffic. ^svc-nacc
- A stale registry process id shall be treated only as registry evidence and shall never be signalled without successful HTTP identity verification. ^svc-spid
- If `nema stop` targets a process that is not an identity-verified Nema service, then the system shall refuse to terminate it. ^svc-go0g
- If a client cannot reach the service, then the CLI shall fail with an error naming how to start the service, and shall not start the service implicitly. ^svc-0uh3
- The service shall store its derived database, PID, instance registry, and daemon log under `$XDG_STATE_HOME/nema/`, falling back to `~/.local/state/nema/` when `XDG_STATE_HOME` is unset; daemon and restart shall fail before forking when that state directory cannot be prepared. ^svc-qk36
- The service shall persist PID and instance-registry data together with retained Sync and Rebuild records in one atomically replaced service-state file under the Nema XDG state directory. ^svc-stfl
- The service-state file shall be a strict JSON object containing exactly `instance`, `sync`, and `rebuild`. ^svc-sshp
- Service-state `instance` shall contain exactly `id`, `pid`, `base_url`, and an RFC 3339 UTC `started_at`; each operation slot shall contain exactly nullable `active` and newest-first `history`. ^svc-ssin
- A service-state job shall use the settled job-status fields and common error object. ^svc-ssjb
- If the service-state file does not satisfy the one current shape, then the service shall fail loudly rather than migrate, ignore unknown fields, or guess at its contents. ^svc-ssvr
- If service-state cannot be loaded or atomically replaced for an HTTP operation, then the service shall return the common `internal_error` response and shall not accept, start, or expose a job transition that was not durably persisted. ^svc-sserr
- Durable job lookup and transition operations shall construct lazy typed Eta effects; they shall not load, lock, or replace service-state before those effects are interpreted. ^jobs-eff1
- A Job store shall load its durable state lazily under its transaction mutex, serve subsequent operations from one owned snapshot, and publish a replacement snapshot only after its atomic service-state save succeeds. ^jobs-snap1
- CLI lifecycle operations that load or save service-state, prepare daemon state, open or close the configured database, or acquire or release database ownership shall run as named Eta effects; lock release failures shall be reported rather than discarded. ^svc-leff1
- Local file input for `nema parse` shall be read only when a named Eta effect is interpreted; constructing the command operation shall perform no filesystem access. ^cli-peff1
- The supported library facade shall keep the durable service-state schema internal, expose queryable job identity/state through `Service.Job`, and pass the opaque Service startup state only through `Lifecycle.register_current_instance`. ^svc-facd1
- The library `Lifecycle` boundary shall own durable instance registration, database ownership locks, daemon spawning and child cleanup, readiness waiting, process liveness inspection, and identity-verified stop; the CLI entry point shall provide HTTP transport and presentation without reading durable service-state or signalling processes directly. ^svc-life1
- Health collection and partial observation shall construct named lazy Eta effects; no Ladybug health query shall execute before interpretation, and every failed observation query shall remain visible in the returned diagnostics. ^hlth-eff1
- HTTP request object membership, required strings, positive integers, empty-object bodies, and Cypher parameters shall be decoded by one strict Request contract that rejects duplicate, unknown, missing, and wrongly typed members before endpoint execution. ^http-rqct1
- `Http_api` shall map method, path, and the strict request contract to one closed typed route value before Service execution; Service dispatch shall not re-read or reinterpret request JSON. ^http-rout1
- The system shall not introduce a second database for durable process or operation state. ^svc-nodb
- The system shall not create a `.nema/` directory or other Nema-owned control state inside the Vault. ^cfg-2se3
- The system shall read the Vault path, HTTP binding, and embedding settings from `$XDG_CONFIG_HOME/nema/config.toml`, falling back to `~/.config/nema/config.toml` when `XDG_CONFIG_HOME` is unset. ^cfg-tnld
- The V1 `config.toml` root shall contain required `vault` and optional `bind`, and its optional `[embedding]` table shall contain only `model`, `dimensions`, and `quiet_period_seconds`. ^cfg-shp1
- The system shall reject unknown or duplicate configuration keys, unknown tables, and values of the wrong type. ^cfg-val1
- The system shall reject a Vault path that is not absolute or does not name an existing directory, and shall reject a malformed or non-loopback bind address. ^cfg-val2
- Library callers shall construct configuration, bind settings, and embedding settings only through the same validating boundaries used by TOML loading; none of those validated types shall expose a public record constructor. ^cfg-type
- The system shall reject an empty embedding model, non-positive dimensions, or a negative quiet period. ^cfg-val3
- A configuration error shall name the exact key and expected form, and the system shall not ignore or repair invalid configuration. ^cfg-err1
- Configuration-file loading and initialization shall construct lazy typed Eta effects; they shall not inspect or modify the filesystem before those effects are interpreted. ^cfg-eff1
- OpenRouter shall be the only V1 embedding provider and shall not be configurable. ^cfg-prov
- The system shall not expose embedding batch size, concurrency, retry policy, database paths, watcher tuning, or other settings in V1 configuration. ^cfg-min1
- The system shall not accept CLI or environment overrides for configuration stored in `config.toml`; `OPENROUTER_API_KEY` shall remain the only environment-provided embedding credential. ^cfg-16zm
- While the Service is running, changes to `config.toml` shall not take effect until `nema restart`. ^cfg-zwwk
- When no HTTP binding is configured, the service shall bind to `127.0.0.1:6362`; if the configured address cannot be bound, startup shall fail without selecting another port. ^cfg-jwgi
- The Service shall expose unversioned HTTP paths and shall not add a `/v1` or other version prefix in V1. ^svc-q1db
- The Service shall expose command-shaped endpoints for `/search`, `/vsearch`, `/query`, `/cypher`, `/graph`, `/note`, `/sync`, `/rebuild`, and `/health` rather than a generic RPC or resource framework. ^http-uy4p
- The Service shall use `POST` with JSON request bodies for parameterized query and control operations. ^http-post
- The Service shall use `GET` only for health and reads addressed by a previously issued operation id. ^http-get1
- A successful endpoint shall return its endpoint-specific JSON result without a mandatory common success envelope. ^http-fqm3
- An HTTP error shall have the shape `{ "error": { "code": STRING, "message": STRING, "details": VALUE } }`. ^http-qzhq
- Public HTTP error `code` shall be exactly one of `invalid_request`, `not_found`, `ambiguous_reference`, `cypher_not_read_only`, `cypher_timeout`, `embedding_incomplete`, `embedding_provider_unavailable`, `rebuild_required`, `rebuild_in_progress`, `service_unavailable`, or `internal_error`. ^http-code
- Endpoint-specific error facts shall be carried in `details` and shall not be encoded into ad hoc error-code strings. ^http-det1
- The service shall return HTTP `400` for invalid request input or rejected mutating Cypher and HTTP `404` for a missing note or operation id. ^http-4xx1
- The service shall return HTTP `409` when a valid query is incompatible with current Corpus state, including `embedding_incomplete` and `rebuild_required`. ^http-409x
- The service shall return HTTP `503` for structural unavailability, embedding-provider unavailability, or a Rebuild that currently prevents queries. ^http-503x
- The service shall return HTTP `504` when a user-supplied Cypher query reaches its timeout and HTTP `500` for an unexpected internal failure. ^http-5xx1
- When the process receives SIGTERM while serving HTTP, it shall stop accepting HTTP traffic and close Service, database, and lock resources before exiting normally. ^svc-term
- The system shall not ship a systemd user unit in V1. ^svc-r2zv
