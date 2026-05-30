---
id: indago-m89
title: "FP3: Add `note show <ref>` verb"
status: open
priority: 1
issue_type: task
created_at: 2026-05-29T11:15:28.242Z
created_by: backlog
updated_at: 2026-05-29T11:45:45.464Z
dependencies:
  - issue_id: indago-m89
    depends_on_id: indago-87q
    type: parent-child
    created_at: 2026-05-29T11:15:35.388Z
    created_by: backlog
---

# FP3: Add `note show <ref>` verb

## description

Agents need to read a note's frontmatter and body programmatically — for display, for piping into jq, and for inspecting state without re-parsing the file in their own code. They also need to address notes by stable identifier (filename stem) rather than always carrying the full path. This is the read primitive that complements FP1 (create) and FP2 (update).

## design

New cmdliner verb `indago note show <ref>` in bin/indago/main.ml. The `<ref>` argument resolves per inv-n7tu: existing path first, then filename stem matched under the active vault root. Implementation: resolve to a concrete path; read; parse frontmatter via Frontmatter.parse; emit per the existing Output.Mode TTY-aware policy (inv-o1px). On TTY (or with --pretty): pretty rendering with frontmatter as a labelled block followed by the body verbatim. When piped or with --json: a single JSONL record `{path, frontmatter, body}` per inv-naxy, where `body` is the raw markdown bytes after the frontmatter close marker (or all bytes when no frontmatter is present), and `frontmatter` is the parsed object via the existing Json_view conversion of Ast.yaml. Frontmatter parse errors exit 64 (Usage_error per inv-o6uc) with structured stderr. Missing or unreadable file, or ambiguous stem, exits 64. --json and --pretty force flags work as on other verbs (inv-o2qy).

## acceptance criteria

Reference resolution: `indago note show tasks/202401151234-fix.md` and `indago note show 202401151234-fix` both show the same file; ambiguous or zero-match stem exits 64. TTY mode prints frontmatter labelled and body verbatim. Pipe mode emits a single JSONL line `{path, frontmatter, body}`; `indago note show <ref> | jq -r .frontmatter.status` reads cleanly. The shape is the read-side counterpart of FP1's create JSON shape minus title plus path (per inv-naxy). Frontmatter parse errors exit 64 with structured stderr. --json and --pretty override TTY detection (inv-o2qy). Unit tests cover: TTY output, JSONL output, no-frontmatter file, parse-error file, stem resolution, ambiguous-stem error, missing-file error. dune build and dune runtest pass.
