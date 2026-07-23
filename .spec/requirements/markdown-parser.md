---
kind: requirement
tags: [parser, markdown, ast]
---
# Markdown parser

## Intent
The parser turns Markdown source bytes into a full inline AST. It is a pure,
single-pass function with no I/O. It assigns structure to a deliberately scoped
subset: CommonMark inline plus Obsidian core (wikilinks, frontmatter, tags,
block IDs, callouts, embeds), math, Mermaid, and footnotes. Plugin-specific
syntax remains
present as opaque text. Fidelity is measured by round-trip stability.
Nema may derive capabilities beyond Obsidian from this syntax, but it never
defines a Nema-specific Markdown dialect.

## Requirements
- Parsing shall be a pure function from source bytes to a document or a parse error, performing no I/O. ^prsr-6r1d
- The parser shall not define or interpret any Nema-specific extension to Obsidian-compatible Markdown syntax. ^prsr-xo4o
- When valid Obsidian-compatible Markdown is outside Nema's semantic subset, the parser shall preserve it as opaque source-backed content rather than reject the Document. ^prsr-ftia
- The parser shall not assign plugin-specific semantics to Dataview, Excalidraw, or other community-plugin syntax in V1. ^prsr-qmjt
- The parser shall produce an inline AST faithful enough that parse then emit then parse is stable on the parser's own emitted output. ^prsr-ba1k
- The parser shall parse in a single pass that integrates tokenization, block parsing, and inline parsing. ^prsr-iprz
- The parser shall attach a byte-range source position to every AST node, expressed as byte offsets in the UTF-8 source. ^prsr-3jwa
- The parser shall interpret wikilinks only as the Obsidian-core subset `[[target#heading|alias]]` and `[[target#^block|alias]]`, and embeds with the same grammar, leaving unsupported special characters as literal text. ^prsr-9xxs
- The parser shall store math and Mermaid contents as opaque strings without interpreting them. ^prsr-av37
- The canonical parser shall produce the public AST directly and shall preserve tables, strikethrough, every task marker state, and unresolved Markdown-link destinations without an intermediate AST, semantic downgrade, or fabricated empty destination. ^prsr-rich
- A Markdown link or image target shall be exactly a direct destination, a resolved labeled reference, an unresolved labeled reference, or an unresolved inline target; a title shall exist only with a resolved destination. ^prsr-ltgt
- A link-reference definition AST node shall be either a complete label/destination definition with an optional title or an explicitly malformed definition, never an arbitrary combination of optional fields. ^prsr-ldef
- If frontmatter uses an unsupported YAML feature such as anchors, aliases, tags, or block scalars, then the parser shall return a parse error identifying the line. ^prsr-qatc
- The parser shall accept a frontmatter YAML subset of scalars, ISO dates, lists, and nested objects that round-trips through JSON. ^prsr-oh54
- Frontmatter flow commas, mapping colons, comments, quotes, and collection balance shall be classified by one structural scan so the same bytes cannot receive conflicting quote or nesting interpretations. ^prsr-yscn
- Quoted frontmatter mapping keys in block mappings, flow objects, and list-item mappings shall use the same validated YAML escape decoding as quoted scalar values; invalid escapes shall fail parsing rather than enter the property model with altered spelling. ^prsr-ykey
- Frontmatter block mappings, flow mappings, nested mappings, and list-item mappings shall reject duplicate keys after quoted-key decoding rather than retain multiple values for one property name. ^prsr-ydup
