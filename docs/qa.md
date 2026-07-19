---
kind: doc
title: Decisions and open questions
tags: [docs, decisions]
---

# Decisions and open questions

This page records decisions that are useful during implementation but too small
for a full ADR.

## Decisions

| Decision | Rationale |
| --- | --- |
| Detailed docs live in `docs/` as a configured vault directory. | Documentation should exercise the same parser/index/search path users rely on. |
| Public overview lives in root `README.md` as an explicit indexed file. | Repository conventions expect the README at project root without making cwd an implicit vault. |
| Docs vault uses `kind = doc`. | Explicit frontmatter keeps indexing aligned with configured kind rules. |
| Docs dogfooding uses plain `sync` by default. | BM25 search is local and reproducible without API credentials. |
| Service state lives under `$XDG_STATE_HOME/nema/`. | One Vault, one disposable DB. |
| `$XDG_STATE_HOME/nema/db*` is derived. | The database is disposable and should not be reviewed as source. |
| Documentation links use wikilinks. | Wikilinks exercise Obsidian-style graph extraction. |
| Dev docs commands set `LD_LIBRARY_PATH`. | Current local CLI runs need LadybugDB's copied shared library path. |

## Alternatives rejected

| Alternative | Rejection reason |
| --- | --- |
| Keep docs outside a vault. | It would skip the main Nema workflow. |
| Store only root `README.md`. | It would not cover architecture, decisions, CLI, parser, and developer workflows cleanly. |
| Require embeddings for docs checks. | Network credentials should not be required for local documentation validation. |
| Commit generated DB state. | It conflicts with the derived-index invariant. |

## Open questions

| Question | Current handling |
| --- | --- |
| Should root `README.md` be indexed as a standalone file? | Yes. PRD 0001 and ADR 0003 make this the target contract. |
| Should docs include rendered API docs from `.mli` files? | Not yet. Add when public API docs become a maintained artifact. |
| Should parser compliance have a matrix against CommonMark/GFM/Obsidian? | Yes, but the first checkpoint documents current contracts. |

## Workflow decisions

- Every docs change parses changed files and runs the dogfood rebuild when it
  changes indexed documentation.
- Search at least one changed topic after rebuilding.
- Use the documented `LD_LIBRARY_PATH` command form for local DB-backed CLI
  checks.
- Update `.spec/invariants.md` when docs expose a contract mismatch.
- Promote generated tests only after validating the expected behavior.
