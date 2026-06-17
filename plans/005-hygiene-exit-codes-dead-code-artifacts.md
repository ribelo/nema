# Plan 005: Hygiene — search exit codes, dead code, tracked review artifacts

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. The three parts are independent; do them in order. If anything in
> the "STOP conditions" section occurs, stop and report — do not improvise.
> When done, update the status row for this plan in `plans/README.md`.
>
> **Drift check (run first)**:
> `git diff --stat 6884c85..HEAD -- bin/nema/main.ml lib/nema/note.ml .gitignore`
> If any of those changed since this plan was written, compare the "Current
> state" excerpts against the live code before proceeding; on a mismatch,
> treat it as a STOP condition.

## Status

- **Priority**: P3
- **Effort**: S
- **Risk**: LOW
- **Depends on**: none
- **Category**: tech-debt / dx
- **Planned at**: commit `6884c85`, 2026-06-17

## Why this matters

Three small, independent cleanups left over from the prior audit pass:

1. **Wrong exit code for bad search input.** A `nema search` query containing
   control characters is rejected by `Search.bm25` with `Invalid_value`, which
   the CLI maps to exit code `70` (`Internal_error`). Per `inv-o6uc`, malformed
   user input is a user error and must exit `64` (`Usage_error`). The wrong code
   misleads scripts and CI that branch on exit status.
2. **Dead code.** `Note.collect_markdown_files` has no callers and is not in
   `note.mli`; ref resolution uses `Vault.walk_files` instead. Dead code invites
   accidental reuse of an unmaintained path.
3. **Tracked review artifacts.** Five `gpt-pro-review-*.md` dumps (~175KB) and
   two `.repomix/*.md` files are committed in the repo. They are generated
   AI-review outputs, not source; they belong to the same "derived, not source"
   category that plan 002 already cleaned for the database.

## Commands you will need

| Purpose   | Command | Expected on success |
|-----------|---------|---------------------|
| Build     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` | exit 0, no errors |
| Tests     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` | all suites pass |

## Scope

**In scope** (the only files you should modify):
- `bin/nema/main.ml` (Part A)
- `lib/nema/note.ml` (Part B)
- `.gitignore` (Part C) plus `git rm --cached` of the listed artifacts (Part C)

**Out of scope** (do NOT touch):
- `lib/nema/search.ml` / `search.mli` — the error type and messages stay as-is;
  only the CLI's mapping of that error to an exit code changes.
- `scratch/*.ml` — research repros are intentionally kept per `AGENTS.md`.
- `.nema/config.toml` — that is real workspace config, not a derived artifact.
- The on-disk contents of the review files — Part C untracks them but keeps the
  working-tree copies (`git rm --cached`, not `git rm`).

---

## Part A — Map `Search.Invalid_value` to exit code 64

### Current state

`bin/nema/main.ml`. The `Search.error` type is fully exposed in
`lib/nema/search.mli`:

```ocaml
type error =
  | Db_error of { operation : string; cause : Eta_ladybug.error; }
  | Invalid_value of string
  | Schema_error of string
```

Four call sites currently collapse every search error to `Internal_error`
(lines 447, 469, 488, 495). Each looks like:

```ocaml
          | Error error ->
              Output.Stderr.error (Search.show_error error);
              Ok (Output.Exit.code Internal_error)
```

Only `Invalid_value` is user-caused (bad query text). `Db_error` and
`Schema_error` are genuine internal/data faults and must stay `70`.

### Step A1: Add a classifier helper

In `bin/nema/main.ml`, just above `let search_vault` (line ~441), add:

```ocaml
let search_error_exit error =
  Output.Stderr.error (Search.show_error error);
  match error with
  | Search.Invalid_value _ -> Output.Exit.code Usage_error
  | Search.Db_error _ | Search.Schema_error _ -> Output.Exit.code Internal_error
```

### Step A2: Use it at all four call sites

Replace each of the four blocks of the form

```ocaml
          | Error error ->
              Output.Stderr.error (Search.show_error error);
              Ok (Output.Exit.code Internal_error)
```

with

```ocaml
          | Error error -> Ok (search_error_exit error)
```

There are exactly four: one in `search_vault` (bm25), one in `vsearch_vault`
(vector), and two in `query_vault` (bm25 then vector). Do **not** change the
`doctor` site at line ~671 (`~message:(Search.show_error error)`), which is a
different shape and stays as-is.

**Verify**:
- `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` → exit 0.
- `grep -n "Output.Exit.code Internal_error" bin/nema/main.ml` → the three search
  command bodies no longer contain it (only the helper references the codes, plus
  any pre-existing non-search uses such as `init`, `sync`, `rebuild`, `doctor`).

---

## Part B — Delete dead `collect_markdown_files`

### Current state

`lib/nema/note.ml:839`:

```ocaml
let collect_markdown_files root =
  let rec loop acc dir =
    match Sys.readdir dir with
    ...
  in
  loop [] root
```

It is not exported (`grep -n collect_markdown_files lib/nema/note.mli` → no
match) and has no callers
(`grep -rn collect_markdown_files lib bin` → only its definition).

### Step B1: Confirm it is dead, then remove it

```sh
grep -rn "collect_markdown_files" lib bin
```
Expect a single line: the definition in `lib/nema/note.ml`. If there is any
other reference, STOP — it is not dead.

Delete the entire `let collect_markdown_files root = ... loop [] root` binding
(from `let collect_markdown_files` through its final `loop [] root`, which is
immediately followed by `let resolve_ref ~vault ~ref =` at line 861).

**Verify**:
- `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` → exit 0,
  no "unused value" warnings.
- `grep -rn "collect_markdown_files" lib bin` → no matches.

---

## Part C — Untrack committed review artifacts

### Current state

`git ls-files` shows these tracked, generated review dumps:

```
gpt-pro-review-5.md
gpt-pro-review-v1.md
gpt-pro-review-v2.md
gpt-pro-review-v3.md
gpt-pro-review-v4.md
.repomix/indago-gpt-review-20260602-122151Z.md
.repomix/indago-gpt-review.md
```

The current `.gitignore` covers `_build/`, `_opam/`, `.pi/`, and derived
`.nema/db*`/lock state, but not these review outputs.

### Step C1: Stop tracking them (keep working copies)

```sh
git rm --cached gpt-pro-review-5.md gpt-pro-review-v1.md gpt-pro-review-v2.md \
  gpt-pro-review-v3.md gpt-pro-review-v4.md \
  ".repomix/indago-gpt-review-20260602-122151Z.md" ".repomix/indago-gpt-review.md"
```

`--cached` removes them from the index only; the files stay on disk.

### Step C2: Add ignore patterns

Append to `.gitignore`:

```
# Generated AI-review dumps (not source)
gpt-pro-review*.md
.repomix/
```

**Verify**:
- `git ls-files | grep -E "gpt-pro-review|\.repomix/"` → no matches.
- `git status --short` → the seven files appear as staged deletions (`D`), and no
  untracked review files reappear (the `.gitignore` patterns suppress them).
- The files still exist on disk: `ls gpt-pro-review-v1.md` → present.

---

## Done criteria

Machine-checkable. ALL must hold:

- [ ] `dune build` exits 0 with no new warnings
- [ ] `dune runtest --force` passes; test count equals the baseline in `plans/README.md`
- [ ] `grep -n "Output.Exit.code Internal_error" bin/nema/main.ml` shows none inside the three search command bodies
- [ ] `grep -rn "collect_markdown_files" lib bin` returns no matches
- [ ] `git ls-files | grep -E "gpt-pro-review|\.repomix/"` returns no matches
- [ ] `git diff --stat` (staged) touches only `bin/nema/main.ml`, `lib/nema/note.ml`, `.gitignore`, and the untracked review files
- [ ] `plans/README.md` status row for 005 updated

## STOP conditions

Stop and report back (do not improvise) if:

- Any "Current state" excerpt does not match the live code (drift since `6884c85`).
- `collect_markdown_files` turns out to have a caller (Part B grep finds more than
  the definition).
- A test changes its pass/fail result (Part A should only change an exit code that
  no current test asserts; if a test breaks, report which).
- The `.repomix/` or `gpt-pro-review-*.md` files are referenced by tooling or docs
  you did not expect (other than `plans/002-*.md`).

## Maintenance notes

- A reviewer should confirm `Db_error`/`Schema_error` still exit `70` and only
  `Invalid_value` moved to `64`.
- Part C only untracks; if the repo owner wants the review dumps gone entirely,
  that is a separate decision (delete the working-tree files too).
- Consider, separately, whether `scratch/*.ml` repros should also be ignored —
  left out here because `AGENTS.md` treats `scratch/` as intentional research.
