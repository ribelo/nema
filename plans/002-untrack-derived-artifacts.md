# Plan 002: Stop tracking derived database artifacts and stray scratch files

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md`.
>
> **Drift check (run first)**:
> `git status --porcelain && git ls-files docs/.nema 202606040013-foo.md`
> If the listed files are no longer tracked, or there are uncommitted local
> changes you did not make, treat it as a STOP condition.

## Status

- **Priority**: P1
- **Effort**: S
- **Risk**: LOW
- **Depends on**: none
- **Category**: tech-debt / dx
- **Planned at**: commit `12f08d6`, 2026-06-14

## Why this matters

Invariant `inv-q3xt` states the LadybugDB index "is a derived index; it can be
discarded and rebuilt from files without data loss." Yet a 2.9 MB binary
database and its sidecars are committed to git:

- `docs/.nema/db` (2.9 MB binary), `docs/.nema/db.wal`, `docs/.nema/lock`.

These are derived, machine-local state. Committing them bloats the repository,
re-churns the binary blob on every reindex of the `docs/` sample vault, and
risks committing a stale or machine-specific database. `.gitignore` has no rule
for these, so they will keep getting re-added. There is also a stray test note
at the repo root, `202606040013-foo.md`, that is not part of the library or
its fixtures.

After this plan: derived DB/lock artifacts are git-ignored (so they cannot be
re-added accidentally), the already-tracked copies are removed from version
control (but kept on disk), and the stray note is deleted.

## Current state

Tracked derived artifacts (confirm with `git ls-files docs/.nema`):

```
docs/.nema/README.md   <- KEEP (intentional, human-written)
docs/.nema/db          <- remove from tracking (2.9 MB derived binary)
docs/.nema/db.wal      <- remove from tracking (derived)
docs/.nema/lock        <- remove from tracking (runtime lock)
```

Stray file at repo root (confirm with `git ls-files 202606040013-foo.md`):

```
202606040013-foo.md    <- delete (stray scratch note: frontmatter id 202606040013, title "foo")
```

Current `.gitignore` (full contents):

```
_build/
_opam/
.opam-oxcaml/
.pi/
result
*.install
.flake.lock
scratch/*.cmi
scratch/*.cmx
scratch/*.o
```

How Nema names these artifacts (for understanding the ignore patterns):
- `bin/nema/scaffold.ml:20` — `let db_path marker = Filename.concat marker "db"`
  (the database is the file literally named `db` inside `.nema/`).
- `bin/nema/scaffold.ml:64` — `remove_database_artifacts` deletes `db` and any
  file beginning with `db.` (e.g. `db.wal`, `db.shm`, `db.tmp`).
- Lock files created by the runtime are `.nema/lock` and `.nema/notes-lock`
  (see `lib/nema/indexer.ml` `with_vault_lock_sync` and `lib/nema/note.ml`).

## Commands you will need

| Purpose   | Command | Expected on success |
|-----------|---------|---------------------|
| Build     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` | exit 0 |
| Tests     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` | all pass (currently 267) |

## Scope

**In scope**:
- `.gitignore` (add ignore rules)
- Untrack `docs/.nema/db`, `docs/.nema/db.wal`, `docs/.nema/lock` (remove from
  the git index only — leave the files on disk)
- Delete `202606040013-foo.md` (working tree + index)

**Out of scope** (do NOT touch):
- `docs/.nema/README.md` — intentional, human-written; keep tracked.
- `docs/.nema/config.toml` if present — vault config is not derived; do not
  untrack or ignore it.
- The `gpt-pro-review-*.md` files at the repo root and `.repomix/*.md` — these
  may be intentional working notes; leave them. (Mention them in your report if
  you want, but do not delete or move them.)
- `scratch/` — its `.ml` sources are intentionally tracked; the compiled
  artifacts are already ignored.
- Any `.nema/` directory under test temp dirs — tests create their own.

## Git workflow

- Branch: `advisor/002-untrack-derived-artifacts`
- Commit message style: conventional commits. Example:
  `chore: stop tracking derived .nema database artifacts`.
- Do NOT push or open a PR unless the operator instructed it.

## Steps

### Step 1: Add ignore rules for derived DB and lock files

Append to `.gitignore` (the `**/` prefix matches `.nema/` at any depth — repo
root and `docs/` alike):

```
# Derived LadybugDB index state and runtime locks (inv-q3xt: rebuildable, not source)
**/.nema/db
**/.nema/db.*
**/.nema/lock
**/.nema/notes-lock
```

**Verify**: `git check-ignore docs/.nema/db docs/.nema/db.wal docs/.nema/lock`
→ prints all three paths (each is now ignored).

### Step 2: Remove the derived artifacts from version control (keep on disk)

```
git rm --cached docs/.nema/db docs/.nema/db.wal docs/.nema/lock
```

**Verify**:
- `git ls-files docs/.nema` → lists only `docs/.nema/README.md`.
- `test -f docs/.nema/db && echo present` → prints `present` (file still on
  disk, only untracked).

### Step 3: Delete the stray root note

```
git rm 202606040013-foo.md
```

**Verify**: `git ls-files 202606040013-foo.md` → empty; `test -e
202606040013-foo.md || echo gone` → prints `gone`.

### Step 4: Confirm the build and tests are unaffected

The change touches no OCaml code, but confirm nothing depended on these files.

**Verify**:
- `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` → exit 0
- `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force`
  → all pass (267).

## Test plan

No new tests. This is a repository-hygiene change with no runtime behavior
change. The existing suite must still pass unchanged, proving nothing in the
build or tests read the untracked `docs/.nema/db`.

## Done criteria

Machine-checkable. ALL must hold:

- [ ] `git check-ignore docs/.nema/db` prints `docs/.nema/db`
- [ ] `git ls-files docs/.nema` lists only `docs/.nema/README.md`
- [ ] `git ls-files 202606040013-foo.md` is empty
- [ ] `test -f docs/.nema/db && echo present` prints `present` (disk copy kept)
- [ ] `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` exits 0
- [ ] `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` exits 0
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- `git ls-files docs/.nema` shows files other than the four listed above (the
  tracked set has drifted) — report what you see before removing anything.
- A test reads from `docs/.nema/db` and fails after Step 2 (no test should —
  tests build their own vaults in temp dirs). Report the failing test.
- `docs/.nema/config.toml` turns out to be tracked and you are unsure whether it
  is derived — leave it and report.

## Maintenance notes

- For the reviewer: confirm no CI step or doc-generation script consumes
  `docs/.nema/db` directly. The `docs/` directory is a sample vault; its index
  is regenerated with `nema index` / `nema rebuild`, not committed.
- The `gpt-pro-review-*.md` (37–55 KB each) and `.repomix/*review*.md` files at
  the repo root are clutter but were left in scope-out deliberately; decide
  separately whether to relocate them under an ignored directory.
