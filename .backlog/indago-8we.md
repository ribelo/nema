---
id: indago-8we
title: Markdown parser (lib/indago)
status: closed
priority: 1
issue_type: epic
created_at: 2026-05-27T13:44:05.821Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.155Z
closed_at: 2026-05-27T21:16:38.155Z
close_reason: Parser sub-epic complete — full AST, frontmatter, CommonMark
  blocks/inlines, Obsidian extensions, callouts,
  math/footnotes/Dataview/highlights, emitter, round-trip property tests. Build
  green; dune runtest passes.
dependencies:
  - issue_id: indago-8we
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-27T13:44:47.525Z
    created_by: backlog
---

# Markdown parser (lib/indago)

## description

Indago's markdown parser is the foundation everything else depends on. It must parse Obsidian-flavored markdown faithfully enough that round-trip parse → emit → parse is stable, with byte-accurate positions and a full inline AST. Pure OCaml, no Eta surface, no external parser libraries — we own this code. Scope per inv-p4dl: CommonMark inline plus Obsidian core (wikilinks, frontmatter, tags, block IDs, callouts, embeds), Dataview inline fields, math, footnotes, Mermaid (opaque), Excalidraw detection. Pure result type per inv-p1ay; Effect.t is reserved for I/O.

## design

Single-pass recursive-descent parser per inv-p3ck. Public entry: Parser.parse : string -> (Document.t, Parse_error.t) result. Internal organization: Position (byte ranges), Ast (sum types for blocks and inlines), Frontmatter (YAML subset → JSON), Parser (the parser itself), Emitter (round-trip emit), Document (top-level type combining frontmatter + AST + diagnostics). Math/Mermaid/Excalidraw bodies stored as opaque strings on their containing block (inv-p5em). Frontmatter stored as a JSON-equivalent value supporting nested objects, lists, and ISO dates (inv-p6fn). Decomposed into seven sequential-with-some-parallelism tasks: types first, frontmatter independent, then CommonMark blocks, CommonMark inlines, Obsidian inlines, callouts and other extensions, finally emitter and round-trip property tests.

## acceptance criteria

Parser.parse is the library's public entry point. The parser handles every fixture in lib/indago/test/fixtures/ correctly. Round-trip property holds on every fixture: parse |> emit |> parse produces an AST equal to the first parse. Byte positions in every AST node refer correctly to the original UTF-8 source. Frontmatter, all CommonMark blocks/inlines, Obsidian wikilinks/embeds/tags/block refs/callouts, math, footnotes, and Dataview inline fields are all present in the AST as distinct constructors. dune runtest passes.
