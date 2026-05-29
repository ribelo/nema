---
id: indago-n9u
title: "Output module: TTY-aware JSON, stderr, exit codes"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T21:27:22.709Z
created_by: backlog
updated_at: 2026-05-28T22:18:01.145Z
closed_at: 2026-05-28T22:18:01.145Z
close_reason: Done — lib/indago/output module exists with TTY-aware emission,
  JSONL serializer, exit-code helpers, structured stderr; consumed by
  init/index/parse/new verbs.
dependencies:
  - issue_id: indago-n9u
    depends_on_id: indago-afj
    type: parent-child
    created_at: 2026-05-27T21:27:31.780Z
    created_by: backlog
---

# Output module: TTY-aware JSON, stderr, exit codes

## description

Foundational output module that every CLI verb uses. Provides TTY-aware emission per inv-o1px (JSONL when stdout is not a TTY, pretty when it is), force flags --json/--pretty per inv-o2qy, structured stderr logging per inv-o3rz/inv-o5tb, and exit-code helpers per inv-o6uc. Touches: lib/indago/output.{ml,mli}, lib/indago/dune.

## design

Create lib/indago/output.{ml,mli}. Submodules: Output.Json (hand-rolled JSON value type: type t = Null | Bool of bool | Int of int | Float of float | String of string | List of t list | Object of (string * t) list, with val to_string : ?pretty:bool -> t -> string and proper escaping). Output.Tty (val stdout_is_tty : unit -> bool). Output.Mode (type t = Pretty | Compact, val resolve : json:bool option -> pretty:bool option -> unit -> t — based on --json/--pretty flags and TTY). Output.Stderr (val warn : string -> unit, val error : string -> unit, both writing structured one-record-per-line JSON to stderr with a level field, message, and timestamp). Output.Exit (type t = Ok | Usage_error | Internal_error, val code : t -> int returning 0/64/70 per inv-o6uc, val exit_with : t -> 'a). No external deps for this module.

## acceptance criteria

lib/indago/output.{ml,mli} exists. Output.Json round-trips a representative value through to_string and back through a hand-written parse-or-equivalent test (not required to parse JSON; the test compares the to_string output against a known expected string). Pretty and compact modes produce stable output. Output.Tty.stdout_is_tty returns the right answer when stdout is/isn't a terminal (testable via Unix.isatty). Output.Stderr writes one-line JSON records to file descriptor 2 with level/message/timestamp keys. Output.Exit.code returns the documented integers. dune build and dune runtest pass.
