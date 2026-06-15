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
| Docs live in `docs/` as a Nema vault. | Documentation should exercise the same parser/index/search path users rely on. |
| Docs vault uses `kind = doc`. | Explicit frontmatter keeps indexing aligned with configured kind rules. |
| Docs dogfooding uses `--no-embed` by default. | BM25 search is local and reproducible without API credentials. |
| `.nema/db*` is ignored. | The database is derived state and should not be reviewed as source. |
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
| Should root `README.md` be generated from `docs/README.md`? | Not yet. Keep one source of truth until a generator exists. |
| Should docs include rendered API docs from `.mli` files? | Not yet. Add when public API docs become a maintained artifact. |
| Should parser compliance have a matrix against CommonMark/GFM/Obsidian? | Yes, but the first checkpoint documents current contracts. |

## Workflow decisions

- Every docs change runs `nema rebuild --vault docs --no-embed`.
- Search at least one changed topic after rebuilding.
- Use the documented `LD_LIBRARY_PATH` command form for local DB-backed CLI
  checks.
- Update `.spec/invariants.md` when docs expose a contract mismatch.
- Promote generated tests only after validating the expected behavior.
