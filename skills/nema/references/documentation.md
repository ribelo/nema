# Indexing a documentation repo

Use Nema to make a project's `docs/`, ADRs, and PRDs searchable and to query
relationships between documents. The markdown files stay the source of truth;
Nema is a derived search/graph layer over them.

See [configuration.md](configuration.md) for kinds and rebuild rules.

## Config — plain docs tree

Most docs have no `kind` frontmatter, so classify them kindlessly:

```toml
default_vault = "docs"

[vaults.docs]
path = "docs"

[note]
kindless_kind = "doc"

[note.kinds.doc]
folder = "."
extra_fields = true

# Optionally also index the top-level README as a doc
[index.files.readme]
path = "README.md"
kind = "doc"
```

Run `nema rebuild` after adding this config, then search:

```sh
nema search "exit codes" --top 5
nema query "how does the parser handle frontmatter"
```

## Config — structured ADRs / PRDs

When docs have real metadata, declare typed kinds so the structure is
queryable:

```toml
[note.kinds.adr]
folder = "adr"
extra_fields = true
required = ["status"]

[note.kinds.adr.fields.status]
type = "enum"
values = ["proposed", "accepted", "superseded"]

[note.kinds.adr.fields.supersedes]
type = "link"
relation = "supersedes"     # → -[:supersedes]-> edge to the older ADR
```

Then ADRs carry frontmatter `kind: adr`, `status:`, and `supersedes: [[adr/0001-...]]`.

## Queries

```sh
# All accepted ADRs
nema cypher "MATCH (a:Note) WHERE a.kind='adr' AND a.status='accepted'
             RETURN a.id AS id, a.title AS title"

# Supersession chain
nema cypher "MATCH (new:Note)-[:supersedes]->(old:Note)
             RETURN new.id AS supersedes, old.id AS superseded"

# Docs that nothing links to (possibly orphaned/stale)
nema graph orphans

# Everything that references a doc
nema graph backlinks docs/architecture
```

## Keeping it fresh

`search`/`graph`/`cypher` read the last indexed state. After editing docs run
`nema sync` (incremental). Run `nema rebuild` after config changes. In CI or a
dev hook, run `nema sync` on the docs vault so queries reflect the current tree.
