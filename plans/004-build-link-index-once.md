# Plan 004: Build the link-resolver index once per index pass, not per file

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. This is a **behavior-preserving** performance
> refactor: the only observable change is fewer rebuilds of an in-memory
> index; every output and every test must stay identical. When done, update
> the status row for this plan in `plans/README.md`.
>
> **Drift check (run first)**:
> `git diff --stat 6884c85..HEAD -- lib/nema/indexer.ml lib/nema/indexer_link_resolver.ml`
> If either file changed since this plan was written, compare the "Current
> state" excerpts against the live code before proceeding; on a mismatch,
> treat it as a STOP condition.

## Status

- **Priority**: P2
- **Effort**: M
- **Risk**: MED
- **Depends on**: none
- **Category**: perf
- **Planned at**: commit `6884c85`, 2026-06-17

## Why this matters

`Indexer_link_resolver.build` constructs the candidate-resolution index used to
turn wikilink targets into note ids. It is **O(N²)** in the number of notes:
for each of the N candidates it calls `candidate_sort_key`, which calls
`shortest_unique_suffix_length`, which re-canonicalises (Unicode normalise +
lowercase) *every* candidate path. For a 5,000-note vault that is ~25M
normalise operations per `build`.

Today `build` is invoked **once per indexed file**, inside `index_file_sync`
(`lib/nema/indexer.ml:880`). The candidate list passed into the indexing loop
is computed once and is identical for every file in the loop, so this rebuild
is pure waste:

- A full `nema rebuild` / `nema sync --force` indexes all N files →
  N rebuilds × O(N²) = **O(N³)**.
- A normal incremental `nema sync` of M changed files → M × O(N²); a single
  changed file in a 5,000-note vault still pays one full O(N²) build (~25M
  normalises) for nothing.

The fix is to build the index **once per pass** and thread it into
`index_file_sync`. Because the candidate list is already constant across each
loop, this is exactly behavior-preserving — the resolution result for every
file is identical, only computed against a pre-built index instead of a
freshly-rebuilt one.

This does **not** touch resolution semantics (`inv-l1qy`..`inv-l5uc`): the same
`Indexer_link_resolver.index` value drives `resolve`, just built earlier.

## Current state

All line numbers are against commit `6884c85`.

### `lib/nema/indexer_link_resolver.ml` — the O(N²) build

```ocaml
let shortest_unique_suffix_length all candidate =       (* lib/nema/indexer_link_resolver.ml:54 *)
  let path = candidate_path_key candidate |> canonical in
  let all_paths =
    List.map (fun candidate -> candidate_path_key candidate |> canonical) all
  in
  ...

let build candidates =                                   (* lib/nema/indexer_link_resolver.ml:88 *)
  ...
  List.iter
    (fun candidate ->
      Hashtbl.replace sort_keys candidate.id (candidate_sort_key candidates candidate);
      ...)
    candidates;
  { all = candidates; sort_keys; by_filename; by_alias; by_title }
```

`build`'s signature is fixed in the interface — **do not change it**:

```ocaml
(* lib/nema/indexer_link_resolver.mli *)
type index
val build : note_candidate list -> index
val resolve : index -> string -> string option
```

### `lib/nema/indexer.ml` — `index_file_sync` rebuilds per call

`index_file_sync` is an **internal** function (it is NOT in `indexer.mli`), so
changing its signature has no `.mli` impact.

```ocaml
let index_file_sync conn ~candidates ~(vault : Vault.t) ?(workspace_root = vault.root)
    ?parsed path =                                       (* lib/nema/indexer.ml:842 *)
  ...
  let candidate_index = Indexer_link_resolver.build candidates in   (* line 880 — the rebuild to remove *)
  ...
  (* `candidate_index` is used at lines 886 and 897 *)
  ...
  (* `candidates` (the raw list) is ALSO used later to build `candidate_table`: *)
  let candidate_table =
    let t = Hashtbl.create (List.length candidates) in
    List.iter (fun (c : Indexer_link_resolver.note_candidate) ->
        Hashtbl.add t c.Indexer_link_resolver.id ()) candidates;
    t
  in
```

So `index_file_sync` needs **both** the raw `candidates` list (for
`candidate_table`) and the prebuilt index (for resolution).

### The three call sites of `index_file_sync`

1. **Single-file path** `index_file` (`lib/nema/indexer.ml:971`):
```ocaml
          | Ok candidates -> index_file_sync conn ~candidates ~vault ~workspace_root path)))  (* line 987 *)
```

2. **Main index pass** inside `index_vault_sync` (`lib/nema/indexer.ml:1144`):
```ocaml
                | Ok candidates -> (
                    match
                      index_file_sync conn ~candidates ~vault
                        ~workspace_root
                        ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                        path
```
   Here `candidates` comes from `candidates_result` (`Ok candidates`), which is
   **the same list for every iteration of the fold**.

3. **Reconcile pass** inside `index_vault_sync` (`lib/nema/indexer.ml:1180`):
```ocaml
                | Ok final_candidates ->
                    List.fold_left
                      (fun result path ->
                        Result.bind result (fun () ->
                            index_file_sync conn ~candidates:final_candidates
                              ~vault
                              ~workspace_root
                              ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                              path))
                      (Ok ()) reconcile_paths
```
   Here `final_candidates` is constant across the reconcile fold.

## Commands you will need

| Purpose   | Command | Expected on success |
|-----------|---------|---------------------|
| Build     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` | exit 0, no errors |
| Tests     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` | all suites pass |

(If the Nix toolchain is available, `nix develop -c dune build` and
`nix develop -c dune runtest --force` are equivalent.)

## Scope

**In scope** (the only file you should modify):
- `lib/nema/indexer.ml`

**Out of scope** (do NOT touch):
- `lib/nema/indexer_link_resolver.ml` and `.mli` — the `build`/`resolve` API and
  the O(N²) `shortest_unique_suffix_length` internals stay as-is. (Optimising
  `build` itself is a separate, deferred improvement; see Maintenance notes.)
- `lib/nema/indexer.mli` — no exported signature changes.
- Any change to link-resolution behavior, ordering, or candidate construction.

## Steps

### Step 1: Add a `~candidate_index` parameter to `index_file_sync`

Change the definition at `lib/nema/indexer.ml:842` to accept the prebuilt index
in addition to the raw `candidates` list:

```ocaml
let index_file_sync conn ~candidates ~candidate_index ~(vault : Vault.t)
    ?(workspace_root = vault.root) ?parsed path =
```

Then **delete** the internal rebuild at line 880:

```ocaml
  let candidate_index = Indexer_link_resolver.build candidates in   (* DELETE this line *)
```

The two uses of `candidate_index` (lines 886, 897) now refer to the parameter.
Leave the `candidate_table` construction (which uses the raw `candidates` list)
unchanged.

**Verify**: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build`
→ expect failures at the three call sites (missing `~candidate_index`). That
confirms you found them all; proceed to fix each.

### Step 2: Pass a prebuilt index from the single-file `index_file` call site

At `lib/nema/indexer.ml:987`, build the index once and pass it:

```ocaml
          | Ok candidates ->
              let candidate_index = Indexer_link_resolver.build candidates in
              index_file_sync conn ~candidates ~candidate_index ~vault ~workspace_root path)))
```

### Step 3: Build once before the main index loop, pass into the loop

In `index_vault_sync`, the main index fold (`lib/nema/indexer.ml:1118`-ish,
`List.fold_left ... files`) reads `candidates` from `candidates_result` on every
iteration. Hoist the index build out of the loop.

Build the index where the per-iteration `Ok candidates` branch currently is, but
only once. The simplest behavior-preserving change: at the start of the
`Ok candidates ->` branch (line 1140), the `candidates` value is identical every
iteration, so build there — but to avoid rebuilding per file, instead compute it
once from `candidates_result` before the fold and reuse.

Concretely, immediately before `let index_result =` (line ~1118), add:

```ocaml
        let candidate_index_result =
          Result.map Indexer_link_resolver.build candidates_result
        in
```

Then in the `Ok true ->` branch, replace the `match candidates_result with`
block (lines 1137-1163) so it threads both the list and the prebuilt index:

```ocaml
            | Ok true -> (
                match (candidates_result, candidate_index_result) with
                | Error error, _ | _, Error error ->
                    Output.Stderr.error
                      (Format.asprintf "index failed for %s: %a" path pp_error error);
                    Ok { summary with files_failed = summary.files_failed + 1 }
                | Ok candidates, Ok candidate_index -> (
                    match
                      index_file_sync conn ~candidates ~candidate_index ~vault
                        ~workspace_root
                        ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                        path
                    with
                    | Ok () ->
                        indexed_files := path :: !indexed_files;
                        Ok { summary with files_indexed = summary.files_indexed + 1 }
                    | Error error ->
                        Output.Stderr.error
                          (Format.asprintf "index failed for %s: %a" path pp_error error);
                        Ok { summary with files_failed = summary.files_failed + 1 })))
```

### Step 4: Build once for the reconcile pass

At the reconcile pass (`lib/nema/indexer.ml:1176`), `final_candidates` is constant
across the fold. Build the index once after `Ok final_candidates ->`:

```ocaml
                | Ok final_candidates ->
                    let final_candidate_index =
                      Indexer_link_resolver.build final_candidates
                    in
                    List.fold_left
                      (fun result path ->
                        Result.bind result (fun () ->
                            index_file_sync conn ~candidates:final_candidates
                              ~candidate_index:final_candidate_index
                              ~vault
                              ~workspace_root
                              ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                              path))
                      (Ok ()) reconcile_paths
                    |> Result.map (fun () -> summary)))
```

**Verify**: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build`
→ exit 0, no errors.

### Step 5: Confirm behavior is unchanged

**Verify**:
`OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force`
→ all suites pass with the **same** test count as before your change (the
baseline is in `plans/README.md`). No test should need editing — if a test
changes its result, the refactor was not behavior-preserving; STOP.

**Verify** no stray rebuild remains:
`grep -n "Indexer_link_resolver.build" lib/nema/indexer.ml`
→ exactly **three** matches (single-file call site, main-loop hoist,
reconcile hoist). Zero matches inside the body of `index_file_sync`
(no match between its definition at line ~842 and the next top-level `let`).

## Test plan

No new tests are required: this is a behavior-preserving refactor and the
existing suites already exercise link resolution heavily (search
`lib/nema/test/test_db.ml` and `lib/nema/test/test_nema.ml` for wikilink /
backlink / ghost-promotion / re-key cases). The done criterion is that the
**existing** suite passes unchanged.

If you want an explicit guard (optional, only if it fits an existing pattern in
`test_db.ml`): add a test that indexes a small multi-note vault, then re-indexes
after editing one note, and asserts the resolved `LinksTo` edges are identical
before and after. Model it after an existing multi-note indexing test in
`lib/nema/test/test_db.ml`. Skip this if it would duplicate coverage.

## Done criteria

Machine-checkable. ALL must hold:

- [ ] `dune build` exits 0 with no warnings-as-errors
- [ ] `dune runtest --force` passes; test count equals the baseline in `plans/README.md`
- [ ] `grep -n "Indexer_link_resolver.build" lib/nema/indexer.ml` returns exactly 3 lines, none inside `index_file_sync`
- [ ] `git diff --stat` shows only `lib/nema/indexer.ml` modified
- [ ] `plans/README.md` status row for 004 updated

## STOP conditions

Stop and report back (do not improvise) if:

- The "Current state" excerpts do not match the live code (drift since `6884c85`).
- Any existing test changes its pass/fail result after the refactor — that means
  resolution behavior changed and the hoist was not equivalent.
- You find the candidate list is *not* constant across either fold (e.g. someone
  added a mid-loop refresh of `candidates_result`/`final_candidates`) — then
  hoisting is unsafe and the fix needs rethinking.
- The build requires touching `indexer.mli`, `indexer_link_resolver.ml`, or
  `indexer_link_resolver.mli`.

## Maintenance notes

- A reviewer should confirm the index is built exactly once per pass and that
  `index_file_sync` no longer rebuilds internally.
- **Deferred follow-up (not in this plan):** `Indexer_link_resolver.build` is
  still O(N²) because `shortest_unique_suffix_length` recomputes `all_paths` and
  re-canonicalises every path for every candidate. Precomputing the canonical
  path list (and a suffix-count map) once inside `build` would make it ~O(N·d).
  That is a separate, larger change inside the resolver and should not be bundled
  here.
- If a future change makes the candidate set mutate mid-loop (e.g. incremental
  ghost promotion that affects resolution of later files in the same run), this
  hoist must be revisited — at that point the index would need rebuilding when
  the candidate set changes.
