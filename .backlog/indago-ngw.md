---
id: indago-ngw
title: "Parser T7: Math, footnotes, Dataview inline fields, highlights"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-27T13:55:16.340Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.155Z
closed_at: 2026-05-27T21:16:38.155Z
close_reason: Parser T7 done — math, footnotes, Dataview inline fields, highlights.
dependencies:
  - issue_id: indago-ngw
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:32.233Z
    created_by: backlog
  - issue_id: indago-ngw
    depends_on_id: indago-b0y
    type: blocks
    created_at: 2026-05-27T13:57:06.592Z
    created_by: backlog
---

# Parser T7: Math, footnotes, Dataview inline fields, highlights

## description

Five remaining extensions: inline math $...$, block math $$...$$, footnote refs [^id], footnote definitions [^id]: ..., Dataview inline fields key:: value (bare, [bracketed], and (parened)), and Obsidian highlights ==text==. Math contents stay opaque per inv-p5em.

## design

Extend block parser: $$ on its own line opens a math block; capture content opaquely until closing $$; emit MathBlock with the body string. Lines matching `[^id]:` followed by indented continuations form a FootnoteDef block (children are inline-parsed). Extend inline parser: $...$ produces MathInline (opaque body, must not span newlines, must not be inside a code span); [^id] produces FootnoteRef; ==text== produces Highlight whose content is recursively inline-parsed; text matching `(?:^|\s)([a-zA-Z][a-zA-Z0-9_-]*)::\s*(.+)$` (with brackets/parens variants) produces a DataviewField inline alongside surrounding prose. Dataview parsing must not trigger on URLs, time strings, or :: inside code spans.

## acceptance criteria

AST has constructors MathBlock { body : string }, MathInline { body : string }, FootnoteDef { id : string; children : block list }, FootnoteRef { id : string }, DataviewField { key : string; value : string; brackets : Bare | Square | Round }, Highlight { children : inline list }. All seven syntaxes parse correctly from fixtures in lib/indago/test/fixtures/extensions/. Math bodies are opaque (no inner parsing). Dataview parsing does not falsely trigger on `https://` or `12:34::5` or :: inside code spans. Footnote refs without matching definitions parse but Document.diagnostics contains a warning. dune runtest passes.
