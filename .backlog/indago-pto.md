---
id: indago-pto
title: "FP2: Add `note update <ref>` verb (frontmatter and json modes)"
status: open
priority: 1
issue_type: task
created_at: 2026-05-29T11:15:28.443Z
created_by: backlog
updated_at: 2026-05-29T11:45:45.464Z
dependencies:
  - issue_id: indago-pto
    depends_on_id: indago-87q
    type: parent-child
    created_at: 2026-05-29T11:15:35.287Z
    created_by: backlog
---

# FP2: Add `note update <ref>` verb (frontmatter and json modes)

## description

Once notes exist, agents need to mutate frontmatter (status=open → status=in_progress, append a wikilink to blocks) and optionally replace body without rewriting the whole file by hand. Re-emitting the entire file is destructive: it loses formatting in the body, risks lossy YAML round-trips, and fights with git diffs. Agents also need to address notes by stable identifier (filename stem) rather than always carrying the full path.

## design

New cmdliner verb `indago note update <ref> [...]` in bin/indago/main.ml. The `<ref>` argument resolves per inv-n7tu: existing path first, then filename stem matched under the active vault root. Two mutually exclusive input modes per invocation (inv-n9wx): flag mode (repeatable `--frontmatter KEY=VALUE` with FP1 value-parsing rules) and JSON mode (`--json <JSON>` or `--json -`, shape `{frontmatter?: object, body?: string}` — no `title` field; retitling is out of scope for v1). Implementation: read the resolved file; locate frontmatter block (--- … ---) at file start via Frontmatter.parse; merge the supplied frontmatter keys (last-write-wins on duplicates); if `--json` supplied a `body`, replace the post-frontmatter content entirely, otherwise leave body bytes untouched. Re-emit the frontmatter block in canonical form. Concatenate `<new-frontmatter>\n<body>` and write back atomically (PATH.tmp + rename). Print the absolute path on stdout. At least one of `--frontmatter` or `--json` is required (per inv-n9wx).

## acceptance criteria

Reference resolution: `indago note update tasks/202401151234-fix.md --frontmatter status=in_progress` and `indago note update 202401151234-fix --frontmatter status=in_progress` both update the same file; ambiguous or zero-match stem exits 64. Single-field flag-mode update changes only the named field; other frontmatter and body bytes are byte-identical before and after. JSON-mode frontmatter-only update behaves identically to flag mode. JSON-mode with `body` field replaces the post-frontmatter content verbatim. Multiple `--frontmatter` flags in one invocation all apply. A file with no existing frontmatter gets one prepended. Bare `note update <ref>` with neither `--frontmatter` nor `--json` exits 64. The rewrite is atomic — interrupting mid-write leaves either the original or the new file, never a half-written one. Unit tests cover: stem resolution, single/multi field update, body replacement via JSON, no-existing-frontmatter, ambiguous-stem error, missing-input-mode error. dune build and dune runtest pass.
