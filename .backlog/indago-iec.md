---
id: indago-iec
title: "FP1: Note new with --frontmatter and --json input modes"
status: open
priority: 1
issue_type: task
created_at: 2026-05-29T11:15:28.342Z
created_by: backlog
updated_at: 2026-05-29T11:45:45.464Z
dependencies:
  - issue_id: indago-iec
    depends_on_id: indago-87q
    type: parent-child
    created_at: 2026-05-29T11:15:35.187Z
    created_by: backlog
---

# FP1: Note new with --frontmatter and --json input modes

## description

Today `indago note new TITLE` produces a Zettelkasten file with auto-generated id/created/aliases and the H1, but accepts no extra frontmatter and no JSON-shaped input. Convention-driven workflows (task, adr, decision, plan, status) need to set fields like type, status, priority, parent, blocks at creation. AI agents prefer constructing one self-contained JSON record over flag-building. Without these, agents are forced to create-then-update or hand-edit YAML — lossy and error-prone.

## design

Two mutually exclusive input modes per invocation (inv-n8vw): flag mode (positional TITLE + repeatable `--frontmatter KEY=VALUE`) and JSON mode (`--json <JSON>` or `--json -` to read from stdin). The JSON shape is `{title: string, frontmatter?: object, body?: string}`. Title required in JSON mode (drives filename slug + H1 + aliases). Frontmatter merged with auto-generated id/created/aliases; user-supplied keys override on collision. Body optional; when present replaces the default H1+template body verbatim. Flag-mode value parsing rules (deliberately type-agnostic): bare value emits as `key: value` so YAML reader decides type at next parse (`priority=1` round-trips as int, `status=open` as string); unquoted comma emits as YAML flow list; `[[…]]` is wrapped in double quotes when emitted to keep YAML reader from interpreting it as a nested empty list. Repeated keys: last write wins. The Zettelkasten naming + `-N` collision suffix per inv-n1go applies regardless of input mode. No type coercion, no schema validation, no allowlist.

## acceptance criteria

Flag mode: `indago note new "Fix parser" --frontmatter type=task --frontmatter status=open --frontmatter priority=1` creates a file whose frontmatter contains type, status, priority alongside the auto-generated id, created, aliases. JSON mode: `indago note new --json '{"title":"Fix parser","frontmatter":{"type":"task","status":"open","priority":1},"body":"## Description\n…"}'` produces an equivalent file with the supplied body replacing the default. `--json -` reads the JSON object from stdin. Flag mode and JSON mode are mutually exclusive in one invocation. `--frontmatter "tags=a,b,c"` produces a YAML list. `--frontmatter 'parent=[[202401150001]]'` emits a quoted-string YAML value. User-supplied keys override auto-generated keys on collision. Filename uniqueness honored per inv-n1go. Unit tests in lib/indago/test/test_indago.ml cover flag-mode bare scalar, list, wikilink, override; JSON-mode title-only, frontmatter-merge, body-replace, stdin form. dune build and dune runtest pass.
