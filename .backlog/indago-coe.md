---
id: indago-coe
title: "Parser T5: Obsidian inline syntax (wikilinks, embeds, tags, block refs)"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T13:54:49.205Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.155Z
closed_at: 2026-05-27T21:16:38.155Z
close_reason: Parser T5 done — Obsidian inline syntax (wikilinks, embeds, tags, block refs).
dependencies:
  - issue_id: indago-coe
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:31.932Z
    created_by: backlog
  - issue_id: indago-coe
    depends_on_id: indago-b0y
    type: blocks
    created_at: 2026-05-27T13:57:06.290Z
    created_by: backlog
---

# Parser T5: Obsidian inline syntax (wikilinks, embeds, tags, block refs)

## description

Add Obsidian's inline extensions: [[wikilink]], [[wikilink|alias]], [[note#heading]], [[note#^block]], ![[embed]], #tag, and ^block-id at block end. These hook into the inline parser added in T4 and have specific precedence rules versus CommonMark constructs.

## design

Extend the inline parser. [[ starts a wikilink: capture target up to optional |alias and/or #anchor; distinguish heading vs block by leading ^ in the anchor — produces Wikilink { target; alias; anchor : Heading of string | Block of string | None }. ![[ produces an Embed instead of a Wikilink. # followed by tag-allowed chars (alphanumeric, -, _, /) produces a Tag, but only when the # is at start-of-line, after whitespace, or after a punctuation boundary — never inside a word or URL fragment. Inside code spans and code blocks, none of these recognize: wikilinks, embeds, and tags must be parsed as plain Text there. ^id at the end of a block (last non-whitespace inline run on the last line) becomes the containing block's block_id field and is removed from inline children.

## acceptance criteria

AST distinguishes Wikilink, Embed, Tag, and a block-bound block_id (on Ast.block) as separate constructors. Wikilink fields: target string, alias string option, anchor Heading|Block|None. Tag fields: full path (e.g. "project/work") and parent path. Tags inside code spans and inside code blocks are NOT parsed as tags. Wikilinks inside code spans are NOT parsed as wikilinks. Block IDs are stripped from inline children and attached to the block. Fixtures in lib/indago/test/fixtures/obsidian-inlines/ cover plain wikilinks, aliased wikilinks, heading anchors, block anchors, embeds, simple tags, nested tags, tag-like text inside URLs, and block IDs at end of paragraphs/list items. dune runtest passes.
