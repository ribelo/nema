---
id: indago-73j
title: "D4: Indexer structural phase — single file"
status: closed
priority: 2
issue_type: task
created_at: 2026-05-28T14:38:31.470Z
created_by: backlog
updated_at: 2026-05-28T22:16:32.179Z
closed_at: 2026-05-28T22:16:32.179Z
close_reason: D4 done — Indexer.index_file produces transactional
  Note/Section/Block/Tag rows and link edges with ghost-node creation;
  idempotent.
dependencies:
  - issue_id: indago-73j
    depends_on_id: indago-1tn
    type: blocks
    created_at: 2026-05-28T14:38:54.731Z
    created_by: backlog
  - issue_id: indago-73j
    depends_on_id: indago-rx1
    type: parent-child
    created_at: 2026-05-28T14:39:00.157Z
    created_by: backlog
---

# D4: Indexer structural phase — single file

## description

Given a Connection.t, vault root, and a file path, parse the file and write all structural rows in a single transaction per inv-i9dl: Note row, all Sections (including synthetic level-0 per inv-g0am), Blocks with ^id, Tag rows + edges (frontmatter + inline distinguished by source per inv-g0ai), all link edges with wikilink resolution per inv-l1qy/l2rz/l3sa/l4tb/l5uc, ghost Note creation for unresolved targets per inv-g8ow/g9px. Idempotent: re-indexing the same file replaces the file's rows in-place.

## design

Create lib/indago/indexer.{ml,mli}. Public surface: val index_file : Connection.t -> vault_root:string -> path:string -> (unit, error) Effect.t. Implementation reads file via In_channel, parses via Indago.Parser.parse, then within Db.with_transaction: (1) compute Note.id per inv-g0ad, content_hash, mtime, frontmatter+inline_fields JSON; (2) DELETE existing Note + cascading rows for that id (or MERGE with replace semantics); (3) MERGE Note row with all typed columns; (4) walk blocks emitting Section rows (heading-section grouping, plus one synthetic level-0 per inv-g0am), Block rows (only blocks carrying ^id), Tag rows + Tagged edges; (5) collect all wikilinks and embeds, resolve each per inv-l1qy/l2rz, MERGE links_to/embeds/links_to_section/links_to_block edges, MERGE ghost Notes (state='unresolved') for unresolved targets; (6) MERGE has_section/has_block/parent_section structural edges. Effect.t boundary because we do file I/O and DB I/O. Each Cypher statement uses parameters; never string-interpolate user content.

## acceptance criteria

index_file on a fixture file produces correct Note, Section, Block, Tag, and edge rows per the Graph schema invariants. Synthetic level-0 Section appears for headingless and pre-heading content per inv-g0am. Wikilinks to non-existent targets create ghost Note rows with state='unresolved' per inv-g9px. Re-indexing the same file is idempotent. Per-file failure inside the transaction rolls back leaving the DB unchanged. A test fixture vault with cross-file wikilinks indexes correctly. dune runtest passes.
