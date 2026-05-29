---
id: indago-7ou
title: "Note creation: indago note new + templates"
status: closed
priority: 3
issue_type: epic
created_at: 2026-05-27T14:01:52.561Z
created_by: backlog
updated_at: 2026-05-28T22:18:01.145Z
closed_at: 2026-05-28T22:18:01.145Z
close_reason: Epic complete — indago note new wires Note.create with
  Zettelkasten filenames (YYYYMMDDHHMM-slug.md), auto-aliases + H1
  (inv-n1go–inv-n3iq), template loading from <vault>/.indago/templates/ and
  $XDG_CONFIG_HOME/indago/templates/ with
  {{title}}/{{date:FMT}}/{{time:FMT}}/{{uuid}} placeholders (inv-n4jr/inv-n5ks),
  stdout = absolute path, --edit opens $EDITOR (inv-n6lt), filename collision
  auto-disambiguation.
dependencies:
  - issue_id: indago-7ou
    depends_on_id: indago-xuc
    type: blocks
    created_at: 2026-05-27T14:02:08.447Z
    created_by: backlog
  - issue_id: indago-7ou
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-27T14:02:08.748Z
    created_by: backlog
---

# Note creation: indago note new + templates

## description

Implement indago note new TITLE: create a Zettelkasten-prefixed file with frontmatter id, created, aliases, and an H1 matching the title (inv-n1go through inv-n3iq). Support templates from <vault>/.indago/templates/ and $XDG_CONFIG_HOME/indago/templates/ with a fixed placeholder set (inv-n4jr, inv-n5ks). Default behavior prints the new file's absolute path; --edit opens $EDITOR (inv-n6lt).

## design

Depends on the vault/config epic for vault discovery and template directory location. Depends on parser only for emitting valid markdown (no AST manipulation needed at this stage). No Eta surface required. Tasks decompose during refinement: filename + slug generator, frontmatter writer, template loader and placeholder substitution, --edit handler, filename collision handler.

## acceptance criteria

indago note new "My Title" creates YYYYMMDDHHMM-my-title.md in the configured default folder with the canonical frontmatter (id, created, aliases) and # My Title H1. Templates in .indago/templates/ are loaded by --template NAME and substitute {{title}}, {{date:FMT}}, {{time:FMT}}, {{uuid}}. Stdout is the absolute path; --edit also opens $EDITOR. Filename collisions auto-disambiguate by appending -2, -3, …; never overwrite.
