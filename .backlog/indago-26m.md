---
id: indago-26m
title: "Parser T1: AST types, Position, parser module scaffold"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T13:53:35.253Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.154Z
closed_at: 2026-05-27T21:16:38.154Z
close_reason: Parser T1 done — AST, Position, Document, Parse_error, Parser
  scaffold all in lib/indago/.
dependencies:
  - issue_id: indago-26m
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:31.832Z
    created_by: backlog
---

# Parser T1: AST types, Position, parser module scaffold

## description

Foundational types and module scaffold for the parser. No parsing logic yet — every other parser task consumes these types, so this lands first. Targets inv-p1ay (pure result API) and inv-p7go (byte positions). Touches: lib/indago/.

## design

Create lib/indago/{position,ast,document,parse_error,parser}.{ml,mli}. Position holds byte_start/byte_end (UTF-8 byte offsets per inv-p7go). Ast defines the full sum types for blocks (heading, paragraph, code_fence, indented_code, list, list_item, blockquote, callout, math_block, footnote_def, hr, html_block, table) and inlines (text, emphasis, strong, code_span, link, image, autolink, wikilink, embed, tag, block_ref, math_inline, footnote_ref, dataview_field, highlight, hard_break, soft_break) per inv-p4dl. Document combines optional frontmatter, the block list, and parse diagnostics. Parse_error is a structured error type with byte-range and a kind variant. Parser.parse signature: val parse : string -> (Document.t, Parse_error.t) result (returns Error stub for now). lib/indago/indago.{ml,mli} re-exports the public surface. lib/indago/dune lists every new module.

## acceptance criteria

Five new module pairs (Position, Ast, Document, Parse_error, Parser) exist as .ml/.mli in lib/indago/. Public sum-type constructors cover every block and inline kind enumerated in inv-p4dl. Parser.parse type signature matches inv-p1ay exactly. lib/indago/indago.mli re-exports Document, Parser, and Parse_error. dune build succeeds. A placeholder Alcotest test asserts that Parser.parse "" returns the expected stub-error variant; dune runtest passes.
