---
id: indago-vd1
title: "Vault discovery and selection primitives"
status: open
priority: 1
issue_type: task
created_at: 2026-05-27T23:51:00.000Z
created_by: codex
dependencies:
  - issue_id: indago-vd1
    depends_on_id: indago-xuc
    type: parent-child
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
---

# Vault discovery and selection primitives

## description

Implement vault root discovery and command selection modes: walk up from cwd to the nearest .indago/ marker, support repo-root .indago/config.toml with vault_root, and expose explicit --vault plus --global selection support for CLI verbs.

## acceptance criteria

Vault.discover_root resolves local markers and repo-root vault_root. Vault.resolve supports auto, explicit, and global selections. Focused Alcotest coverage proves discovery from repo root and nested vault paths.
