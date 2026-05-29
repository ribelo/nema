---
id: indago-hna
title: CLI scaffold and `indago parse FILE` verb
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T21:27:22.936Z
created_by: backlog
updated_at: 2026-05-28T22:18:01.145Z
closed_at: 2026-05-28T22:18:01.145Z
close_reason: Done — indago parse FILE verb wired in bin/indago/main.ml with
  --json/--pretty flags.
dependencies:
  - issue_id: indago-hna
    depends_on_id: indago-n9u
    type: blocks
    created_at: 2026-05-27T21:27:31.679Z
    created_by: backlog
  - issue_id: indago-hna
    depends_on_id: indago-afj
    type: parent-child
    created_at: 2026-05-27T21:27:31.880Z
    created_by: backlog
  - issue_id: indago-hna
    depends_on_id: indago-52u
    type: blocks
    created_at: 2026-05-27T21:27:31.981Z
    created_by: backlog
---

# CLI scaffold and `indago parse FILE` verb

## description

First user-visible verb plus the cmdliner-based dispatch scaffold every later verb hooks into. `indago parse FILE` reads a markdown file, parses it, emits the AST as JSON to stdout. Establishes the CLI conventions (verb dispatch, --help formatting, --json/--pretty flags, exit-code mapping).

## design

Add cmdliner as a dependency in dune-project (regenerate indago.opam). Restructure bin/indago/main.ml around cmdliner: a top-level Cmd.group named "indago" that dispatches to sub-commands. First sub-command: `indago parse FILE` with required positional FILE arg, optional --json and --pretty flags forwarded to Output.Mode.resolve. The verb body: read FILE via In_channel, run Indago.Parser.parse on the contents, on Ok emit Json_view.of_document via Output.Json.to_string in resolved mode and exit Ok; on Error emit a structured stderr error and exit Usage_error. File-read errors map to Internal_error. bin/indago/dune adds cmdliner to libraries. The cmdliner integration also wires a top-level --version flag and a `man-pages` doc section so --help is informative.

## acceptance criteria

`dune exec indago -- parse path/to/note.md` reads the file, parses it, and emits the AST as JSON to stdout. `dune exec indago -- parse path/to/note.md | jq` produces valid JSON when stdout is piped. `dune exec indago -- parse --pretty path/to/note.md` emits pretty-printed JSON regardless of TTY. `dune exec indago -- parse missing.md` exits with code 70 and writes a structured stderr error. `dune exec indago -- parse --help` shows usage. `dune exec indago -- --help` lists sub-commands. dune build and dune runtest pass.
