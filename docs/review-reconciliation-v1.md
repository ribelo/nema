# Thermo-Nuclear Review V1 Reconciliation

## Purpose

This audit reconciles every finding in `/tmp/thermo-nuclear-nema-review-v1.md`
against the current `redesign/knowledge-service` implementation. It exists
because the source review is an external temporary file and its completion
evidence must remain with the repository.

The review covered four cross-cutting violations, blockers B1–B10, redesign
items J1–J8, significant majors, and minors. No V1 finding remains open.

## Verification

Run the complete quality gate from the repository root:

```sh
OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- \
  dune runtest --force
```

The final implementation run passed 314 tests: 12 parser-rich, 79 core, 8
watcher, and 215 service tests. The commands and counts describe the state at
commit `fdbb6e8`; rerun the gate after any later change.

## Cross-cutting findings

| Finding | Resolution evidence |
|---|---|
| Silent failures | Corrupt search rows fail (`6f805f4`); corrupt cache rows fail (`820eda5`); partial Health observations report diagnostics (`37abe04`, `0fb11f8`); invalid Service state fails construction (`4a3faff`); watcher read failure degrades and rescans (`d37133b`); DB close failures are logged (`6aee4e6`); the lossy legacy parser conversion was deleted (`0ebdc56`, `4849bb3`). |
| Illegal states | Search plans are closed (`e7c3e2e`); jobs use closed phases and typed transitions (`d26c8bb`, `d90645f`); configuration is privately constructible (`21d9b68`, `c08152b`); links, health, availability, IDs, and embedding deadlines use closed types (`f74c109`, `5c94f00`, `ebc7174`, `b8f041f`, `ae8b1f4`). |
| Durability and atomicity | Service-state replacement fsyncs file and directory (`969e194`); embedding readiness is one durable publication (`6178ca6`); Corpus structural and embedding operations own atomic publication (`6664ba9`, `8110f39`, `a680514`). |
| Effect discipline | Search, graph, note, Vault, config, IDs, Corpus publication/read, jobs, health, lifecycle, executable DB, and local parse-file I/O construct named lazy Eta effects (`b02440b`, `51b5eb1`, `50dba66`, `7fc0fb8`, `c9f2568`, `55a663a`, `71fa751`, `8110f39`, `ddd5d03`, `31c026d`, `1345d65`, `fdbb6e8`). Cypher classification is deferred (`ee4cdb8`). |

## Blockers

| ID | Resolution | Primary commits |
|---|---|---|
| B1 | RRF retains the complete fused union until the per-Document cap and final top-k. | `8de4a32` |
| B2 | Parse JSON preserves integer/decimal lexemes through one canonical number implementation and rejects non-JSON numbers. | `9c70f45`, `15c67cb`, `22a3ab0` |
| B3 | Ordered-list markers use bounded parsing and malformed oversized markers cannot raise. | `41ce7cc` |
| B4 | Bare-autolink detection no longer rescans the remaining input at every byte. | `618c366` |
| B5 | Property references originate from positioned YAML value spans rather than fabricated text search. | `837a7bb` |
| B6 | Retry-After remains typed through provider failure and the retry policy is explicit and bounded. | `4ed6a7e`, `db16d99` |
| B7 | Embedding-ready state and checkpoint publish atomically after generation and coverage verification. | `6178ca6`, `7f5a011` |
| B8 | The Cmarkit/Obsidian parser writes the canonical AST directly; the legacy AST and lossy converter are gone. | `0ebdc56`, `4849bb3`, `93333dc` |
| B9 | Config duplicate detection uses semantic TOML key/table parsing and rejects collisions before decoding. | `6a7569d` |
| B10 | Durable jobs are closed phases with typed start/checkpoint/complete/fail transactions and typed operational state. | `d26c8bb`, `bf5c09f`, `2d632be`, `b0b31e5` |

## Code-judo redesign

| ID | Resolution | Primary commits |
|---|---|---|
| J1 | One canonical rich parser and AST remain. Structure scanning and Project collection are single paths. | `0ebdc56`, `d71e571`, `0c42715`, `93333dc` |
| J2 | `Job_store` owns typed durable transactions and publishes snapshots only after successful save. Raw state construction is private. | `bf5c09f`, `2bbf04b`, `0526979` |
| J3 | Service state is split among abstract `Maintenance`, `Watch_intake`, `Corpus_state`, and `Embedding_worker` owners. `Service.t` has no mutable fields; `Http_api` decodes a closed route before dispatch. | `b6992c8`, `c40ffe2`, `b6f452b`, `4c6fd9a`, `0b3e325` |
| J4 | Positioned frontmatter grounds property references and maintenance work emits contextual spans. | `837a7bb`, `6209209`, `ab802f9` |
| J5 | `Corpus_store` owns set-wise atomic structural/embedding publication; row mutation primitives are private and read/publication I/O is lazy. | `6664ba9`, `6be6cab`, `bf59547`, `8110f39`, `8d1c596`, `fae791e` |
| J6 | `Request_contract` and `Http_api` enforce strict endpoint shapes; Vault and watcher share one topology traversal. | `f2288af`, `0b3e325`, `249ab99`, `2e77221` |
| J7 | Rebuild creates only the fixed physical schema; the introspection/generalized schema engine is deleted. | `de0eacf`, `b5ece67` |
| J8 | JSON numbers are consolidated, the supported facade excludes internals, durable state is opaque, and process lifecycle is one deep library boundary. | `15c67cb`, `6c4a4a3`, `a8b150f`, `8564abd`, `1345d65` |

## Significant majors

| Area | Resolution evidence |
|---|---|
| Search/query performance | BM25 is bounded in Ladybug (`fa1b732`), hydration is batched (`d83544a`), neighborhood traversal is bounded (`67bf1d6`), and note resolution uses a generation-scoped index (`efc8f5b`). |
| Typed graph results | Graph queries return typed rows with a closed resolution target; HTTP performs serialization (`7bd2acf`). Malformed resolution shapes fail (`6c178cc`). |
| Filter compilation | `Filter.t` is abstract and validated filters compile to parameterized DB fragments (`faffeeb`, `56b9cb9`). |
| Vault read boundary | Final-component symlinks are refused at the file-descriptor boundary (`63c8f98`). |
| CLI trust boundary | Persisted URLs require loopback (`f0ef8b0`), response bodies are bounded (`286cc5d`), structured errors survive (`659f268`), and lifecycle policy lives in `Lifecycle` (`1345d65`). |
| Config safety | Init is atomic/exclusive and fsyncs publication (`5bb996f`); config components require validated constructors (`21d9b68`, `c08152b`). |
| Frontmatter scanners | One structure scanner rejects malformed escapes/quotes and supplies positioned values (`d71e571`, `f083a46`, `837a7bb`). Duplicate decoded YAML keys and invalid projected numbers fail (`6c2ed6b`, `22a3ab0`). |
| V1 boundary | The Markdown authoring emitter and dead public helpers were deleted (`41e630c`, `8a22f35`). |
| Observability | Maintenance operations require named spans and contextual attributes; diagnostics use the structured stderr logger (`6209209`, `ab802f9`, `b1ea01f`). |
| Stable IDs | Tuple components use length-prefix encoding and typed discriminators (`4154d90`, `b8f041f`). |

## Minors

| Finding | Resolution evidence |
|---|---|
| Blank-boundary fallback selected the earliest candidate. | It selects the latest valid boundary (`77ca0c5`). |
| Dead exports remained public. | Superseded helpers and modes were removed (`8a22f35`, `f22ee7d`). |
| Recursive directory creation accepted a regular file. | State/config path creation rejects non-directories (`86a55aa`, `7fbc702`). |

## Scope and limits

This document closes only the findings recorded in review V1. It does not
waive new regressions, replace `.spec/invariants.md`, or turn historical commit
IDs into compatibility obligations. Markdown remains authoritative and the
database remains disposable derived state.
