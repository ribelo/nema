# Indexing an Obsidian vault

Nema indexes an existing Obsidian vault read-only and gives it search + graph
queries on top of the raw files. It parses Obsidian-core markdown; it does not
edit notes except via explicit `note new`/`note update`.

See [configuration.md](configuration.md) for kinds and rebuild rules. This file
covers the Obsidian-specific setup and what Nema extracts.

## Config

Obsidian notes usually have no `kind` frontmatter, so classify them kindlessly
and treat the vault root as the source:

```toml
default_vault = "vault"

[vaults.vault]
path = "."

[note]
kindless_kind = "note"

[note.kinds.note]
folder = "."
extra_fields = true        # Obsidian/Dataview frontmatter varies per note
```

The walk already skips `.obsidian/`. Run `nema rebuild` after adding this
config; use `nema sync` after later note edits.

## What Nema parses

- **Wikilinks & embeds**: `[[target#heading|alias]]`, `[[target#^block|alias]]`,
  `![[embed]]`. Targets resolve by clean filename stem, raw stem, frontmatter
  `aliases`, then H1 — case-insensitively. A leading `YYYYMMDDHHMM-` Zettelkasten
  timestamp is stripped from the id, so `[[nbis]]` resolves
  `202606191451-nbis.md`.
- **Tags**: frontmatter `tags`/`tag` and inline `#tag`, including nested
  `#project/work`.
- **Block IDs**: trailing `^id` on a block.
- **Callouts**, **math**, **Mermaid**, **footnotes**, and **Dataview inline
  fields** (`key:: value`) — inline fields land in `n.inline_fields`.
- **Frontmatter**: a YAML subset (scalars, ISO dates, lists, nested objects)
  round-tripping through JSON; anchors/aliases/block scalars are rejected.

Unresolved wikilink targets become **ghost** notes, so backlinks to
not-yet-created notes still show up.

## Querying the vault

```sh
nema search "spaced repetition" --top 10     # full-text over sections
nema query "what did I conclude about X"     # BM25 + vector (needs embeddings)

nema graph backlinks daily/2026-06-20        # what links here
nema graph links daily/2026-06-20            # outgoing links
nema graph tagged project/work               # notes carrying a tag
nema graph orphans                           # unlinked notes
nema graph neighborhood concepts/attention   # reachable notes

# Notes that link to a hub but the hub does not link back
nema cypher "MATCH (a:Note)-[:LinksTo]->(b:Note {id: \$hub})
             WHERE NOT (b)-[:LinksTo]->(a)
             RETURN a.id AS id" --param=hub=moc/index
```

## Boundary with the obsidian skill

Use **nema** when you need the index, search, or graph relations. Use the
**obsidian** skill for raw file CRUD (read/list/edit/grep) — it has no index.
Remember Nema reads the *indexed* state: after editing files, run `nema sync`
before querying again.
