---
kind: requirement
tags: [links, resolution, graph, obsidian]
---
# Link resolution

## Intent
Nema assigns Obsidian link syntax the same meaning Obsidian assigns it in the
same Vault. This includes ordinary basename links as well as path-shaped links,
embeds, headings, and block fragments, so Obsidian and Nema derive the same
graph from the same files.

## Requirements
- When resolving an Obsidian link or embed, the system shall select the same Vault target that Obsidian selects from the same Vault state. ^link-rnce
- When a link target carries a `#heading` fragment, the system shall resolve it to the first section whose heading text matches within the resolved document. ^link-9a6e
- When a link target carries a `#^id` fragment, the system shall resolve it to the block carrying that id within the resolved document. ^link-7z1t
- The system shall record an Obsidian wikilink, and a Markdown link whose destination names Markdown note content, as a reference resolving to the target Document, Section, or block. ^link-hi5k
- The system shall not resolve external URLs or non-Markdown assets to Document references. ^link-0dy5
