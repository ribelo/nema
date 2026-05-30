---
id: indago-mf2
title: "Q2: backlinks on search hits (always-on, capped)"
status: open
priority: 1
issue_type: task
created_at: 2026-05-30T00:09:20.278Z
created_by: backlog
updated_at: 2026-05-30T00:09:27.001Z
dependencies:
  - issue_id: indago-mf2
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-30T00:09:27.001Z
    created_by: backlog
---

# Q2: backlinks on search hits (always-on, capped)

## description

Today, `indago search/vsearch/query` returns ranked Section hits with section + parent-note metadata. Agents have to make a follow-up `indago graph backlinks <note_id>` call per hit they want context on, costing N round-trips and forcing the agent to manage state across calls. Including a small capped slice of backlinks directly on each hit gives agents the graph context they need to triage results without follow-up calls.

## design

Extend Search.hit type in lib/indago/search.ml with `backlinks : (string * string) list` field — list of (note_id, note_title) pairs from the parent Note's incoming LinksTo and Embeds edges. Cap default = 5, configurable via Config.search_backlinks_cap (loaded with the same global+vault layering per inv-vx4h, default 5). Hydration: extend Search.hydrate_hit to issue one extra parameterized Cypher `MATCH (src:Note)-[r:LinksTo|Embeds]->(dst:Note {id: $note_id}) RETURN src.id, src.title ORDER BY src.title ASC LIMIT $cap` per resolved hit. Order by src.title ASC for determinism per inv-s5fn. Output: search/vsearch/query JSONL records gain a `backlinks` field with `[{"note_id":..., "note_title":...}]`. TTY mode renders backlinks as a small bullet list under each hit. Empty list when no backlinks. New invariants pin the field shape and ordering.

## acceptance criteria

`indago query "parser" --json` includes a `backlinks` field on every hit, capped at 5 (or Config.search_backlinks_cap). Backlinks are ordered alphabetically by note_title; identical input yields byte-identical output (inv-s5fn). A note with no backlinks emits `"backlinks": []`, not absent. The cap is configurable per vault via `search.backlinks_cap` in .indago/config.toml and falls through to global+default (inv-vx4h). search, vsearch, and query verbs all expose the field. TTY rendering shows backlinks compactly under each hit. dune build and dune runtest pass.
