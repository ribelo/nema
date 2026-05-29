---
id: indago-v0i
title: "D3: `indago init [PATH]` verb"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-28T14:37:57.973Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D3 done — indago init verb resolves vault, bootstraps schema,
  holds flock; CLI smoke init=0 passes.
dependencies:
  - issue_id: indago-v0i
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:53.292Z
    created_by: backlog
  - issue_id: indago-v0i
    depends_on_id: indago-xuc
    type: blocks
    created_at: 2026-05-28T14:38:54.005Z
    created_by: backlog
  - issue_id: indago-v0i
    depends_on_id: indago-1tn
    type: blocks
    created_at: 2026-05-28T14:39:00.257Z
    created_by: backlog
---

# D3: `indago init [PATH]` verb

## description

User-facing init command. Resolves a vault root (--vault PATH | positional PATH | --global | cwd), creates .indago/ if absent, opens a fresh DB via Db.open_fresh with the configured embedding_dimensions, prints the absolute .indago/ path. Honors --global per inv-vj1t and the repo-root subdir-vault marker per inv-vw3g. Acquires the vault flock per inv-iaem during bootstrap.

## design

cmdliner sub-command in bin/indago/main.ml. Reads --vault PATH or --global flag or positional PATH or cwd via the vault-resolution module from indago-xuc. Reads embedding.dimensions from the layered config loader (also from indago-xuc). Creates <vault>/.indago/ via Sys.mkdir. Acquires <vault>/.indago/lock via flock for the bootstrap. Calls Db.open_fresh, then closes the connection. Writes a tiny .indago/README.md noting what's in the directory. Prints absolute .indago/ path to stdout, exits Ok. Re-running on an existing initialized vault is an error (Usage_error: 'vault already initialized at <path>; delete .indago/ to recreate'). Refuse if the resolved path lies outside the cwd subtree without --vault or --global being explicit.

## acceptance criteria

dune exec indago -- init in an empty dir creates ./.indago/ with the canonical schema and the Meta row. dune exec indago -- init /some/path creates /some/path/.indago/. dune exec indago -- init --global creates the XDG-located global vault. Re-running init exits Usage_error with the documented message. Concurrent inits fail loudly per inv-iaem. dune build + dune runtest pass.
