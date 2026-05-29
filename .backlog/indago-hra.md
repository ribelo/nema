---
id: indago-hra
title: "Parser T8: Round-trip emitter and property tests"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-27T13:55:54.239Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.155Z
closed_at: 2026-05-27T21:16:38.155Z
close_reason: Parser T8 done — Emitter and round-trip property tests in lib/indago/emitter.
dependencies:
  - issue_id: indago-hra
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:32.434Z
    created_by: backlog
  - issue_id: indago-hra
    depends_on_id: indago-coe
    type: blocks
    created_at: 2026-05-27T13:57:06.692Z
    created_by: backlog
  - issue_id: indago-hra
    depends_on_id: indago-7wm
    type: blocks
    created_at: 2026-05-27T13:57:06.893Z
    created_by: backlog
  - issue_id: indago-hra
    depends_on_id: indago-eif
    type: blocks
    created_at: 2026-05-27T13:57:06.995Z
    created_by: backlog
  - issue_id: indago-hra
    depends_on_id: indago-ngw
    type: blocks
    created_at: 2026-05-27T13:57:07.195Z
    created_by: backlog
---

# Parser T8: Round-trip emitter and property tests

## description

Add an emitter Document.t -> string that produces markdown text from an AST, and a property test confirming parse |> emit |> parse is stable on the entire fixture corpus. This is what makes inv-p2bh enforceable rather than aspirational.

## design

Add lib/indago/emitter.{ml,mli} with val emit : Document.t -> string. The emitter need not produce the exact same bytes as the source — whitespace normalization is allowed — but must produce text that re-parses to an equivalent AST. Add Ast.equal : Ast.block list -> Ast.block list -> bool that ignores Position fields but compares all other structure (including Document.frontmatter and per-block block_id). Add an Alcotest test that walks lib/indago/test/fixtures/ recursively, parses each .md file, emits, re-parses, and asserts Ast.equal between the two parses. On failure, the test prints the fixture path and the structural diff so failures point at the offending file.

## acceptance criteria

Emitter.emit is implemented and exposed from lib/indago/indago.mli. Ast.equal exists and ignores byte positions while comparing all other fields. The round-trip test walks every fixture under lib/indago/test/fixtures/ (blocks, inlines, obsidian-inlines, callouts, extensions, frontmatter) and asserts parse → emit → parse stability. The test currently passes for every fixture committed in T1–T7. dune runtest passes.
