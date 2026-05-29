---
id: indago-nn1
title: "CLI verb: indago note new"
status: open
priority: 1
issue_type: task
created_at: 2026-05-27T23:51:00.000Z
created_by: codex
dependencies:
  - issue_id: indago-nn1
    depends_on_id: indago-7ou
    type: parent-child
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
  - issue_id: indago-nn1
    depends_on_id: indago-vd1
    type: blocks
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
  - issue_id: indago-nn1
    depends_on_id: indago-cf1
    type: blocks
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
---

# CLI verb: indago note new

## description

Implement indago note new TITLE using the vault/config primitives. Create a Zettelkasten filename, canonical frontmatter, an H1 matching the title, optional template body substitution, collision-safe writes, stdout path reporting, and --edit.

## acceptance criteria

The command supports --vault, --global, --template, and --edit. It never overwrites an existing note, prints the absolute path on success, exits 0, and reports failures with structured stderr. Unit tests and CLI smoke tests cover default creation, templates, collisions, auto discovery, global vault, and editor invocation.
