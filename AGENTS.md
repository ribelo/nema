# Nema

Markdown parser and query engine for linked notes. Latin for *investigation*.

## Project Structure & Module Organization

Nema is an OCaml 5 library + CLI built with Dune. Public library code lives
in `lib/nema/`; the CLI entry point lives in `bin/nema/`. Each exported
module has a paired implementation and interface (`parser.ml` and
`parser.mli`).

Planned core modules in `lib/nema/`: `Position` (source spans), `Ast` (AST
types), `Frontmatter` (YAML extraction), `Parser` (markdown → AST),
`Document` (top-level parsed file), `Vault` (filesystem walking),
`Index` (LadybugDB indexer), `Query` (search + graph traversal).

Tests live in `lib/nema/test/`. Research experiments live under
`scratch/`; keep them out of the published library unless deliberately
promoted. Generated artifacts belong in `_build/` and local switches in
`_opam/`.

## Reference Code

Use the local `.reference/` directories before inventing patterns from
scratch. Treat them as prior art, not dependencies.

- [.reference/qmd](.reference/qmd) — Reference for search/query semantics:
  BM25, vector search, collection management, CLI ergonomics. Nema borrows
  the *query model*, not the TypeScript implementation.
- [.reference/markdown-oxide](.reference/markdown-oxide) — Reference for
  Obsidian-compatible markdown parsing: wikilinks, frontmatter, tags, block
  references, callouts, and embedded content. Rust implementation of the
  LSP; study its parser and AST types.
- [.reference/eta](.reference/eta) — Eta is Nema's application framework.
  Use it for: effect types, runtime, error handling, resource management,
  scheduling, and Eio integration. Also the local OCaml style reference
  for Dune/package structure, Alcotest usage, and idiomatic OxCaml.

## Build, Test, and Development Commands

```sh
# Nix (recommended)
nix develop -c dune build
nix develop -c dune runtest --force

# Local (OxCaml switch already configured)
OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune build
OPAMROOT=$HOME/.cache/opam opam exec --switch 5.2.0+ox -- dune runtest
```

Use `deon exec` only inside the Nix development environment, for example
`nix develop -c deon exec ...`.

The package requires OCaml `>= 5.1`, Dune, and Alcotest.

## Coding Style & Naming Conventions

Follow existing OCaml style: two-space indentation, concise helper names,
and pipelines where they improve readability. Keep public APIs in `.mli`
files and avoid widening exported types accidentally. Use lowercase
snake_case for values, PascalCase for modules.

There is no repository formatter configuration at the moment. Match nearby
code and run Dune before submitting changes.

## Testing Guidelines

Tests use Alcotest. Add focused `let test_* ()` functions in
`lib/nema/test/test_nema.ml`, then register them in the suite in
that file.

For parser tests: cover both valid and malformed markdown inputs. Test
roundtrip where possible (parse → emit → parse should be stable). Cover
edge cases in wikilink parsing (nested brackets, pipes, anchors, headings).

Run `dune runtest --force` before handing off changes.

## Engineering Rules

Keep solutions boring, explicit, and easy to edit.

- **Churn is not a design objection.** Change volume and migration effort are
  never reasons to keep a stale code path. The cost of maintaining dead or
  transitional code always exceeds the one-time cost of updating callers.
- **No fallback logic, compatibility shims, or silent defaults.** Every code
  path serves the current contract. If a signature changes, update all callers
  or delete the old signature entirely.
- **No upgrade/migration paths in code. Break loudly and clearly.** Delete old
  paths instead of deprecating them. Product code must not be aware that old
  legacy schema/code/functionality ever existed. When a contract changes,
  delete the old path completely instead of adding import, cutover, fallback,
  compatibility, or translation logic. If stale legacy state is encountered,
  fail loudly and tell the operator to delete/recreate it rather than teaching
  the runtime how to understand it.
- **Model illegal states so they cannot exist.** Prefer compile-time rejection
  via OCaml's type system (sum types, GADTs where they earn it, abstract
  types in `.mli` files). At runtime, fail clearly rather than no-op,
  default, or skip.
- **Validate hard at the boundary and fail fast on bad external data.** File
  contents, frontmatter, config, network responses, and database rows are not
  trusted until parsed and checked.
- **Never silently skip, filter, patch around, or swallow errors.** If
  indexing one file fails, log the structured error to stderr and move on;
  never pretend it succeeded. Errors that no caller can act on still get
  logged.
- **Use structured errors and actionable logs.** A log line should explain
  what happened, why, and what an operator can do about it.
- **OpenTelemetry traces and logs are the first debugging source.** When an
  error is reported or behavior is unclear, inspect OTel output before
  inferring from terminal symptoms or code reading alone. Nema emits traces
  through Eta's `eta_otel`.
- **Inn is the standard local OTel debugging tool.** Use `inn status`,
  `inn services`, `inn logs`, `inn traces`, `inn trace <trace-id>`,
  `inn trace-logs <trace-id>`, `inn span <span-id>`,
  `inn span-logs <span-id>`, `inn search-logs`, `inn search-spans`, and
  `inn instructions` to inspect recent runtime evidence. Inn is
  cwd-independent, so it does not need to be run from the repo root.
- **Keep runtime paths observable:** meaningful spans, structured log fields,
  and enough context in each event to explain a failure without reproducing
  it interactively.
- **Avoid clever abstractions and type tricks** unless they clearly reduce
  complexity. Deep functor towers, ppx hackery, and GADT pyrotechnics need to
  pay for themselves in deleted code or eliminated bug classes.

## Commit Guidelines

Use conventional-style commits: `feat:`, `fix:`, `refactor:`, `test:`,
`docs:`. Keep commit subjects imperative, specific, and scoped to the
change.

## Eta Framework

Nema is built on **Eta**. Use Eta for:

- Typed failures via `Effect` and `Exit`
- Resource scoping and lifecycle via `Resource`
- Scheduling and retry via `Schedule`
- Concurrency via `Effect.all`, `Effect.par`, `Effect.race`
- Runtime management via `Runtime`
- Eio integration for I/O

When Nema needs I/O, concurrency, or error handling, reach for Eta
first. Do not reinvent what Eta provides.

**Use Effect/Eta as the control plane, not the hot loop.**
`Effect.t` is reserved for things that genuinely have effects: I/O, DB,
embeddings, time, randomness. Pure code (parsing, AST transformations,
ranking math) returns plain types or `result`. The I/O boundary lifts pure
results into `Effect.t`. Wrapping pure functions in `Effect.t` for uniformity
dilutes the type's meaning and adds allocation in hot paths.

## Specification

The authoritative design specification lives in [.spec/](.spec/):

- [.spec/invariants.md](.spec/invariants.md) — stable design invariants,
  each with a short stable ID. Read this before making non-trivial design
  changes; update it when invariants change.
- [.spec/adr/](.spec/adr/) — architecture decision records for changes
  large enough to warrant explicit rationale.

When behavior conflicts with an invariant, either the code is wrong or the
invariant is wrong. Resolve by editing one of them in the same change.

## Agent-Specific Instructions

Nema is a **parser and query library**, not an application. It does not
edit notes, render UI, or manage file I/O beyond reading markdown content
into memory. Preserve that boundary: the library parses markdown into an
AST and provides query/traversal over it. Applications own the I/O,
presentation, and state management.

Do not add dependencies speculatively. Start with `ocaml`, `dune`,
`alcotest`, and `eta`. Add parsing, YAML, or indexing libraries only when
the first buildable scaffold exists and domain implementation begins.
