
# Nema Library Review

Source reviewed: the uploaded Repomix bundle of the pure `lib/nema` library, `dune-project`, `nema.opam`, and `.spec/invariants.md`. Line numbers below refer to the source file named in each finding, not to the absolute line number in the packed markdown bundle. 

I did not run the library against LadybugDB/Eta because the review bundle contains source only, not a buildable dependency checkout. This is a static review.

## 1. Correctness Review

### Parser

**P1 — Inline emphasis is not a CommonMark delimiter-run parser. Major.**
Location: `lib/nema/parser_inline.ml:214-241`, `414-458`.
The parser handles `***`, `**`, `*`, `___`, `__`, and `_` by greedily searching for the next matching literal delimiter, with a few ad hoc invalid-close checks. It does not implement left-/right-flanking delimiter-run rules, punctuation rules, opener/closer pairing, or proper nesting resolution. That is risky for `inv-p2bh` and `inv-p4dl`.

Concrete examples likely to misparse:

```markdown
* not emphasis *
** not strong **
foo__bar__
\*escaped emphasis*
```

Backslash escaping is not part of the inline scanner except for label/destination scanning and math checks, so escaped emphasis delimiters are still parsed as formatting. This is a correctness gap against “CommonMark inline” and a stability risk for parse → emit → parse.

Suggestion: replace the greedy `find_delimiter` approach for emphasis/strong with a delimiter-stack algorithm or explicitly document that the inline subset is not CommonMark-compatible.

**P2 — Backslash escapes are generally missing. Major.**
Location: `lib/nema/parser_inline.ml:116-121`, `385-399`, `414-458`, `478-485`.
`escaped_at` is only used by math delimiter validation. Ordinary Markdown escapes such as `\*`, `\[`, `\#`, `\^`, and `\<` are not handled. The special case `\\\n` hard-break is implemented, but normal escapes are not. This causes false emphasis, false tags, false block IDs, and false links.

Suggestion: add a general escape case before syntax cases, producing literal text for escapable punctuation. Then ensure emitted text escapes characters that would otherwise become syntax.

**P3 — Wikilink parsing has no escaping and splits on the first `|` and first `#`. Medium.**
Location: `lib/nema/parser_inline.ml:158-172`, `246-284`.
`parse_wikilink_parts` splits the wikilink body at the first pipe and then at the first hash. This works for simple `[[target#heading|alias]]`, `[[#heading|alias]]`, and `[[target#^id]]`, but it cannot represent literal `|` or `#` in targets/headings/aliases. The outer scanner closes at the first literal `]]`, so aliases cannot contain escaped or literal `]]`.

This may be acceptable as an Obsidian-core subset, but it should be an explicit grammar restriction. As written, it looks broader than it is.

**P4 — `[[|alias]]` silently becomes a self-link. Minor/medium.**
Location: `lib/nema/parser_inline.ml:158-172`; `lib/nema/indexer.ml:418-427`.
For `[[|alias]]`, the parsed target is `""`. `resolve_one_link_target` maps an empty target to `Some note_id`, so the indexer emits a self `LinksTo` edge. That may be intended for `[[#heading]]`, but an empty target with only an alias is likely malformed. It should either be rejected, left as literal text, or treated distinctly from same-note fragment links.

**P5 — Trailing block-ID extraction mutates nested inline structure but leaves container positions stale. Medium.**
Location: `lib/nema/parser_inline.ml:504-573`.
`extract_trailing_block_id` recursively removes a trailing `Block_id` from `Dataview_field`, `Emphasis`, `Strong`, `Highlight`, Markdown links, images, wikilink aliases, and embeds. That handles cases like `[[note|text ^id]]`, but the rebuilt container keeps the original `position`, including the removed `^id`. This violates `inv-p7go`’s requirement that every AST node byte range refer to the original source span for that node.

Suggestion: when a child block ID is removed, recompute the parent container’s end offset to the last remaining child end offset, or explicitly define container positions as original syntactic spans even after block-ID extraction and keep a separate “content position.”

**P6 — Extracting a block ID from inside a wikilink alias is semantically questionable. Medium.**
Location: `lib/nema/parser_inline.ml:563-572`.
The parser treats `[[note|alias ^id]]` as a block carrying `^id`, not a wikilink whose visible alias contains `^id`. The review prompt explicitly asked about this edge case, but Obsidian-style block IDs are normally block-level trailing markers, not hidden inside link aliases. If this behavior is intended, document it; otherwise restrict extraction to top-level trailing inline nodes and maybe simple formatting wrappers only.

**P7 — Footnote definitions are not emit-stable when they contain continuation lines. Major.**
Location: `lib/nema/parser.ml:424-452`; `lib/nema/emitter.ml:160-161`.
The parser accepts indented continuation lines for footnotes and joins them with `\n`, producing `Soft_break` nodes in the footnote inline content. The emitter writes:

```ocaml
"[^" ^ label ^ "]: " ^ emit_inlines content ^ "\n"
```

If `emit_inlines content` contains a newline, the continuation line is emitted unindented. On reparse, that line becomes a separate paragraph, not part of the footnote definition. This breaks `inv-p2bh`.

Suggestion: when emitting `Footnote_def`, indent continuation lines by four spaces or store footnote content as block content rather than inline-only content.

**P8 — Excalidraw code blocks inferred from contents are not emit-stable. Major.**
Location: `lib/nema/parser.ml:94-103`; `lib/nema/emitter.ml:78-101`.
`code_kind` marks a fenced code block as `Excalidraw` if the info string or lowercased contents contain `"excalidraw"`. If the original fence had no info string but the content contains that word, the AST is:

```ocaml
Code_block { info = None; kind = Excalidraw; ... }
```

The emitter turns `kind = Excalidraw` and `info = None` into an `excalidraw` info string. Reparse then yields `info = Some "excalidraw"`, so `Ast.equal_document` will fail. This directly violates `inv-p2bh`.

Suggestion: only emit inferred `kind` as an info string if the original `info` was present, or remove `info` from AST equality if it is intentionally normalized.

**P9 — Fenced code accepts invalid backtick info strings. Minor.**
Location: `lib/nema/parser.ml:69-89`, `268-286`.
CommonMark disallows backticks in the info string of a backtick fence. `fence_marker` accepts any trimmed trailing text. This can parse constructs that the emitter later renders ambiguously.

**P10 — HTML block parsing is very approximate. Medium.**
Location: `lib/nema/parser.ml:140-161`, `382-422`.
The parser recognizes only comments, processing instructions, declarations, and a small set of paired tags. It closes paired tags by substring search for exact `</tag>` in lowercased text. This misses valid HTML block forms and may close early if `</tag>` appears inside JavaScript/string content. It also omits many CommonMark HTML block start classes.

Suggestion: either narrow the stated supported HTML subset or implement CommonMark HTML block types more directly.

**P11 — Blockquotes do not support lazy continuation or unquoted blank continuation. Medium.**
Location: `lib/nema/parser.ml:315-380`.
`collect_quoted` only collects contiguous lines whose trimmed text starts with `>`. CommonMark blockquotes allow lazy continuation in some paragraph contexts. This parser will end the blockquote early. Nested blockquotes work when every line remains explicitly quoted, but a large class of CommonMark blockquotes will not parse as expected.

**P12 — Lists are structurally fragile. Medium.**
Location: `lib/nema/parser.ml:168-195`, `483-654`.
The list parser requires a literal space after markers, does not accept tab spacing, does not enforce the CommonMark 9-digit ordered-marker limit, and uses simplified indentation rules. Continuation logic is complex and likely to have edge-case failures around blank lines, nested mixed ordered/unordered lists, and blocks following task-list content.

The absence of an `assert false` is good; the packed code does not contain the `assert false` mentioned in the prompt. But this area still needs heavy property and fixture testing.

**P13 — Paragraph collection can swallow reference definitions after paragraph text. Minor/medium.**
Location: `lib/nema/parser.ml:231-235`, `656-668`.
Reference definitions are skipped only when they appear as the next top-level block. `parse_paragraph` does not stop when a following line is a reference definition. A paragraph followed immediately by `[label]: url` can absorb that line into paragraph text even though references are collected globally from all lines.

**P14 — Pipe tables are intentionally not parsed. Gap, not a bug.**
Location: `lib/nema/parser.ml:656-658`.
The parser explicitly leaves pipe-table syntax as paragraph text. That is consistent with the comment, but the user-facing spec should say “tables are unsupported” rather than implying the full Obsidian/CommonMark ecosystem.

### Frontmatter

**F1 — Block-list items containing URLs are misparsed as objects. Major.**
Location: `lib/nema/frontmatter.ml:315-355`.
In `parse_list`, any list item containing `:` at any position becomes an object field:

```ocaml
match String.index_opt item_text ':' with
| Some index when index > 0 -> ...
```

This corrupts common YAML such as:

```yaml
links:
  - https://example.com/a
```

It becomes something like `{ "https": "//example.com/a" }` instead of a string. Quoted strings containing colons can also be broken because this uses `String.index_opt`, not the existing `find_top_level_colon`.

Suggestion: use `find_top_level_colon`, require a YAML object shape deliberately, and avoid interpreting `scheme://` scalar values as objects.

**F2 — Unsupported-feature detection rejects ordinary unquoted strings containing `&`, `*`, or `!`. Medium.**
Location: `lib/nema/frontmatter.ml:81-100`, `286-290`, `324-327`.
`reject_yaml_feature` rejects any unquoted `&`, `*`, or `!` anywhere in the scalar. YAML anchors, aliases, and tags are specific token forms; ordinary strings like `R&D`, `wow!`, or `A*` should not necessarily be rejected in a pragmatic scalar subset. This will produce false parse errors for valid-looking frontmatter.

**F3 — Unsupported-feature errors often point at the whole frontmatter, not the offending line. Medium.**
Location: `lib/nema/frontmatter.ml:4-13`, `81-100`, `286-290`.
`reject_yaml_feature` reports `error ~start_offset raw`, whose `position` covers the entire raw frontmatter. `inv-p6fn` requires unsupported YAML features to be rejected with a parse error pointing at the line. `error_row` exists but is not used for these feature errors inside object/list row parsing.

Suggestion: pass row position into `reject_yaml_feature` or provide a `reject_yaml_feature_row`.

**F4 — Flow objects allow empty keys. Minor.**
Location: `lib/nema/frontmatter.ml:196-215`.
Top-level object parsing rejects empty keys, but flow objects do not. `{ : value }` can produce `Yaml_object [("", value)]`.

**F5 — Unterminated opening frontmatter delimiter silently falls back to body parsing. Minor/medium.**
Location: `lib/nema/parser.ml:686-699`.
If a file begins with `---` but no closing `---` is found, `parse_frontmatter` returns `Ok (None, 0, source_lines)`. A file that looks like frontmatter but is missing the close delimiter becomes ordinary Markdown. That may be intended to allow a thematic break at the start of a file, but a YAML-looking header with no close should probably be diagnosed.

### Link Resolution

**L1 — Incoming section/block fragment links are deleted when the target note is reindexed. Critical.**
Location: `lib/nema/indexer_note_writer.ml:424-439`; `lib/nema/indexer.ml:616-654`.
`cleanup_note` deletes incoming `LinksToSection` and incoming `LinksToBlock` relationships for all sections/blocks in the note being reindexed:

```ocaml
"MATCH (:Note)-[r:LinksToSection]->(s:Section {note_id: $note_id}) DELETE r"
"MATCH (:Note)-[r:LinksToBlock]->(b:Block {note_id: $note_id}) DELETE r"
```

The only code that recreates fragment edges is `create_section_and_block_links` for the note currently being indexed. If note A links to `[[B#Heading]]` and only B changes, indexing B deletes A’s `LinksToSection` edge and does not reindex A because A is fresh. This violates `inv-l3sa`, `inv-l4tb`, and relationship completeness under `inv-g0ai`.

Suggestion: store unresolved fragment references as source-note metadata and re-resolve incoming references when a target note’s sections/blocks are rebuilt, or force reindex of all source notes that link to the target note.

**L2 — Unicode case-insensitive heading matching depends on DB `lower`, not `Unicode_string.lowercase`. Medium.**
Location: `lib/nema/indexer_note_writer.ml:309-323`.
Filename, alias, and H1 target resolution use `Unicode_string.lowercase`, but heading fragment resolution uses:

```cypher
WHERE lower(s.heading) = lower($heading)
```

If LadybugDB’s `lower` is ASCII-only or locale-dependent, Unicode heading fragments violate the intended case-insensitive behavior.

Suggestion: store a normalized `heading_fold` column computed with `Unicode_string.lowercase`, and query against it.

**L3 — Path traversal rejection is mostly correct but OS-sensitive. Minor.**
Location: `lib/nema/indexer.ml:87-94`, `418-427`.
The code rejects absolute targets via `Filename.is_relative` and parent segments after mapping backslashes to slashes. That handles Unix-style `/abs` and `../x`. Cross-platform behavior for Windows drive-style targets such as `C:\x` depends on the runtime’s `Filename.is_relative`. If Nema is intended to run cross-platform, add explicit drive-letter and UNC checks.

**L4 — Resolver priority generally matches `inv-l1qy`, but shortest-unique-path behavior needs edge tests. Minor.**
Location: `lib/nema/indexer_link_resolver.ml:42-72`, `104-142`.
The resolver applies filename > alias > H1 priority and then sorts candidates by a computed shortest unique suffix length plus alphabetical path. This broadly matches `inv-l1qy` and `inv-l2rz`, but cases like root `foo.md` versus `dir/foo.md` deserve explicit tests because the root path has no unique suffix even though it receives the shortest fallback length.

### Schema & Indexing

**S1 — Stale vector embeddings are retained when section text changes. Critical.**
Location: `lib/nema/indexer_note_writer.ml:144-163`; `lib/nema/indexer_embedding_queue.ml:58-63`; `lib/nema/indexer.ml:682-736`, `870-885`.
`create_sections` updates `Section.content_hash` and `Section.text`, but does not clear `embedding`, `embedding_model_id`, or `embedding_config_hash`. `needs_embedding` checks only model/config hash:

```ocaml
not (String.equal model_id provider.model_id)
|| not (String.equal config_hash provider.config_hash)
```

It ignores `section.content_hash`. Therefore, if a section keeps the same `section_id` but its text changes under the same embedding config, `embed_pending` will classify it as skipped and leave the old vector in place. This violates `inv-i3xf`, `inv-i4yg`, `inv-i6ai`, `inv-i7bj`, and vector search correctness.

Suggestion: either clear embedding fields whenever `content_hash` changes, or store an `embedding_content_hash` column and require `(embedding_content_hash, embedding_config_hash)` to match the current section.

**S2 — `EmbeddingCache` is content-addressed, but the scheduler only consults it after the incomplete `needs_embedding` filter. Major.**
Location: `lib/nema/indexer.ml:760-802`, `870-885`.
The cache is keyed by `content_hash:config_hash`, which is good. But sections whose `embedding_config_hash` already matches are excluded before cache lookup. That defeats the content-addressed design for changed content.

**S3 — `Db.open_vault` rejects full embedding-config mismatch, likely blocking BM25 search and graph commands. Major.**
Location: `lib/nema/db.ml:161-222`, `283-293`; `lib/nema/search.ml:120-150`.
`check_meta` rejects mismatched provider, model, document input type, query input type, payload version, and hash at connection open. But `inv-s6gh` says `nema search` and `nema graph` remain available when only vector compatibility is unhealthy. If normal commands all use `Db.open_vault`, a model/config change prevents even BM25 and graph operations from opening the DB.

Suggestion: open the database on schema/dimension compatibility, then let vector/hybrid search call `Search.check_embedding_config`. Keep BM25/graph available.

**S4 — Empty vault vector search can fail due to missing vector index. Medium.**
Location: `lib/nema/schema.ml:169-176`; `lib/nema/indexer.ml:929-939`; `lib/nema/search.ml:152-194`.
`Schema.ddl` creates only the FTS index, not the vector index. `embed_pending` creates the vector index unless `(cached_count, pending) = (0, [])`, which is the empty/no-embeddable-section case. `Search.vector` still calls `QUERY_VECTOR_INDEX` and reports an index error. Empty vault vector search should return `Ok []`.

**S5 — FTS rebuild is not atomic with structural writes. Medium.**
Location: `lib/nema/indexer.ml:661-674`.
Per-file writes are transactional via `Indexer_note_writer.persist`, satisfying `inv-i9dl`. But after structural indexing, the FTS index is dropped and recreated outside a transaction. If the create call fails after the drop, the DB is left without the expected FTS index, violating the spirit of `inv-i8ck`.

**S6 — Planned ghost stubs are written outside per-file transactions. Minor/medium.**
Location: `lib/nema/indexer.ml:582-599`; `lib/nema/indexer_note_writer.ml:364-377`.
`create_planned_note_stubs` writes unresolved `Note` rows for planned files before per-file indexing. A crash between stub creation and file indexing can leave present files represented as unresolved ghosts until the next successful index. Because LadybugDB is derived state this is recoverable, but it weakens the “per-file writes commit together” story.

**S7 — Public `index_file` can index a path outside the vault root. Medium.**
Location: `lib/nema/indexer.ml:71-78`, `538-544`.
`relative_path` falls back to `Filename.basename path` if the path is not under the root. The public `index_file` API does not reject such paths. `index_vault` is safe because it uses `Vault.walk_files`, but the library API can be misused to read/index outside the active vault.

Suggestion: require `path` to be under `vault_root` and return `File_error` otherwise.

**S8 — Note update does not acquire the `notes-lock` required by `inv-ibhb`. Major.**
Location: `lib/nema/note.ml:631-670`.
`note update` performs read-modify-write and atomic rename, but no flock is acquired. `inv-ibhb` says `nema note update <ref>` acquires an exclusive flock on `<vault>/.nema/notes-lock` for the read-modify-write window. Two concurrent updates can race and lose one update.

### Search

**SR1 — BM25 escaping is conservative but feature-poor. Minor.**
Location: `lib/nema/search.ml:58-118`.
The query builder rejects control chars and quotes every whitespace token. That is safe against FTS syntax injection, but it also prevents phrases, prefix operators, boolean operators, or exact syntax if LadybugDB supports them. This is likely acceptable for a simple search command, but should be documented.

**SR2 — Vector search is undermined by stale embeddings. Critical.**
Location: same as S1/S2.
Even if `Search.vector` sorts ascending by distance correctly, it may query stale vectors because indexing does not invalidate vectors when section text changes.

**SR3 — `check_embedding_config` does not verify the embedding vector itself. Minor.**
Location: `lib/nema/search.ml:120-150`.
It checks `s.embedding_config_hash`, but not `s.embedding IS NOT NULL`, vector dimension, or whether the hash corresponds to the section’s current content. The current schema does not store embedding content hash, so it cannot detect the stale-vector bug.

**SR4 — RRF formula is basically correct. No bug found.**
Location: `lib/nema/search.ml:205-232`.
The implementation applies `1 / (k + rank)` to unique section IDs from each ranked list and sorts by score descending, then ID ascending. That matches standard Reciprocal Rank Fusion. Duplicate handling is acceptable if BM25/vector inputs are already unique.

**SR5 — Search backlinks match `inv-sakt`. No bug found.**
Location: `lib/nema/search.ml:234-249`.
The query returns incoming `LinksTo|Embeds`, uses `DISTINCT`, orders by `src.title ASC, src.id ASC`, and caps by `$cap`. That matches the invariant’s ordering/capping requirements.

### Cypher

**C1 — Mutating procedure calls can bypass validation if a comment appears between `CALL` and the procedure name. Major.**
Location: `lib/nema/cypher.ml:65-112`, `70-99`, `100-127`.
`find_keyword_outside_literals` skips comments while finding `CALL`, but `find_mutating_call`’s `skip_ws` only skips whitespace, not comments. A query such as:

```cypher
CALL /* comment */ CREATE_SOMETHING()
RETURN 1 AS x
```

can evade the mutating-call prefix check if LadybugDB accepts comments there. This violates `inv-s7hq`.

Suggestion: after `CALL`, skip both whitespace and comments before reading the procedure name.

**C2 — Read-only queries can be falsely rejected because map keys/backtick identifiers are treated as keywords. Medium.**
Location: `lib/nema/cypher.ml:24-63`, `129-168`.
The validator handles single/double-quoted strings and comments, but not backtick identifiers or map keys. Read-only Cypher such as `RETURN {set: 1} AS x` or property access involving backtick-quoted names may be rejected as mutating.

**C3 — `return_columns` does not skip comments when locating `RETURN`, `ORDER`, `LIMIT`, or `SKIP`. Medium.**
Location: `lib/nema/cypher.ml:129-242`.
`validate_read_only` has comment-aware scanning, but `top_level_keyword_after` and `top_level_keyword` do not. A comment containing `RETURN` before the real return clause can confuse column extraction.

### Edge Cases

**E1 — Empty markdown file is handled.**
`Parser_line.split` returns `[]`, `Parser.parse` returns no blocks, and `Indexer_sections.build` creates a synthetic level-0 section when called with `blocks = []`. This supports `inv-g0am`.

**E2 — File with only frontmatter is mostly handled.**
`Document.body_start` is set to the close delimiter’s end offset, and `Indexer_sections.build` uses the supplied `body_start` when there are no blocks. Good.

**E3 — Leading blank lines after frontmatter are excluded from the synthetic section. Minor.**
Location: `lib/nema/indexer_sections.ml:55-73`.
If `blocks` is non-empty, `body_start` is overwritten with the first parsed block’s start offset. Blank lines between frontmatter and the first block are not included in the synthetic section text. Usually harmless, but it means `body_start` is not consistently honored.

**E4 — Non-UTF-8 files and symlinks are skipped during vault walk. Good.**
Location: `lib/nema/vault.ml:86-165`.
`Vault.walk_files` uses `Unix.lstat` to skip symlinks and validates UTF-8 before returning Markdown files. This supports `inv-f3cu` and `inv-f4dv`.

**E5 — Directory exclusions match and exceed `inv-f2bt`. Good.**
Location: `lib/nema/vault.ml:75-77`, `137-164`.
Directories beginning with `.` are skipped, so `.nema`, `.git`, and `.obsidian` are excluded, and `node_modules` is explicitly skipped.

**E6 — A single unclosed code fence is parsed to EOF. Good.**
Location: `lib/nema/parser.ml:268-286`.
The parser collects remaining lines and ends the code block at the last line offset. This is a reasonable Markdown behavior.

---

## 2. Code Quality Review

### Module Organization

The module split has good intent: `parser_inline`, `parser_line`, `parser_reference`, `indexer_sections`, `indexer_link_resolver`, `indexer_note_writer`, and `indexer_embedding_queue` are valuable extractions.

The remaining large modules are still too broad:

* `parser.ml` is 708 lines and mixes block grammar, list parsing, blockquote/callout/html parsing, and frontmatter dispatch.
* `indexer.ml` is 980 lines and mixes locking, path normalization, freshness, candidate planning, link resolution orchestration, FTS rebuilds, embedding queue execution, cache handling, and OpenRouter provider creation.
* `note.ml` is 670 lines and mixes YAML rendering, JSON input parsing, UUID/time formatting, filesystem traversal, editor invocation, frontmatter merge, note creation, note update, and note display.

Suggested splits:

* `Parser_block`, `Parser_list`, `Parser_blockquote`, `Parser_html`.
* `Indexer_lock`, `Indexer_candidates`, `Indexer_freshness_state`, `Indexer_fts`, `Indexer_embeddings`.
* `Note_frontmatter_render`, `Note_ref_resolver`, `Note_file_ops`, `Note_json_input`.

The public `Nema.Private` namespace in `nema.mli` exposes internal modules. That is useful for tests, but it leaks implementation details into the public API. Consider `Nema_private` for tests or mark these modules unstable.

### Effect Placement

The parser and AST transformations are pure, which aligns with `inv-e1mu`–`inv-e3ow`.

Effect placement is inconsistent elsewhere:

* `Indexer.index_file`, `index_vault`, and `embed_pending` return `Eta.Effect.t`.
* `Note.show`, `Note.update`, `Vault.walk_files`, and `Db.open_vault` perform I/O synchronously and return plain `result`.

That may be a deliberate “library boundary” choice, but it conflicts with a strict reading of `Effect.t` being reserved for I/O boundaries. If `Effect.t` is the project’s runtime boundary, public note/vault/db I/O should probably be lifted too.

### Error Handling

The project generally uses typed sum errors, which is good. `Db_error { operation; cause }` is especially useful.

Problems:

* Many filesystem errors collapse into bare strings. `File_error of string` lacks operation, path, and structured cause.
* Several `Unix.Unix_error (_, _, message)` patterns use the third argument as if it were the OS error message. In OCaml, `Unix_error` carries `(error, function_name, argument)`. Capturing the third field loses the actual error code and often produces only the path or argument. Examples: `indexer_freshness.ml:11-13`, `indexer.ml:174-180`, `vault.ml:33-34`, `note.ml` filesystem helpers.
* `write_lock_holder` ignores the result of `Unix.write_substring` (`indexer.ml:195-198`). Short writes are unlikely for a tiny PID string, but ignoring them is still sloppy at a lock boundary.
* `note_candidate_of_file` logs candidate parse failures, and the actual indexing pass can log the same parse failure again. That can produce noisy duplicate diagnostics.
* `release_vault_lock_sync` can fail, and the behavior of `Effect.finally` determines whether the original error or release error survives. That should be explicit at such an important boundary.

Good: no `assert false` or `Option.get` occurrences were present in the packed source.

### Code Patterns

The code is readable OCaml overall, but it uses expensive or fragile patterns in hot paths:

* `String.sub` is used extensively in parser loops. For a parser, this can turn linear scans into extra allocation-heavy behavior.
* `String.trim` is repeatedly applied to the same strings in frontmatter, block parsing, and dataview parsing.
* `uniq` is implemented with `List.exists` in both `indexer.ml` and `indexer_note_writer.ml`, making it O(n²). Fine for tiny lists, but tags/links can grow.
* Several list folds append with `@` on the right side, for example list item block accumulation, which can become quadratic for large lists.
* `Indexer_embedding_queue.valid_utf8_prefix_length` assumes the input is already valid UTF-8. That is true for indexed vault files but should be stated in the function contract.

### Redundancy

Repeated helpers and patterns:

* `db` wrappers appear in `indexer.ml`, `indexer_note_writer.ml`, `graph_query.ml`, and `search.ml`.
* `exec` wrappers appear in `indexer.ml` and `indexer_note_writer.ml`.
* `uniq` appears in `indexer.ml` and `indexer_note_writer.ml`.
* `substring source start stop` appears in multiple modules.
* `contains_substring`, `find_from`, and `find_substring` duplicate substring search logic.
* `pad2` / timestamp formatting logic exists in `note.ml`, while `indexer_freshness.ml` has separate timestamp formatting.
* `Markdown_link` and `Image` emission duplicate title formatting; `Wikilink` and `Embed` duplicate anchor/alias formatting.
* `with_vault_lock_sync` and `acquire_vault_lock_sync` are near-duplicates.

Consolidating these would reduce bug surface and make policy changes easier.

### Naming & Documentation

Names are generally clear: `resolve_one_link_target`, `extract_note_metadata`, `section_embedding_coverage`, `attach_payloads`, and `hydrate_hit` are good examples.

Documentation is sparse in `.mli` files. Public modules such as `Parser`, `Emitter`, `Search`, `Indexer`, `Note`, and `Vault` need doc comments describing guarantees, especially because invariants are central to this project. The important caveats are not visible from signatures: parser subset, unsupported tables, frontmatter YAML subset, path safety, lock semantics, and vector compatibility behavior.

### Testing Gaps (Inferred)

Highest-value tests:

1. **Parser round-trip property tests** for `parse -> emit -> parse`, with AST equality ignoring positions only where intended.
2. **Inline fixtures** for nested emphasis, adjacent tags/strong, escapes, wikilinks with aliases, dataview fields, code spans, math spans, hard breaks, and block IDs.
3. **Footnote round-trip tests** with continuation lines.
4. **Fenced code round-trip tests** for inferred Excalidraw kind and no info string.
5. **Frontmatter tests** for URL lists, quoted colons, anchors/aliases/tags, block scalars, nested objects/lists, empty keys, and precise error positions.
6. **Link reindex tests** where note A links to `B#Heading`, only B changes, and A’s `LinksToSection` edge should remain/re-resolve.
7. **Embedding invalidation tests** where section text changes under the same embedding config.
8. **Empty vault search/vsearch tests**.
9. **Cypher sanitizer tests** with comments, strings, map keys, backtick identifiers, mutating procedures, and read-only procedures.
10. **Locking tests** for `index`, `embed_pending`, and `note update`.
11. **Unicode resolution tests** for filenames, aliases, H1 titles, and heading fragments.
12. **Filesystem safety tests** for symlinks, non-UTF-8, oversized files, `..` wikilinks, absolute wikilinks, and public `index_file` outside root.

---

## 3. AI Slop Review

### Finding 1: Copy-paste delimiter families — medium

**Location:** `lib/nema/parser_inline.ml:414-458`
**Pattern:** Copy-paste with minor variations; duplicated `*` / `_` emphasis handling.
**Severity:** medium
**Suggestion:** Extract a delimiter-family parser parameterized by marker char, intraword policy, and constructor. Better yet, replace this whole family with a delimiter-stack implementation.

### Finding 2: Homegrown YAML parser with subtle ad hoc rules — major

**Location:** `lib/nema/frontmatter.ml`
**Pattern:** Gratuitous abstraction / bespoke parser for a complex format.
**Severity:** major
**Suggestion:** Either use a real YAML parser configured to a strict subset, or define a much smaller non-YAML frontmatter grammar. If keeping this parser, add fixture coverage for URLs, colons, quotes, lists, nested objects, and error positions.

### Finding 3: `content_hash` is present but ignored for embedding freshness — major

**Location:** `lib/nema/indexer_embedding_queue.ml:6-18`, `58-63`; `lib/nema/indexer.ml:870-885`
**Pattern:** Placeholder/incomplete implementation; field exists but is not part of the validity check.
**Severity:** major
**Suggestion:** Store and compare `embedding_content_hash`, or clear embedding fields when `Section.content_hash` changes.

### Finding 4: Lock helpers are near-duplicates — medium

**Location:** `lib/nema/indexer.ml:200-251`
**Pattern:** Copy-paste with minor variations.
**Severity:** medium
**Suggestion:** Implement one `open_lock_file` / `try_lock` helper and build scoped and manual lock APIs on top of it.

### Finding 5: JSON input parsing is duplicated — minor

**Location:** `lib/nema/note.ml:251-314`
**Pattern:** Repetitive block structure.
**Severity:** minor
**Suggestion:** Extract helpers for `expect_object`, `optional_object`, `optional_string`, and shared frontmatter/body extraction.

### Finding 6: `create_tags` repeats parent-tag logic — minor

**Location:** `lib/nema/indexer_note_writer.ml:264-307`
**Pattern:** Copy-paste with minor variations.
**Severity:** minor
**Suggestion:** Add `merge_tag_node conn tag` and `merge_tag_edge conn ~note_id ~source tag`.

### Finding 7: Graph query concatenators duplicate structure — minor

**Location:** `lib/nema/graph_query.ml:20-48`
**Pattern:** Repetitive query loop structure.
**Severity:** minor
**Suggestion:** Generalize to one `concat_queries ~decode ~run` helper or accept the duplication but make it visibly intentional.

### Finding 8: Mixed qualified and unqualified constructors — cosmetic

**Location:** examples include `json_view.ml`, `note.ml`, `emitter.ml`, `frontmatter.ml`
**Pattern:** Inconsistent style.
**Severity:** cosmetic
**Suggestion:** Choose one convention: either `open Ast` locally and use unqualified constructors, or qualify constructors consistently as `Ast.Yaml_string`, `Ast.Math`, etc.

### Finding 9: Large “god modules” remain after partial extraction — medium

**Location:** `parser.ml`, `indexer.ml`, `note.ml`
**Pattern:** Repetitive block structure / insufficient module boundaries.
**Severity:** medium
**Suggestion:** Split by grammar area and by runtime responsibility. Keep public modules as facades.

### Finding 10: Repeated `db`/`exec` wrappers — minor

**Location:** `indexer.ml`, `indexer_note_writer.ml`, `graph_query.ml`, `search.ml`
**Pattern:** Copy-paste with minor variations.
**Severity:** minor
**Suggestion:** Provide a small internal DB helper module for operation-labelled errors.

### Finding 11: `Output.Json` wraps Yojson but recreates a JSON AST — minor

**Location:** `lib/nema/output.ml:1-45`
**Pattern:** Gratuitous abstraction, partly justified by API-boundary comment.
**Severity:** minor
**Suggestion:** Keep it only if public API stability requires it; otherwise expose Yojson or provide encoders without duplicating the JSON type.

### Finding 12: `health.ml` is skeletal relative to invariants — medium

**Location:** `lib/nema/health.ml`
**Pattern:** Placeholder implementation / missing promised checks.
**Severity:** medium
**Suggestion:** Implement stable check constructors for all `inv-h2dc` items: vault discovery, config layering, DB presence, schema compatibility, embedding compatibility, embedding coverage, FTS/vector presence, and API-key presence.

### Finding 13: Emitter mirrors parser assumptions without escaping layer — medium

**Location:** `lib/nema/emitter.ml`
**Pattern:** Parser/emitter mirroring without a normalization contract.
**Severity:** medium
**Suggestion:** Add escaping helpers for text, link destinations, link titles, wikilink components, math contents, and dataview keys. Then property-test `parse -> emit -> parse`.

### Finding 14: Error variants are typed but many payloads are just strings — medium

**Location:** `indexer.ml`, `indexer_freshness.ml`, `vault.ml`, `note.ml`
**Pattern:** Over-/under-engineered errors: sum types exist, but detail is often unstructured.
**Severity:** medium
**Suggestion:** Use structured file errors such as `{ operation; path; cause }`, and preserve `Unix.error_message err`, function name, and argument.

### Finding 15: “Current syntax” comment documents a limitation rather than enforcing a design decision — cosmetic

**Location:** `lib/nema/parser_inline.ml:246-249`
**Pattern:** Hedging/limitation comment.
**Severity:** cosmetic
**Suggestion:** Move this to a grammar/spec note and add tests asserting the behavior. Comments should explain why escaped wikilink closers are intentionally unsupported.

### Finding 16: Small utility duplication suggests generation-by-local-context — minor

**Location:** `string_util.ml`, `parser_inline.ml`, `cypher.ml`, `indexer.ml`, `indexer_note_writer.ml`, `note.ml`
**Pattern:** Duplicate helpers like substring search, `uniq`, `substring`, timestamp padding.
**Severity:** minor
**Suggestion:** Create `List_util`, `String_util`, and `Time_util` modules with focused, tested helpers.

### Summary

* Total AI-slop findings: 16
* By severity: cosmetic 2, minor 7, medium 5, major 2
