---
id: indago-ol2
title: Indago v1 — Obsidian-compatible PKM CLI with graph, FTS, and vector search
status: open
priority: 2
issue_type: epic
created_at: 2026-05-27T13:43:01.608Z
created_by: backlog
updated_at: 2026-05-28T22:24:32.825Z
---

# Indago v1 — Obsidian-compatible PKM CLI with graph, FTS, and vector search

## description

Indago is a personal knowledge management tool combining Obsidian-style markdown parsing, LadybugDB-backed graph + BM25 + HNSW vector search, and Eta-mediated embeddings. Local-by-default with global vault fallback (npm -g style); .indago/ directory as the vault marker; Zettelkasten-friendly defaults. Source of truth is markdown files on disk; the database is a derived index. Indago performs no LLM calls; callers consume search/graph results and synthesize themselves. Single CLI for searching/creating/traversing notes across local repo vaults and a single global vault. The full design contract lives in .spec/invariants.md; this epic exists to track the umbrella deliverable and house the workstream sub-epics.

## design

Five workstreams: (1) markdown parser, (2) vault and config lifecycle, (3) LadybugDB schema and indexer pipeline, (4) search and graph CLI verbs, (5) note creation, plus the output and CLI ergonomics cross-cut. Eta provides the LadybugDB binding and embedding provider; Indago consumes them. Indago does not consume an LLM provider and never makes LLM calls. Parser is pure OCaml with no Eta surface and starts first since everything else depends on it.

## acceptance criteria

indago init creates a vault with the schema and extensions in .spec/invariants.md. indago index indexes the vault structurally and embeds sections via the two-phase pipeline. indago search returns RRF-fused BM25+vector hits and indago graph exposes pure graph traversals. indago note new creates a Zettelkasten note with auto-aliases. Vault discovery (walk-up plus global fallback) works. Every invariant in .spec/invariants.md holds in the running system. dune build and dune runtest both pass.
