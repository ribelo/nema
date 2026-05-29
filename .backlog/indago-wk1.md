---
id: indago-wk1
title: "Vault file-scope walker"
status: open
priority: 1
issue_type: task
created_at: 2026-05-27T23:51:00.000Z
created_by: codex
dependencies:
  - issue_id: indago-wk1
    depends_on_id: indago-xuc
    type: parent-child
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
  - issue_id: indago-wk1
    depends_on_id: indago-cf1
    type: blocks
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
---

# Vault file-scope walker

## description

Walk markdown files under the active vault root while honoring the file-scope invariants: include .md and .markdown, exclude Indago/Obsidian/git/node_modules/hidden dirs, skip symlinks, oversized files, and non-UTF-8 files with structured warnings.

## acceptance criteria

Vault.walk_files returns only in-scope markdown files in stable order and emits structured warnings for skipped symlinks, oversized files, unreadable files, and non-UTF-8 files. Tests cover scope filtering.
