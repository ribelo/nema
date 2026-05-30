---
id: indago-87q
title: "Note primitives: arbitrary frontmatter on creation, update, show"
status: open
priority: 1
issue_type: epic
created_at: 2026-05-29T11:14:53.607Z
created_by: backlog
updated_at: 2026-05-29T11:15:28.141Z
dependencies:
  - issue_id: indago-87q
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-29T11:15:28.141Z
    created_by: backlog
---

# Note primitives: arbitrary frontmatter on creation, update, show

## description

Indago is being repositioned from a generic Obsidian-search tool into a convention-driven tool for project-state management (tasks, ADRs, decisions, plans, status entries — eventually replacing the standalone backlog tool). Indago itself stays type-agnostic; conventions are codified in a separate skill (deferred to a future epic). This epic adds the minimal CLI primitives that let an external skill or AI agent manipulate note frontmatter via shell commands instead of editing markdown files directly. Without these primitives, agents must hand-construct YAML and overwrite whole files to change a single field — error-prone and lossy. With them, the CLI can express the create/read/update half of the agent loop.

## design

Three new or extended cmdliner verbs on top of existing infrastructure (Frontmatter parser, Note module, Output module). Indago does not validate frontmatter keys or values; the skill (out of scope) defines what type=task means. Out of scope for this epic: filtering/listing/ready/dep verbs (depend on querying research), the indago-vault skill itself, verb-naming cleanup of search/vsearch/query (separate cleanup), and any audit-finding fixes from the recent invariant audit.

## acceptance criteria

An AI agent can run `indago note new "Fix parser" --frontmatter type=task --frontmatter status=open --frontmatter priority=1` and create a Zettelkasten note carrying all six frontmatter fields (auto-generated id/created/aliases plus the three supplied). The agent can later run `indago note update PATH --frontmatter status=in_progress` and the file's status field flips with the body and other frontmatter fields byte-preserved. The agent can run `indago note show PATH --json` and receive a single JSONL record `{path, frontmatter, body}` it can pipe through jq. Indago has no hardcoded knowledge of any document type. dune build and dune runtest pass.
