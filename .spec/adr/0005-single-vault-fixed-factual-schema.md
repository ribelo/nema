# 0005 — Single Vault fixed factual schema

- Status: accepted
- Date: 2026-07-19
- Touches: inv-ufrn, inv-b6lu, inv-uk39, inv-bn80
- Supersedes: ADR-0002, ADR-0003, ADR-0004

## Context

Early design explored configured note kinds, frontmatter-declared relations,
multi-workspace corpora, and a config-derived graph schema. V1 of the
knowledge service rejects that product surface: one Vault, one Service, one
fixed factual Ladybug schema, query-only operation.

## Decision

Nema V1 exposes exactly one configured Vault through one persistent Service.
The physical graph schema is fixed and domain-agnostic (Document, Section,
Block, Property, Reference, Tag, OpaqueContent, SearchChunk, EmbeddingCache,
Meta). Frontmatter `kind`/`type` values are ordinary Properties. There is no
workspace concept, no per-kind schema configuration, and no note-authoring
API in V1.

## Consequences

- Configuration shrinks to Vault path, loopback bind, and embedding settings.
- Graph/Cypher callers depend on a stable physical schema rather than
  generated relation tables.
- Applications own note authoring, multi-vault orchestration, and domain
  validation outside Nema.
- ADRs 0002–0004 are historical only and must not guide new code.

## Alternatives considered

**Configured kinds and relations (ADR-0002/0004).** Rejected for V1: they
couple the database shape to user config and reintroduce migration paths the
invariants forbid.

**Multiple workspaces/sources (ADR-0003).** Rejected for V1: the Service owns
exactly one Vault; multi-corpus product needs belong above Nema.
