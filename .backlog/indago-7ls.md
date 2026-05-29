---
id: indago-7ls
title: "G1: Graph query module"
status: open
priority: 2
issue_type: task
created_at: 2026-05-28T23:11:36.912Z
created_by: backlog
updated_at: 2026-05-28T23:11:51.182Z
dependencies:
  - issue_id: indago-7ls
    depends_on_id: indago-vu9
    type: parent-child
    created_at: 2026-05-28T23:11:51.182Z
    created_by: backlog
---

# G1: Graph query module

## description

Pure-Cypher graph traversal helpers: links, backlinks, tagged, orphans, neighborhood. No embeddings, no LLM (inv-s4em). Each helper returns typed records; the verb wraps them for output.

## design

Add lib/indago/graph_query.{ml,mli}. Public surface: val links : Db.Connection.t -> note_id:string -> ((string * string) list, error) result returning (target_note_id, edge_kind) where edge_kind is "links_to"|"embeds"|"links_to_section"|"links_to_block". val backlinks : Db.Connection.t -> note_id:string -> ((string * string) list, error) result returning (source_note_id, edge_kind). val tagged : Db.Connection.t -> tag:string -> (string list, error) result returning note_ids tagged with the given tag (matches Tag.name exactly). val orphans : Db.Connection.t -> unit -> (string list, error) result returning note_ids that are neither linked nor backlinked (zero links_to/embeds in or out). val neighborhood : Db.Connection.t -> note_id:string -> depth:int -> ((string * int) list, error) result returning (note_id, distance) for every note reachable within `depth` hops via links_to/embeds (undirected). Each helper is a single Cypher MATCH … RETURN, parameterized, decoded via Decode. Errors map cleanly to the existing Db error type.

## acceptance criteria

Each of the five helpers returns correct results against a fixture vault with hand-verified expected output. links/backlinks distinguish edge kinds. tagged matches by exact Tag.name. orphans returns notes with zero in or out edges. neighborhood is bounded by depth and includes the seed at distance 0. dune runtest passes.
