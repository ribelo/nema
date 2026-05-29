# 0001 — Use cmdliner for CLI argument parsing

- Status: accepted
- Date: 2026-05-27
- Touches: inv-o6uc (exit codes), indago-afj (Output and CLI ergonomics)

## Context

Indago needs an argv parser. The full verb surface as currently planned:
`init`, `index`, `search`, `graph` (with sub-verbs), `note new`,
`parse`, `doctor`, plus cross-cutting flags like `--vault PATH`, `--global`,
`--json`, `--pretty`, `--input-type`. That's roughly ten verbs, several
sub-verbs, and a dozen flags.

The repo's stated stance is "use as few libraries as we reasonably can"
and "we'd rather write parsers ourselves than pull in OCaml Angstrom".
This rule clearly applies to *domain* parsers (markdown, frontmatter,
YAML), where we're hand-rolling. For *glue* code like argv parsing, the
rule still applies but with less weight.

Two real choices: cmdliner (de facto standard, ~5,200 LOC excluding its
standalone tool, gives manpages + completions + polished help formatting
for free) or hand-rolled in `lib/indago/cli.ml` (~400-600 LOC for verb
dispatch + flags + basic --help, no manpages, no completions).

## Decision

Indago uses cmdliner for argv parsing and verb dispatch.

The CLI scaffold lives in `bin/indago/main.ml` as a `Cmd.group` named
`indago` dispatching to sub-commands. Cross-cutting flags (`--json`,
`--pretty`, `--vault`, `--global`) are defined as cmdliner Terms shared
across verbs. Each verb's body consumes parsed values, invokes library
code in `lib/indago/`, and exits via `Output.Exit.exit_with`.

## Consequences

- One additional opam dependency. cmdliner is mature, widely used,
  actively maintained, and compatible with current OCaml.
- `indago --help`, `indago parse --help`, manpages, and shell
  completions come for free as the verb surface grows.
- We do not own the argv parser. Bug fixes for argv parsing happen
  upstream rather than in our codebase.
- Domain parsers (markdown, frontmatter, eventually TOML config) remain
  hand-rolled per the original stance. The cmdliner choice does not
  change that boundary.
- Hand-rolling later if requirements diverge from cmdliner is a
  contained refactor — verb dispatch is the only consumer.

## Alternatives considered

**Hand-rolled CLI parser** in `lib/indago/cli.ml`. ~400-600 LOC for verb
dispatch + flag parsing + basic `--help`. Zero deps. Rejected because
the polish floor cmdliner provides (formatted help, manpages, bash/zsh
completions, structured errors on unknown flags) is real ergonomic value
that we'd reproduce poorly or skip entirely. The ~5K lines we don't
write are not lines worth writing for glue.

**Defer the choice; raw `Sys.argv` for now**. Defensible for a
single-verb tool; not for ten verbs with sub-verbs. The first time we
add a second verb, we'd need an arg-parsing layer anyway, and ad-hoc
`Sys.argv` tweaking before that point produces code we'd then delete.
Rejected per the "no migration paths" engineering rule.

**A minimal third-party arg lib (minicli, etc.)**. Smaller surface than
cmdliner; lower polish; less idiomatic in the OCaml ecosystem.
Rejected as the worst of both worlds: still a dep, but without
cmdliner's payoff.
