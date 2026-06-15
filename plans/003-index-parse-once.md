# Plan 003: Parse each markdown file once per `index` run

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. This is a behavior-preserving refactor: the
> only observable change is fewer parses; all outputs and all tests must stay
> identical. When done, update the status row for this plan in
> `plans/README.md`.
>
> **Drift check (run first)**:
> `git diff --stat 12f08d6..HEAD -- lib/nema/indexer.ml`
> If `lib/nema/indexer.ml` changed since this plan was written, compare the
> "Current state" excerpts against the live code before proceeding; on a
> mismatch, treat it as a STOP condition.

## Status

- **Priority**: P3
- **Effort**: M
- **Risk**: MED
- **Depends on**: none
- **Category**: perf
- **Planned at**: commit `12f08d6`, 2026-06-14

## Why this matters

A full `nema index` parses every markdown file in the vault more than once per
run. In `index_vault_sync`:

1. The **candidate pass** (`planned_candidates`) calls `note_candidate_of_file`
   on every file, which reads and `Parser.parse`s it (needed so links in
   changed files can resolve against every note's id/title/aliases).
2. The **main index pass** calls `index_file_sync` on every non-fresh file,
   which reads and `Parser.parse`s the same file again.
3. The **reconcile pass** calls `index_file_sync` again on indexed + dependent
   files, parsing a third time.

Each CLI invocation is short-lived (`inv-o7vd`) and the index lock is held for
the whole run (`inv-iaem`), so a file's bytes cannot change mid-run. The
candidate pass already parses every file; the later passes can reuse that parse
instead of redoing the single-pass tokenizer. This plan adds a per-run parse
cache and threads it through the index passes. The win scales with vault size
and file length; correctness is unchanged because the source is identical
within a run.

The fix is deliberately narrow: it does **not** touch `Vault.walk_files`'s
UTF-8 validation read (that has separate skip semantics, `inv-f4dv`) and does
**not** change the freshness read in `fresh` (which needs only the source bytes
for a hash, not a parse).

## Current state

`lib/nema/indexer.ml`. The three relevant pieces, as they exist today:

**(a) `note_candidate_of_file`** — reads + parses every file in the candidate
pass:

```ocaml
let note_candidate_of_file ~config ~vault_root path =
  try
    let source = In_channel.with_open_bin path In_channel.input_all in
    match Parser.parse source with
    | Error error ->
        Output.Stderr.error
          (Format.asprintf "candidate parse failed for %s: %a" path
             Parse_error.pp error);
        None
    | Ok document -> (
        let relative = relative_path ~root:vault_root path in
        match validate_frontmatter ~path ~config document.frontmatter with
        | Error error ->
            Output.Stderr.error
              (Format.asprintf "candidate validation failed for %s: %a" path
                 pp_error error);
            None
        | Ok _ ->
            let metadata =
              extract_note_metadata ~relative_path:relative
                ~filename:(Filename.basename path) document
            in
            Some
              {
                Indexer_link_resolver.id = metadata.note_id;
                relative_path = metadata.relative_path;
                filename = metadata.filename;
                title = metadata.h1_title;
                aliases = metadata.aliases;
              })
  with Sys_error message ->
    Output.Stderr.error
      (Printf.sprintf "candidate read failed for %s: %s" path message);
    None
```

**(b) `index_file_sync`** — its head reads the snapshot then parses (the large
body after `Ok document ->` is unchanged by this plan and is elided here):

```ocaml
let index_file_sync conn ~candidates ~(vault : Vault.t) ?(vault_root = vault.root) path =
  match Indexer_freshness.read_snapshot path |> Result.map_error freshness_error with
  | Error _ as error -> error
  | Ok { source; mtime_ms } -> (
      match Parser.parse source with
      | Error error -> Error (Parse_error error)
      | Ok document ->
          (* ... ~250 lines: extract_note_metadata, validate_frontmatter,
             build sections/relations/links, persist ... uses `document`,
             `source`, `mtime_ms`, `relative` ... *)
          )
```

`index_file_sync` is called from two places: `index_file` (single-file path,
via the CLI `note new`/`note update`) and `index_vault_sync` (batch).

**(c) `index_vault_sync`** — builds `planned_candidates` and calls
`index_file_sync` in the main loop and the reconcile loop. The relevant lines:

```ocaml
        let planned_candidates =
          List.filter_map
            (note_candidate_of_file ~config:vault.config ~vault_root:vault.root)
            files
        in
```

Main-pass call site (inside the `List.fold_left` over `files`):

```ocaml
                | Ok candidates -> (
                    match index_file_sync conn ~candidates ~vault path with
                    | Ok () -> ...
```

Reconcile-pass call site:

```ocaml
                    List.fold_left
                      (fun result path ->
                        Result.bind result (fun () ->
                            index_file_sync conn ~candidates:final_candidates
                              ~vault path))
                      (Ok ()) reconcile_paths
```

Supporting facts:
- `Indexer_freshness.read_snapshot : string -> ({ source : string; mtime_ms :
  int }, Indexer_freshness.error) result`; `freshness_error` maps that error
  into `Indexer.error`.
- `Parser.parse : string -> (Document.t, Parse_error.t) result` is pure
  (`inv-p1ay`).
- `Document.t` has fields `frontmatter`, `blocks`, `body_start` (used in the
  elided body).

## Commands you will need

| Purpose   | Command | Expected on success |
|-----------|---------|---------------------|
| Build     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` | exit 0 |
| Tests     | `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` | all pass (267) |

## Scope

**In scope** (the only file you should modify):
- `lib/nema/indexer.ml`

**Out of scope** (do NOT touch):
- `lib/nema/indexer.mli` — `index_file` / `index_vault` public signatures must
  not change.
- `lib/nema/vault.ml` (`walk_files` UTF-8 validation) — separate concern.
- The `fresh` function — leave its independent source read for hashing.
- The large body of `index_file_sync` after `Ok document ->` — only its
  read/parse *head* changes; the body logic is untouched.
- `lib/nema/indexer_freshness.ml`, `Parser`, any other module.

## Git workflow

- Branch: `advisor/003-index-parse-once`
- Commit message style: conventional commits. Example:
  `perf(indexer): parse each file once per index run`.
- Do NOT push or open a PR unless the operator instructed it.

## Steps

### Step 1: Add a per-run parse cache type and a cached read/parse helper

Near the top of `lib/nema/indexer.ml` (after the existing helper functions,
before `note_candidate_of_file`), add a tuple-keyed cache and a helper that
reads + parses a path once, memoizing the successful result. Use the existing
`Indexer_freshness.read_snapshot` so the cache carries `mtime_ms`:

```ocaml
(* Per-run parse cache keyed by file path. A single short-lived index run holds
   the vault lock (inv-iaem) and the file bytes cannot change under it, so a
   file parsed in the candidate pass is reused verbatim by later passes. *)
type parsed_file = { source : string; mtime_ms : int; document : Document.t }

let read_parse_cached cache path =
  match Hashtbl.find_opt cache path with
  | Some result -> result
  | None ->
      let result =
        match
          Indexer_freshness.read_snapshot path |> Result.map_error freshness_error
        with
        | Error _ as error -> error
        | Ok { source; mtime_ms } -> (
            match Parser.parse source with
            | Error error -> Error (Parse_error error)
            | Ok document -> Ok { source; mtime_ms; document })
      in
      Hashtbl.replace cache path result;
      result
```

The cache type at use sites is `(string, (parsed_file, error) result) Hashtbl.t`.

**Verify**: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build`
→ exit 0 (helper compiles even though not yet used may warn as unused — proceed
to Step 2 before judging warnings; if the build fails only on an unused-value
*error*, that is expected until Step 3 wires it in).

### Step 2: Make `index_file_sync` accept an optional pre-parsed file

Change `index_file_sync` to take an optional `?parsed:parsed_file` and use it
instead of reading+parsing when present. Replace only the head; keep the body
verbatim by binding the same names (`source`, `mtime_ms`, `document`):

```ocaml
let index_file_sync conn ~candidates ~(vault : Vault.t) ?(vault_root = vault.root)
    ?parsed path =
  let loaded =
    match parsed with
    | Some parsed -> Ok parsed
    | None -> (
        match
          Indexer_freshness.read_snapshot path |> Result.map_error freshness_error
        with
        | Error _ as error -> error
        | Ok { source; mtime_ms } -> (
            match Parser.parse source with
            | Error error -> Error (Parse_error error)
            | Ok document -> Ok { source; mtime_ms; document }))
  in
  match loaded with
  | Error _ as error -> error
  | Ok { source; mtime_ms; document } ->
      (* ... existing body unchanged ... *)
```

The existing body already references `source`, `mtime_ms`, and `document`, so it
needs no edits beyond removing the now-replaced `match read_snapshot ... match
Parser.parse ...` head. Do not alter any line below the `Ok { ... } ->` arm.

`index_file` (single-file) calls `index_file_sync` without `?parsed`, so it
keeps reading+parsing exactly as before.

**Verify**: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build`
→ exit 0.

### Step 3: Populate the cache in the candidate pass and reuse it in both index passes

In `index_vault_sync`:

1. Give `note_candidate_of_file` access to the cache. Change its signature to
   add `~cache` and route its read+parse through `read_parse_cached`, replacing
   its own `In_channel`/`Parser.parse`. Preserve its existing stderr messages
   and `None`-on-failure behavior:

```ocaml
let note_candidate_of_file ~cache ~config ~vault_root path =
  match read_parse_cached cache path with
  | Error error ->
      Output.Stderr.error
        (Format.asprintf "candidate load failed for %s: %a" path pp_error error);
      None
  | Ok { document; _ } -> (
      let relative = relative_path ~root:vault_root path in
      match validate_frontmatter ~path ~config document.frontmatter with
      | Error error ->
          Output.Stderr.error
            (Format.asprintf "candidate validation failed for %s: %a" path
               pp_error error);
          None
      | Ok _ ->
          let metadata =
            extract_note_metadata ~relative_path:relative
              ~filename:(Filename.basename path) document
          in
          Some
            {
              Indexer_link_resolver.id = metadata.note_id;
              relative_path = metadata.relative_path;
              filename = metadata.filename;
              title = metadata.h1_title;
              aliases = metadata.aliases;
            })
```

2. Create the cache once at the start of `index_vault_sync` (after `Ok files
   ->`), sized to the file count, and pass it to `note_candidate_of_file`:

```ocaml
  let parse_cache = Hashtbl.create (List.length files) in
  ...
        let planned_candidates =
          List.filter_map
            (note_candidate_of_file ~cache:parse_cache ~config:vault.config
               ~vault_root:vault.root)
            files
        in
```

3. At the main-pass call site, pass the cached parse when available:

```ocaml
                | Ok candidates -> (
                    match
                      index_file_sync conn ~candidates ~vault
                        ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                        path
                    with
```

4. At the reconcile-pass call site, do the same:

```ocaml
                            index_file_sync conn ~candidates:final_candidates
                              ~vault
                              ?parsed:(Result.to_option (read_parse_cached parse_cache path))
                              path)
```

`Result.to_option` turns a cached `Error` into `None`, so a file that failed to
read/parse falls back to the in-`index_file_sync` read+parse and reports its
error exactly as before.

**Verify**:
- `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` → exit 0
- `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force`
  → all 267 tests pass.

### Step 4: Confirm no public interface changed

**Verify**: `git diff --stat 12f08d6..HEAD -- lib/nema/indexer.mli` → empty (no
changes to the interface file).

## Test plan

- No new tests are required: this is a behavior-preserving refactor and the
  existing `test_db.ml` index suite (`index vault freshness and parse error`,
  `index vault resolves planned later targets`, `fresh sources reconciled after
  target alias removed`, `reindex redirects incoming links on id change`,
  `index vault incomplete scan preserves notes`, and the parse-error cases)
  exercises the candidate pass, main pass, reconcile pass, and parse-failure
  paths. They must all still pass unchanged.
- If you want extra confidence, the suite already includes a test where a file
  fails to parse during indexing; confirm it still reports the parse error
  (proving the `Result.to_option` fallback preserves error reporting).
- Verification: `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune
  runtest --force` → all pass.

## Done criteria

Machine-checkable. ALL must hold:

- [ ] `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build` exits 0
- [ ] `OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest --force` exits 0 (267 tests)
- [ ] `grep -n "read_parse_cached" lib/nema/indexer.ml` returns ≥3 matches
      (definition + 2 reuse sites) plus the candidate-pass use
- [ ] `git diff 12f08d6..HEAD -- lib/nema/indexer.mli` is empty
- [ ] `git status --porcelain` shows only `lib/nema/indexer.ml` modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- The excerpts in "Current state" do not match the live `lib/nema/indexer.ml`
  (the file drifted since this plan was written).
- Any existing test fails after Step 3 — especially the freshness, reconcile,
  or parse-error index tests. A failure means the cache changed observable
  behavior; report the failing test rather than adjusting test expectations.
- The change appears to require editing `index_file` or `indexer.mli`, or any
  file outside `lib/nema/indexer.ml`.
- You find that the candidate pass and the index passes are called with
  different `path` strings for the same file (which would make the cache miss);
  report this rather than normalizing paths speculatively.

## Maintenance notes

- For the reviewer: confirm the cache key (`path`) is the same string in the
  candidate pass, main pass, and reconcile pass — all three iterate paths
  derived from the same `files` list, so they match today. If a future change
  canonicalizes paths in one pass but not another, the cache will silently miss
  (correct, just slower) — keep the keys consistent.
- Deliberately out of scope and worth a follow-up: `Vault.walk_files` reads each
  file in full to UTF-8-validate it and discards the bytes, and `fresh` reads
  the source again for hashing. Folding those reads into one read per file is a
  larger change with its own skip-semantics (`inv-f4dv`) and was left out here.
- The cache holds every file's source + AST in memory for the run. For a vault
  near the 10 MB-per-file ceiling (`inv-f5ew`) with many files this raises peak
  memory; acceptable for a short-lived CLI (`inv-o7vd`) but note it if vault
  sizes grow.
