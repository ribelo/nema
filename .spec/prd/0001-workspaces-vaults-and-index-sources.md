# PRD 0001 - Workspaces, vaults, and index sources

- Status: proposed
- Date: 2026-06-15
- Related ADR: `.spec/adr/0003-decouple-workspaces-vaults-and-index-sources.md`
- Related invariants: inv-v4bz, inv-vk7r, inv-vk8s, inv-vh4s, inv-vj1t, inv-f1as, inv-f6fx, inv-g0ad

## Problem Statement

Nema currently collapses three different concepts into one word: where Nema
stores control state, where markdown directories live, and which individual
files should be indexed. That makes documentation dogfooding brittle. A root
README should be searchable with the docs without forcing the current working
directory to become a recursive vault.

Users need one Nema workspace with one database, one or more configured vault
directories, and explicitly configured individual markdown files. Nema must not
guess that every markdown file under the working directory is part of the
knowledge base.

## Solution

Introduce a workspace/source model.

- A workspace is the control root containing `.nema/`, the config, locks,
  templates, and one LadybugDB database.
- A vault is a named configured directory source inside the workspace.
- A configured file source is a named individual markdown file inside the
  workspace.
- The index is built from the union of configured vault directory scans and
  configured file sources.
- Exactly one configured vault is the default write target for note creation.
- Search, graph, Cypher, and doctor operate on the single workspace database.

The Nema repository documentation should use this model: the root README is an
explicit file source, and the detailed docs directory is a configured vault.

## User Stories

1. As a documentation author, I want the root README to be searchable, so that the public overview participates in the same retrieval workflow as the detailed docs.
2. As a documentation author, I want the docs directory to remain a vault, so that detailed pages can be created and updated through normal note workflows.
3. As a project maintainer, I want Nema state in one workspace `.nema/`, so that derived database state is not scattered under content directories.
4. As a project maintainer, I want a single workspace database, so that search and graph queries cover all configured sources together.
5. As a project maintainer, I want explicit file sources, so that important singleton markdown files can be indexed without making their parent directory recursive.
6. As a project maintainer, I want explicit vault directories, so that only intended documentation trees are recursively indexed.
7. As a project maintainer, I want cwd not to be indexed by default, so that review notes, plans, scratch files, and generated markdown are not accidentally searchable.
8. As a project maintainer, I want a vault path of `.`, so that a workspace root can intentionally be used as a recursive vault when that is the right model.
9. As a project maintainer, I want every configured source path validated inside the workspace, so that Nema cannot index parent directories or external paths by mistake.
10. As a project maintainer, I want symlink escapes rejected, so that configured source paths cannot bypass the workspace boundary.
11. As a CLI user, I want one default vault, so that `note new` has a deterministic destination without guessing.
12. As a CLI user, I want to select a configured vault by name when creating notes, so that multiple documentation areas can coexist in one workspace.
13. As a CLI user, I want explicit file sources to be read-only, so that `note new` never writes into singleton files like README.
14. As a CLI user, I want search to cover all configured sources, so that README and docs results appear in one ranked result set.
15. As a CLI user, I want graph queries to include links from configured file sources, so that singleton files can participate in the note graph.
16. As a CLI user, I want doctor output to report the workspace root and source set, so that configuration mistakes are visible before indexing.
17. As a CLI user, I want clear errors for missing default vaults, so that note creation never silently picks an arbitrary destination.
18. As a CLI user, I want clear errors for duplicate source names, so that source selection remains unambiguous.
19. As a CLI user, I want clear errors for duplicate derived note IDs, so that graph edges cannot point at unstable targets.
20. As an operator, I want rebuild to recreate the single workspace database, so that recovery is one command.
21. As an operator, I want index locks under workspace state, so that concurrent writers coordinate against the same database.
22. As an operator, I want derived DB artifacts ignored, so that source control contains markdown and configuration, not generated index state.
23. As a library user, I want source discovery isolated behind a small interface, so that tests can cover path validation without opening a database.
24. As a library user, I want parse errors tied to workspace-relative paths, so that diagnostics point to stable source locations.
25. As an implementer, I want the old vault-root database model removed, so that code does not contain two competing concepts.
26. As an implementer, I want invariants to use workspace, vault, and file-source terms consistently, so that future agents do not repeat this confusion.
27. As a reviewer, I want the PRD, ADR, invariants, and docs to agree, so that documentation itself prevents design drift.

## Implementation Decisions

- Build or modify the configuration layer to parse a workspace config with named vaults, a required default vault, and named indexed files.
- Build a deep source-scope module that resolves configured source paths, canonicalises them, rejects parent traversal and symlink escape, and emits a stable list of workspace-relative markdown files.
- Keep recursive directory walking behind the source-scope module. Vault directory scanning and explicit file inclusion must be separate branches with separate tests.
- Move database path resolution from the selected vault directory to the workspace control directory.
- Store note paths relative to the workspace root. The fallback note ID becomes the workspace-relative markdown path without extension unless frontmatter supplies an explicit ID.
- Search, graph, Cypher, embedding, and health commands resolve one workspace database, not one vault database.
- Note creation resolves one target vault by name. The selected vault supplies the writable content root, and note kind folders remain relative to that vault.
- Existing note show/update path resolution must reject writes outside configured vault directories, while read-only show may resolve indexed file sources if the command contract chooses to support that.
- Rebuild and index operate over the configured source set and reconcile deleted rows against that set.
- The CLI uses `--workspace PATH` for workspace selection. Workspace selection and target-vault selection are different choices.
- Product documentation must state current behavior and target behavior separately until implementation catches up.

## Testing Decisions

- Tests should assert external behavior: indexed file sets, search results, graph rows, note write destinations, and structured errors. They should not assert private helper call order.
- Configuration tests should cover valid workspace config, missing default vault, unknown default vault, duplicate source names, invalid source paths, and symlink escape.
- Source-scope tests should cover a docs vault plus README file, a vault path of `.`, dot-directory exclusions, explicit file inclusion, unreadable directory failure, non-UTF-8 file skipping, and oversized file skipping.
- Indexer tests should prove that README and docs pages are indexed into one database and searchable together.
- Graph tests should prove wikilinks from explicit file sources produce edges in the same graph as vault directory notes.
- Note CLI tests should prove `note new` uses the default vault and can target another configured vault by name.
- Health tests should prove doctor reports workspace root, source set, database path, schema state, and embedding coverage.
- Prior art exists in the current config tests, vault walker tests, indexer structural tests, search helper tests, and note creation tests.

## Out of Scope

- Indexing files outside the workspace root.
- Following symlinks outside the workspace.
- Auto-discovering README files.
- Inferring vaults from directory names such as `docs` or `notes`.
- Maintaining old per-vault databases after the contract changes.
- Supporting arbitrary glob syntax before the configured directory/file source model is implemented.
- Turning Nema into a renderer or documentation site generator.

## Further Notes

The immediate dogfood configuration for this repository should be one workspace
at the repository root, one vault directory for detailed docs, and one explicit
file source for README. This gives Nema a realistic documentation workload
without indexing every markdown file in the repository.
