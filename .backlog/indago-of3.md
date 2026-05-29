---
id: indago-of3
title: "D1: Schema definition (DDL as data)"
status: closed
priority: 1
issue_type: task
created_at: 2026-05-28T14:37:59.114Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D1 done — lib/indago/schema implements the canonical DDL with
  embedding_dimensions parameter.
dependencies:
  - issue_id: indago-of3
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:38:57.331Z
    created_by: backlog
---

# D1: Schema definition (DDL as data)

## description

Capture Indago's canonical LadybugDB schema as an OCaml value: every CREATE NODE TABLE per inv-g0ac/g0ae/g0ag/g0ah/g0al, every CREATE REL TABLE per inv-g0ai, the FTS BM25 index on Section.text, and the HNSW vector index on Section.embedding per inv-i7bj. Pure data module; no DB access. The bootstrap verb (D3) consumes this.

## design

Create lib/indago/schema.{ml,mli}. Public surface: type table_def with fields name (string), columns ((string * string) list), primary_key (string option) for node tables and source/target/properties for rel tables. type index_def with create_call (string) and args. val node_tables : table_def list, val rel_tables : table_def list per inv-g0ai. val ddl : embedding_dimensions:int -> string list returning the ordered Cypher statements: CREATE NODE TABLE Note (...), Section (... embedding FLOAT[<dim>] ...), Block, Tag, Meta; CREATE REL TABLE LinksTo, Embeds, LinksToSection, LinksToBlock, Tagged (with source STRING), HasSection, HasBlock, ParentSection; CALL CREATE_FTS_INDEX('Section', 'fts_section_text', ['text']); CALL CREATE_VECTOR_INDEX('Section', 'hnsw_section_embedding', 'embedding', ...). val schema_version : int — the compiled schema version constant referenced by inv-g0al. Function is deterministic.

## acceptance criteria

Schema.ddl returns the complete list of Cypher statements needed to bootstrap a fresh vault per the Graph schema invariants. Every node table and rel table from inv-g0ai appears in the right order (referenced rel tables come after their endpoint node tables). embedding_dimensions parameter is interpolated into the Section.embedding column type. Schema.schema_version is a positive integer constant. A unit test asserts the output's structural invariants (count of CREATE NODE TABLE, count of CREATE REL TABLE, presence of FTS and HNSW index calls). dune runtest passes.
