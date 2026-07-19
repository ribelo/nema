# 0003 - Decouple workspaces, vaults, and index sources

- Status: superseded by ADR-0005
- Date: 2026-06-15
- Touches: inv-v4bz, inv-vk7r, inv-vk8s, inv-vh4s, inv-vj1t, inv-vw3g, inv-f1as, inv-f6fx, inv-g0ad, inv-n1gn

## Context

Nema needs to dogfood its own documentation. The repository has a root README
and detailed documentation pages. The README must be searchable with the docs,
but making the current working directory an implicit recursive vault would also
index unrelated markdown such as plans, reviews, scratch notes, and specs.

The old vocabulary treated a vault as both the markdown content root and the
place where `.nema/` lived. That made `.nema` placement, database ownership,
and indexed content scope look like one decision. They are separate decisions.

## Decision

Nema has a workspace root that owns `.nema/`, configuration, locks, templates,
and one derived LadybugDB database. A workspace config declares named vault
directory sources and named explicit file sources. A vault is only a configured
directory source for markdown content; it does not own `.nema/`. A configured
vault path may be `.`, but cwd is not a vault unless the user explicitly
configures it that way.

The index source set is the union of configured vault directory scans and
configured file sources. Exactly one configured vault is the default target for
note creation. Explicit file sources are indexed and searchable but are not
note creation destinations.

## Consequences

- README can be indexed without recursively indexing every markdown file in the
  workspace.
- Nema has one database per workspace instead of one database per vault.
- Search, graph, Cypher, embeddings, and doctor operate on workspace state.
- Note creation must resolve a target vault by name after resolving the
  workspace.
- Note identity and diagnostics must use workspace-relative paths unless
  frontmatter supplies an explicit ID.
- Config parsing, vault discovery, source walking, database path resolution,
  note creation, doctor output, and tests all need updates.
- The old per-vault `.nema/` model should be deleted rather than supported as a
  compatibility path.

## Alternatives considered

**Make cwd a vault by default.** Rejected because it indexes unrelated markdown
files and repeats the original confusion between workspace and content scope.

**Keep `.nema/` inside each vault.** Rejected because the product needs one
database spanning multiple configured sources, including singleton files.

**Special-case README.** Rejected because users need a general explicit file
source mechanism, not a magic filename.

**Allow external file paths.** Rejected for this decision. Every configured
source must stay inside the workspace. External indexing can be reconsidered
with a separate trust-boundary ADR.
