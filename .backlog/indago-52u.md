---
id: indago-52u
title: "JSON view: Document.t → Output.Json.t"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T21:27:22.815Z
created_by: backlog
updated_at: 2026-05-28T22:18:01.145Z
closed_at: 2026-05-28T22:18:01.145Z
close_reason: Done — lib/indago/json_view exists; indago parse FILE emits AST as
  JSON via this module.
dependencies:
  - issue_id: indago-52u
    depends_on_id: indago-afj
    type: parent-child
    created_at: 2026-05-27T21:27:31.480Z
    created_by: backlog
  - issue_id: indago-52u
    depends_on_id: indago-n9u
    type: blocks
    created_at: 2026-05-27T21:27:31.580Z
    created_by: backlog
---

# JSON view: Document.t → Output.Json.t

## description

Serializer mapping the parser's AST to a JSON-equivalent value, used by `indago parse FILE` and any future verb that emits AST data. Pure function, no I/O. Touches: lib/indago/json_view.{ml,mli}.

## design

Create lib/indago/json_view.{ml,mli} with: val of_document : Document.t -> Output.Json.t, val of_block : Ast.block -> Output.Json.t, val of_inline : Ast.inline -> Output.Json.t. Each variant maps to an Object with a `kind` discriminator string (e.g. "heading", "paragraph", "wikilink") plus its fields. Position fields serialize as { byte_start, byte_end }. Frontmatter (an Object value of Frontmatter.t) maps recursively to the corresponding JSON shapes. Optional fields appear as Null when absent. Diagnostics from Document.diagnostics are serialized into the document object as an array. The serializer is stable: identical input produces byte-identical output.

## acceptance criteria

Json_view.of_document maps a parsed Document.t to an Output.Json.t with every block and inline kind from inv-p4dl producing a distinct `kind` discriminator. Position byte ranges appear on every node. Frontmatter (Bool/Int/Float/String/Date/List/Object/Null) round-trips through the JSON value type. Diagnostics serialize as an array on the document. A test fixture parses a representative markdown document, runs json_view, and compares against a checked-in expected JSON snapshot. dune runtest passes.
