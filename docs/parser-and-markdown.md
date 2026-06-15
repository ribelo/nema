---
kind: doc
title: Parser and Markdown support
tags: [docs, parser, markdown, obsidian]
---

# Parser and Markdown support

Nema parses Markdown into a typed AST for indexing and querying. It is not a
renderer.

The target is CommonMark plus the Obsidian features Nema needs for linked-note
workflows. Obsidian documents its Markdown stack as CommonMark, GitHub Flavored
Markdown, LaTeX, and supported Obsidian extensions such as wikilinks, embeds,
block references, footnotes, comments, highlights, tasks, and callouts.

## Supported areas

| Area | Notes |
| --- | --- |
| Frontmatter | YAML subset: scalars, ISO dates, lists, nested objects. |
| Wikilinks | `[[target]]`, `[[target#heading]]`, `[[target#^block]]`, aliases. |
| Embeds | `![[target]]` with the same target grammar as wikilinks. |
| Tags | Inline tags and frontmatter tags become `Tag` rows. |
| Blocks | Headings, paragraphs, lists, block quotes, callouts, code, math, HTML. |
| References | Markdown links, images, and reference definitions. |
| Footnotes | Footnote references and definitions. |

## Parser invariants

- `Parser.parse` is pure.
- AST positions use byte offsets in the original UTF-8 source.
- Unsupported YAML features fail at the boundary.
- Parse, emit, parse should be stable for emitted Markdown.
- HTML, math, Mermaid, and Excalidraw content stay opaque where the AST says
  they are opaque.

## Obsidian-specific behavior

Use wikilinks for note relationships:

```md
See [[architecture]] and [[cli-reference|CLI reference]].
```

Use embeds for transclusion relationships:

```md
![[architecture#Data flow]]
```

Use block IDs when links must target a specific block:

```md
This paragraph has a stable block id. ^parser-block-id
```

## Known limits

The current contract lives in `../.spec/invariants.md`. If implementation and
invariants disagree, fix one of them in the same change.

Important current limits:

- Pipe tables are ordinary paragraph text in v1.
- Frontmatter is a deliberate subset, not a complete YAML implementation.
- Parser correctness is measured against maintained tests, fixtures, and the
  invariants, not generated red tests alone.

## Verification commands

```sh
nix develop -c dune exec bin/nema/main.exe -- parse --pretty docs/parser-and-markdown.md
nix develop -c dune runtest --force
```

## Why this way

Nema needs a richer AST than a renderer because indexing depends on semantic
edges: links, embeds, tags, headings, block IDs, fields, and sections. A lossy
Markdown-to-HTML pipeline would throw away data the graph needs.
