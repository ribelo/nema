---
id: indago-afj
title: Output and CLI ergonomics
status: open
priority: 3
issue_type: epic
created_at: 2026-05-27T14:01:52.461Z
created_by: backlog
updated_at: 2026-05-27T14:02:08.848Z
dependencies:
  - issue_id: indago-afj
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-27T14:02:08.848Z
    created_by: backlog
---

# Output and CLI ergonomics

## description

Cross-cutting CLI infrastructure: TTY-aware output (pretty colored on TTY, JSONL when piped — inv-o1px), --json/--pretty force flags (inv-o2qy), stderr policy (inv-o3rz, inv-o5tb), one-record-per-line JSONL (inv-o4sa), exit-code policy (inv-o6uc), argument parsing, OTel emission via eta_otel per AGENTS.md engineering rules, structured error reporting.

## design

Independent of the parser and indexer in principle, but in practice the tasks land alongside the verbs that need them. Tasks decompose during refinement: shared output module, JSONL serializer for each result type (Search hit, Graph row, Note record), pretty printer, CLI argument parser, exit-code mapping, eta_otel integration.

## acceptance criteria

Every CLI command emits TTY-aware output by default. --json and --pretty force the format. Errors land on stderr with structured fields. Exit codes are 0 / 64 / 70 per inv-o6uc. OTel traces and logs are emitted via eta_otel and visible to motel.
