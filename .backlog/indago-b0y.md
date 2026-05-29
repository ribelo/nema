---
id: indago-b0y
title: "Parser T4: CommonMark inline parser"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T13:54:27.550Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.154Z
closed_at: 2026-05-27T21:16:38.154Z
close_reason: Parser T4 done — CommonMark inline parser in lib/indago/parser.
dependencies:
  - issue_id: indago-b0y
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:32.334Z
    created_by: backlog
  - issue_id: indago-b0y
    depends_on_id: indago-xck
    type: blocks
    created_at: 2026-05-27T13:57:06.491Z
    created_by: backlog
---

# Parser T4: CommonMark inline parser

## description

Replace the placeholder Text spans inside every block with real inline parsing: emphasis, strong, code spans, autolinks, markdown links, images, hard breaks, soft breaks, raw inline HTML (opaque), entity references. Plain unmarked text stays as Text.

## design

Add an inline-pass routine invoked by the block parser when finalizing each block's inline children. Recursive: emphasis can wrap code spans, links can wrap emphasis, etc. Follow CommonMark §6 precedence and the delimiter-stack algorithm for emphasis. Code spans are non-recursive and use backtick-run matching. Markdown links: [text](dest "title") inline form and [text][label] reference form, with [label]: dest "title" definitions extracted from the document at block-parse time. Images mirror links with leading !. Hard break = trailing two spaces or backslash before newline; otherwise a newline inside a paragraph is a soft break. Raw inline HTML matched per CommonMark §6.6 (opaque). Entity refs decoded on emit only; in the AST they remain as Text bytes.

## acceptance criteria

Inline content of paragraphs, headings, list items, blockquote children resolves into the correct AST inline constructors (Emphasis, Strong, CodeSpan, Link, Image, Autolink, HardBreak, SoftBreak, HtmlInline, Text). Nested combinations (emphasis inside link, code span inside heading, image inside paragraph) parse correctly. Reference-style links resolve against [label]: definitions collected from the document. Inline byte positions are accurate. Fixtures in lib/indago/test/fixtures/inlines/ exercise every constructor. dune runtest passes.
