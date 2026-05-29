---
id: indago-eif
title: "Parser T2: Frontmatter parser (YAML subset → JSON-equivalent value)"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-27T13:53:51.586Z
created_by: backlog
updated_at: 2026-05-27T21:16:38.154Z
closed_at: 2026-05-27T21:16:38.154Z
close_reason: Parser T2 done — Frontmatter YAML subset parser in lib/indago/frontmatter.
dependencies:
  - issue_id: indago-eif
    depends_on_id: indago-8we
    type: parent-child
    created_at: 2026-05-27T13:56:32.535Z
    created_by: backlog
  - issue_id: indago-eif
    depends_on_id: indago-26m
    type: blocks
    created_at: 2026-05-27T13:57:06.792Z
    created_by: backlog
---

# Parser T2: Frontmatter parser (YAML subset → JSON-equivalent value)

## description

Frontmatter is a YAML block delimited by --- at file start. Per inv-p6fn we accept any structure that round-trips through JSON: scalars, ISO dates, lists, nested objects. We write our own YAML-subset parser; no external library.

## design

Create lib/indago/frontmatter.{ml,mli}. Public type: type value = Null | Bool of bool | Int of int | Float of float | String of string | Date of string | List of value list | Object of (string * value) list. Top-level type t = value (always Object at root). Public function val of_string : string -> (t, Parse_error.t) result. Reject anchors/aliases/explicit YAML tags with a parse error pointing at the byte range. Support: indent-based block style for lists and objects, flow style ([1, 2, 3] and {k: v}), single- and double-quoted strings, unquoted scalars including ISO dates (YYYY-MM-DD recognized as Date), booleans (true/false/yes/no per YAML 1.2), integers, floats, null/~. No dependency on Ast or Parser modules; only depends on Parse_error from T1.

## acceptance criteria

Frontmatter.of_string parses scalars, ISO dates, quoted and unquoted strings, block and flow lists, block and flow nested objects, booleans, integers, floats, null. Invalid YAML (anchors, aliases, tags, malformed indent) returns Parse_error with accurate byte position. Test fixture lib/indago/test/fixtures/frontmatter/ covers each supported shape; every case parses to the expected value. dune runtest passes.
