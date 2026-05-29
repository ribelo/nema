---
id: indago-xuc
title: Vault, config, and lifecycle
status: closed
priority: 2
issue_type: epic
created_at: 2026-05-27T14:01:52.661Z
created_by: backlog
updated_at: 2026-05-28T22:18:01.145Z
closed_at: 2026-05-28T22:18:01.145Z
close_reason: Epic complete — lib/indago/vault implements walk-up discovery,
  --vault/--global resolution, file scope walker (inv-f1as–inv-f6fx), global
  root in XDG; lib/indago/config implements layered config loading (per-vault
  over global over defaults per inv-vx4h) with embedding_model and
  embedding_dimensions. Schema-mismatch enforcement lives in lib/indago/db
  (Db.open_vault) per inv-g0al.
dependencies:
  - issue_id: indago-xuc
    depends_on_id: indago-ol2
    type: parent-child
    created_at: 2026-05-27T14:02:08.044Z
    created_by: backlog
---

# Vault, config, and lifecycle

## description

Everything about discovering, initializing, and configuring a vault. Walk-up + global fallback discovery (inv-vp2m, inv-vg9c). The .indago/ marker (inv-v4bz). XDG paths for global config and data (inv-vu6f, inv-vn5d). Repo-root marker pointing to subdir vault (inv-vw3g). Per-vault config layered over global, falling through to compiled defaults (inv-vx4h). Schema-version Meta row enforcement on connection open (inv-g0al). File scope rules (entire File scope section in invariants.md).

## design

Workstream blocked on parser only for shared types like Position. The Eta LadybugDB binding is required for schema-version enforcement; until it lands, this epic can deliver the discovery/config layers as pure OCaml. Tasks decompose during refinement, after parser is far enough along to inform the shared types.

## acceptance criteria

indago init creates .indago/ at the chosen vault root with the canonical schema (all node tables, all rel tables, all extensions loaded — see Graph schema invariants). Walk-up discovery finds the local vault from any cwd inside it. Global fallback engages when no local vault is found. --vault and --global flags override discovery as specified. Config layering loads per-vault over global over defaults, key by key. Schema-version mismatch on open fails loudly per inv-g0al. File scope (inv-f1as through inv-f6fx) is honored by the walker.
