---
kind: requirement
tags: [notes, authoring, write, obsidian]
---
# Note authoring

## Intent
Adding and editing Vault files through the service is a product goal, but its
behavior is not yet designed and is outside the current query-only scope. Any
future write capability must preserve the rule that every file Nema writes is
directly usable by Obsidian.

## Requirements
- Every Markdown file created or updated by the system shall use only Obsidian-compatible Markdown syntax and shall remain directly usable by Obsidian. ^note-3uli
- When resolving `REF` for `note show`, the system shall use Obsidian basename or Vault-relative-path resolution and shall reject absolute filesystem paths without using the client current working directory. ^note-0ued
- `POST /note/show` shall accept `{ "ref": STRING }` and shall return `{ "path": STRING, "frontmatter": VALUE, "body": STRING }`. ^note-http
- The `path` returned by `note show` shall be the normalized Vault-relative path and shall never expose the absolute server filesystem path. ^note-path
- The `frontmatter` returned by `note show` shall preserve the parsed value without schema coercion, and `body` shall be the exact source after the frontmatter block. ^note-body

## Open questions
- The service operations for adding and editing Vault files.
- Placement, filenames, caller-provided content, and generated frontmatter.
- Idempotency, concurrent edits, indexing after writes, and deletion.
