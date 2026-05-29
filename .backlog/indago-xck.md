---
id: indago-xck
title: "Parser T3: CommonMark block parser"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T13:54:13.958Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.154Z
closed_at: 2026-05-27T21:16:38.154Z
close_reason: Parser T3 done — CommonMark block parser in lib/indago/parser.
dependencies:
  - issue_id: indago-xck
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:32.032Z
    created_by: backlog
  - issue_id: indago-xck
    depends_on_id: indago-26m
    type: blocks
    created_at: 2026-05-27T13:57:06.390Z
    created_by: backlog
---

# Parser T3: CommonMark block parser

## description

Parse the structural skeleton of a markdown file: paragraphs, ATX and setext headings, fenced code blocks (info string preserved), indented code blocks, ordered and unordered lists with nesting, blockquotes, horizontal rules, raw HTML blocks (opaque). Inline content stays as raw text spans for now; T4 fills in inline parsing.

## design

Implement the block-level state machine in lib/indago/parser.ml. Each block produces an Ast.block with byte-accurate Position. Lists track loose/tight and nesting depth via list_item nodes. Fenced code captures the info string verbatim. Indented code blocks use the 4-space rule. Raw HTML blocks per CommonMark §4.6 (seven cases of opening matchers, captured opaquely until terminator). Frontmatter (T2) is stripped first if present, then block parsing runs on the remainder. Parser.parse returns Ok Document with the parsed block list and optional frontmatter. Inline children of every block are stored as a single Text constructor spanning the inline source range; T4 will replace this with real inline parsing.

## acceptance criteria

Parser.parse correctly produces Heading, Paragraph, CodeFence, IndentedCode, List, ListItem, Blockquote, Hr, HtmlBlock for fixtures in lib/indago/test/fixtures/blocks/. Fenced code info string is captured. List nesting and ordered/unordered distinction are correct. Frontmatter (when present) populates Document.frontmatter and is not duplicated in the block list. Block byte positions point to the original source bytes. Inline content within blocks is a single Text span (T4 will refine). dune runtest passes.
