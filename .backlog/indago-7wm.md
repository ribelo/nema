---
id: indago-7wm
title: "Parser T6: Callouts"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-27T13:55:00.717Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.155Z
closed_at: 2026-05-27T21:16:38.155Z
close_reason: Parser T6 done — Callouts.
dependencies:
  - issue_id: indago-7wm
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:32.133Z
    created_by: backlog
  - issue_id: indago-7wm
    depends_on_id: indago-b0y
    type: blocks
    created_at: 2026-05-27T13:57:07.095Z
    created_by: backlog
---

# Parser T6: Callouts

## description

Obsidian callouts are blockquotes whose first line matches > [!type], > [!type]+ (foldable open), or > [!type]- (foldable closed), optionally followed by an inline title and then nested content. Per the parser scope, callouts get their own AST constructor, distinct from plain blockquotes.

## design

Extend the blockquote parser: when finalizing a blockquote, inspect the first line. If it matches the regex pattern `\[!([a-zA-Z][a-zA-Z0-9-]*)\]([+-]?)\s*(.*)`, emit a Callout block instead of a Blockquote. Callout fields: kind (lowercased string), state (Default | Open | Closed), title (inline list, parsed via T4+T5), children (block list, parsed recursively — nested callouts allowed). A blockquote whose first line does not match the callout pattern remains a Blockquote with no behavior change.

## acceptance criteria

Ast has a Callout constructor with the four fields above. Nested callouts parse correctly (callouts can contain callouts). Inline content inside callout title and body uses the same machinery as elsewhere — wikilinks, tags, emphasis, etc all work inside callouts. A regular blockquote with no [!type] prefix stays a Blockquote. Foldable + and - are distinguished from no-fold default. Fixtures in lib/indago/test/fixtures/callouts/ cover bare callouts, titled callouts, foldable callouts, nested callouts, and a regular blockquote (negative case). dune runtest passes.
