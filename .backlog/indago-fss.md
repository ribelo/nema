---
id: indago-fss
title: "G2: indago graph SUB ARGS CLI verb"
status: open
priority: 2
issue_type: task
created_at: 2026-05-28T23:11:36.811Z
created_by: backlog
updated_at: 2026-05-28T23:11:51.888Z
dependencies:
  - issue_id: indago-fss
    depends_on_id: indago-7ls
    type: blocks
    created_at: 2026-05-28T23:11:51.384Z
    created_by: backlog
  - issue_id: indago-fss
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:51.888Z
    created_by: backlog
---

# G2: indago graph SUB ARGS CLI verb

## description

Sub-verb dispatcher exposing G1's graph helpers as CLI commands. Resolves vault, opens connection, runs the requested subcommand, emits JSONL records.

## design

Add a cmdliner sub-group in bin/indago/main.ml: indago graph. Sub-commands: links NOTE_ID, backlinks NOTE_ID, tagged TAG, orphans, neighborhood NOTE_ID --depth N. Each resolves vault via the shared Vault.resolve module, calls Db.open_vault (Schema_mismatch → Usage_error), invokes the matching Graph_query function, emits one JSONL record per result row via Output.Json. Records carry a "kind" discriminator matching the subcommand ("link", "backlink", "tagged", "orphan", "neighbor"). Cross-cutting flags: --vault PATH, --global, --json/--pretty. Empty result sets are not errors; verb exits Ok with no stdout output.

## acceptance criteria

dune exec indago -- graph links NOTE returns links from the given note. dune exec indago -- graph backlinks NOTE returns backlinks. dune exec indago -- graph tagged TAG returns notes tagged. dune exec indago -- graph orphans returns notes with no edges. dune exec indago -- graph neighborhood NOTE --depth 2 returns reachable notes within 2 hops. All sub-verbs honor --json/--pretty and TTY-aware output. Schema mismatch exits 64. Missing note_id is not an error — it returns empty results. dune build + dune runtest pass.
