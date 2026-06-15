# Plan 001: Enforce `nema cypher` read-only access with a leading-clause allowlist

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md`.
>
> **Drift check (run first)**:
> `git diff --stat 12f08d6..HEAD -- lib/nema/cypher.ml lib/nema/cypher.mli lib/nema/test/test_db.ml .spec/invariants.md`
> If any in-scope file changed since this plan was written, compare the
> "Current state" excerpts against the live code before proceeding; on a
> mismatch, treat it as a STOP condition.

## Status

- **Priority**: P1
- **Effort**: M
- **Risk**: MED
- **Depends on**: none
- **Category**: security
- **Planned at**: commit `12f08d6`, 2026-06-14

## Why this matters

`nema cypher` is documented as a **read-only** query command (invariant
`inv-s7hq`): "Mutations exist only through markdown files on disk." The
enforcement in `Cypher.validate_read_only` is a **denylist** of mutating
keywords (`CREATE, MERGE, DELETE, SET, REMOVE, DROP, COPY`) plus mutating
`CALL` procedure prefixes. The backing engine is Kuzu (Cypher), which also
supports statement types the denylist does not cover: `ATTACH`/`DETACH`
(attach external databases, which can read arbitrary files via scanners),
`INSTALL`/`LOAD`/`UNINSTALL` (load native extensions = arbitrary code),
`USE`, and `EXPORT DATABASE`/`IMPORT DATABASE` (write files to arbitrary
paths / replay DDL+DML from a schema file). Any of these passes
`validate_read_only` today and is forwarded verbatim to the database.

That defeats the read-only guarantee and violates `inv-d8wn` ("Nema owns no
state outside its derived index and ephemeral CLI output") — `EXPORT
DATABASE '/some/path'` would write files outside the vault, and `IMPORT
DATABASE` would mutate the graph using statements the denylist never sees.

This plan replaces the denylist-only check with an **allowlist of the leading
clause keyword** (the engineering rule in `AGENTS.md`: "Model illegal states
so they cannot exist"), while keeping the existing mutating-keyword and
mutating-`CALL` checks as defense-in-depth for mid-query mutations
(e.g. `MATCH ... DELETE`). After this lands, only queries that begin with a
read-only Cypher clause are accepted.

## Current state

- `lib/nema/cypher.ml` — the Cypher read-only/return-shape validator. Relevant
  existing helpers you will reuse (do not reimplement):
  - `is_word : char -> bool` (line ~28) — `[A-Za-z0-9_]`.
  - `find_keyword_outside_literals : ?start:int -> string -> string -> int option`
    — finds a keyword ignoring string literals and `//` / `/* */` comments.
  - `find_mutating_call : string -> string option` — detects mutating `CALL`
    procedures.
  - `strip_comments : string -> string` (line ~230) — removes `//` and
    `/* */` comments, preserving string literals.
- The function to change, exactly as it exists today:

```ocaml
let validate_read_only cypher =
  let keywords = [ "CREATE"; "MERGE"; "DELETE"; "SET"; "REMOVE"; "DROP"; "COPY" ] in
  match
    List.find_opt
      (fun keyword -> find_keyword_outside_literals cypher keyword <> None)
      keywords
  with
  | Some keyword -> Error (Mutating_keyword keyword)
  | None -> (
      match find_mutating_call cypher with
      | Some proc -> Error (Mutating_keyword ("CALL " ^ proc))
      | None -> Ok ())
```

- `lib/nema/cypher.mli` — exports `val validate_read_only : string -> (unit,
  error) result` and the `error` type, whose `Mutating_keyword of string`
  variant already exists. **No `.mli` change is required**: reuse
  `Mutating_keyword` to report a disallowed leading clause.
- `lib/nema/test/test_db.ml` — `test_cypher_helpers` (line ~1390) holds the
  Cypher unit tests; registered at line ~1896 as
  `Alcotest.test_case "cypher helpers" \`Quick test_cypher_helpers`. Tests use
  the pattern `match Cypher.validate_read_only "..." with Error
  (Cypher.Mutating_keyword "X") -> () | ... -> Alcotest.fail ...`.
- `.spec/invariants.md` — invariant `inv-s7hq` currently describes the
  denylist as the contract. The relevant sentence begins "Mutating keywords
  (CREATE, MERGE, DELETE, SET, REMOVE, DROP, COPY) and mutating procedure
  calls ... are rejected at parse time". This invariant must be updated in the
  same change (per `AGENTS.md`: when behavior conflicts with an invariant,
  edit one of them in the same change).

Caller context (no change needed, for understanding only):
`bin/nema/main.ml:cypher_vault` and `lib/nema/cypher.ml:query` both call
`validate_read_only` before touching the DB; the first `Error` wins.

## Commands you will need

| Purpose   | Command | Expected on success |
|-----------|---------|---------------------|
| Build     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` | exit 0, no errors |
| Tests     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` | all pass (currently 267) |

(Nix equivalents exist — `nix develop -c dune build` / `nix develop -c dune
runtest --force` — use the opam commands above unless they fail to run.)

## Scope

**In scope** (the only files you should modify):
- `lib/nema/cypher.ml`
- `lib/nema/test/test_db.ml`
- `.spec/invariants.md` (update `inv-s7hq` text only)

**Out of scope** (do NOT touch):
- `lib/nema/cypher.mli` — the existing `error` type is sufficient; do not
  widen it.
- `bin/nema/main.ml` — callers already handle the `error` correctly.
- The `return_columns` / `strip_alias` parsing logic — unrelated to read-only
  enforcement.
- `find_mutating_call` and the existing mutating-keyword list — keep them as-is
  (defense-in-depth); only add the new gate.

## Git workflow

- Branch: `advisor/001-cypher-read-only-allowlist`
- Commit message style: conventional commits (repo uses `feat:`/`fix:`/
  `refactor:`/`test:`/`docs:`). Example from `git log`:
  `parser: reject nested wikilink target delimiters`. Use e.g.
  `fix(cypher): reject non-read-only leading clauses`.
- Do NOT push or open a PR unless the operator instructed it.

## Steps

### Step 1: Add a leading-keyword helper and gate in `validate_read_only`

In `lib/nema/cypher.ml`, immediately above the existing `validate_read_only`,
add a helper that returns the first significant clause keyword (uppercased),
reusing `strip_comments` and `is_word`:

```ocaml
let leading_keyword cypher =
  let cleaned = strip_comments cypher |> String.trim in
  let len = String.length cleaned in
  let rec read index =
    if index < len && is_word cleaned.[index] then read (index + 1) else index
  in
  let stop = read 0 in
  if stop = 0 then "" else String.uppercase_ascii (String.sub cleaned 0 stop)
```

Then change `validate_read_only` to gate on an allowlist of read-only leading
clauses **before** the existing checks:

```ocaml
let read_only_leading_clauses =
  [ "MATCH"; "OPTIONAL"; "WITH"; "UNWIND"; "RETURN"; "CALL" ]

let validate_read_only cypher =
  let lead = leading_keyword cypher in
  if lead <> "" && not (List.mem lead read_only_leading_clauses) then
    Error (Mutating_keyword lead)
  else
    let keywords =
      [ "CREATE"; "MERGE"; "DELETE"; "SET"; "REMOVE"; "DROP"; "COPY" ]
    in
    match
      List.find_opt
        (fun keyword -> find_keyword_outside_literals cypher keyword <> None)
        keywords
    with
    | Some keyword -> Error (Mutating_keyword keyword)
    | None -> (
        match find_mutating_call cypher with
        | Some proc -> Error (Mutating_keyword ("CALL " ^ proc))
        | None -> Ok ())
```

Notes:
- The `lead <> ""` guard preserves current behavior for an empty/whitespace
  query (it falls through and `return_columns` reports `Missing_return`).
- `EXPLAIN` and `PROFILE` prefixes are intentionally **not** in the allowlist:
  their output is not RETURN-column rows and is outside the documented JSONL
  contract (`inv-s9js`), so rejecting them keeps the contract tight.

**Verify**: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` → exit 0.

### Step 2: Add regression tests for the newly-rejected statements

In `lib/nema/test/test_db.ml`, inside `test_cypher_helpers` (after the existing
`CALL db.CREATE_THING` case, before the `return_columns` checks), add cases
asserting each non-read-only leading clause is rejected. Follow the exact
existing pattern. Add one block per statement:

```ocaml
  List.iter
    (fun (query, expected) ->
      match Cypher.validate_read_only query with
      | Error (Cypher.Mutating_keyword keyword) when keyword = expected -> ()
      | Error error ->
          Alcotest.failf "unexpected error for %S: %a" query Cypher.pp_error error
      | Ok () -> Alcotest.failf "non-read-only statement accepted: %S" query)
    [
      ("ATTACH '/tmp/x.db' AS x (dbtype duckdb)", "ATTACH");
      ("DETACH x", "DETACH");
      ("INSTALL fts", "INSTALL");
      ("LOAD fts", "LOAD");
      ("UNINSTALL fts", "UNINSTALL");
      ("USE x", "USE");
      ("EXPORT DATABASE '/tmp/out'", "EXPORT");
      ("IMPORT DATABASE '/tmp/out'", "IMPORT");
    ];
```

Also add two positive cases asserting legitimate read queries still pass
(guarding against over-rejection):

```ocaml
  List.iter
    (fun query ->
      match Cypher.validate_read_only query with
      | Ok () -> ()
      | Error error ->
          Alcotest.failf "read-only query rejected: %S: %a" query
            Cypher.pp_error error)
    [
      "MATCH (n:Note) RETURN n.id AS id";
      "OPTIONAL MATCH (n:Note) RETURN n.id AS id";
      "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', 'word') YIELD node, \
       score RETURN node.id AS id, score";
    ];
```

**Verify**: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force`
→ all tests pass, including `cypher helpers`.

### Step 3: Update invariant `inv-s7hq`

In `.spec/invariants.md`, rewrite the `inv-s7hq` paragraph so it describes the
allowlist as the contract. Replace the sentence enumerating the mutating
denylist with text stating that **only queries beginning with a read-only
clause (`MATCH`, `OPTIONAL MATCH`, `WITH`, `UNWIND`, `RETURN`, `CALL`) are
accepted; every other leading clause — including `ATTACH`, `DETACH`,
`INSTALL`, `LOAD`, `UNINSTALL`, `USE`, `EXPORT`, `IMPORT`, `EXPLAIN`,
`PROFILE` — is rejected at parse time with a usage error before any DB
access**, and that mutating keywords mid-query (`CREATE`, `MERGE`, `DELETE`,
`SET`, `REMOVE`, `DROP`, `COPY`) and mutating `CALL` procedures remain
rejected as defense-in-depth. Keep the existing read-only `CALL` examples
(`QUERY_FTS_INDEX`, `QUERY_VECTOR_INDEX`) as accepted. Do not change the
invariant ID or its other cross-references.

**Verify**: `grep -n "read-only clause" .spec/invariants.md` → at least one
match in the `inv-s7hq` paragraph.

## Test plan

- New tests live in `test_cypher_helpers` (`lib/nema/test/test_db.ml`),
  modeled on the existing cases in that same function.
- Cases cover: each newly-rejected leading clause (`ATTACH`, `DETACH`,
  `INSTALL`, `LOAD`, `UNINSTALL`, `USE`, `EXPORT`, `IMPORT`) returns
  `Mutating_keyword <clause>`; and three positive read-only queries still
  return `Ok ()`.
- Verification: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune
  runtest --force` → all pass; the total test count increases relative to the
  baseline 267 only if you register new `test_case`s (you are extending an
  existing one, so the count stays 267 and `cypher helpers` still passes).

## Done criteria

Machine-checkable. ALL must hold:

- [ ] `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` exits 0
- [ ] `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` exits 0
- [ ] `grep -n "read_only_leading_clauses" lib/nema/cypher.ml` returns a match
- [ ] The 8 rejection cases and 3 acceptance cases above are present in
      `test_cypher_helpers`
- [ ] `inv-s7hq` in `.spec/invariants.md` describes the allowlist
- [ ] `git status --porcelain` shows only the three in-scope files modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- The `validate_read_only` code in `lib/nema/cypher.ml` does not match the
  "Current state" excerpt (the file has drifted since this plan was written).
- Adding the allowlist gate causes any *existing* Cypher test to fail — this
  would mean a legitimate read query starts with a clause not in the allowlist;
  report which query and which clause rather than widening the list silently.
- `cypher.mli` appears to need a new error variant — it should not; reuse
  `Mutating_keyword`.

## Maintenance notes

- For the reviewer: confirm the allowlist `read_only_leading_clauses` is the
  complete set of read-only statement starters for the Kuzu version in
  `eta_ladybug`, and that no documented `nema cypher` use case starts with
  `EXPLAIN`/`PROFILE`.
- The mid-query mutating-keyword denylist is retained on purpose; it catches
  `MATCH ... DELETE`-style mutations that the leading-clause gate alone would
  miss.
- If a future need for `EXPLAIN`/`PROFILE` arises, add them to the allowlist
  *and* extend `return_columns` so their non-tabular output has a defined JSONL
  shape (`inv-s9js`) — do not add them without that.
