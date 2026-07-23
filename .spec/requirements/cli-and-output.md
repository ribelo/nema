---
kind: requirement
tags: [cli, output]
---
# CLI and output

## Intent
The CLI is a thin client that renders the service's responses. It obtains all
index data over HTTP and never opens the database. Its output contract keeps
results on stdout (machine-readable when piped, human-readable at a TTY) and
everything else on stderr, so it composes cleanly in pipelines and with agents.
Every invocation targets the running Service's one configured Vault; command
location and per-command selection never change that target.

## Requirements
- The CLI shall obtain all index data from the service over HTTP and shall not open the database. ^cli-o0qw
- When `nema sync` is invoked, the CLI shall submit an asynchronous `POST /sync` request to the Service. ^cli-y8hl
- When `nema rebuild` is invoked, the CLI shall submit an asynchronous `POST /rebuild` request to the Service. ^cli-rbld
- When `nema sync` or `nema rebuild` is accepted, the CLI shall print one acceptance record containing `kind`, `id`, and `state`, and shall exit `0` without waiting for completion. ^cli-acc1
- When `nema sync status ID` is invoked, the CLI shall retrieve and render the natural Sync-status result for `ID`. ^cli-ssts
- When `nema rebuild status ID` is invoked, the CLI shall retrieve and render the natural Rebuild-status result for `ID`. ^cli-rsts
- When `nema parse FILE` is invoked, the CLI shall parse the specified file locally without contacting the Service or opening the database. ^cli-loq4
- When `nema note show REF` is invoked, the CLI shall obtain the Vault file from the Service over HTTP rather than read it locally. ^cli-whkb
- When an HTTP query endpoint returns a JSON array, the CLI shall render each array element as one logical output record. ^cli-arry
- The CLI shall target only the running Service's configured Vault regardless of the client's current working directory. ^cli-67qp
- The CLI shall not expose `--workspace`, `--global`, or any other per-command Vault-selection option. ^cli-si9j
- While stdout is not a TTY, the CLI shall emit JSONL with one record per line; while stdout is a TTY, it shall emit human-readable output. ^cli-qs5c
- The `--json` flag shall force JSONL and the `--pretty` flag shall force human-readable output regardless of TTY. ^cli-ac92
- The CLI shall write results to stdout and shall write logs, warnings, and errors to stderr. ^cli-7nwy
- For a valid common Service error, the CLI shall preserve its error code and details on stderr; with `--json`, it shall emit the complete common error envelope rather than flattening it to the message. ^cli-err1
- The CLI shall exit `0` for success; `64` for `invalid_request`, `not_found`, `ambiguous_reference`, or `cypher_not_read_only`; `65` for `embedding_incomplete` or `rebuild_required`; `69` for a connection failure, `embedding_provider_unavailable`, `rebuild_in_progress`, `service_unavailable`, or `cypher_timeout`; and `70` for `internal_error` or an invalid or unrecognized Service response. ^cli-hmti
