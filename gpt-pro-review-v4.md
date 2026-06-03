
Reviewed source: uploaded packed library source. Line numbers below refer to the individual file entries in the packed source, not the outer `.md` file. 

# Nema Library Review

## 1. Correctness Review

### Parser

**1. Major — nested block positions violate `inv-p7go`.**
`parse_block_quote` strips quote markers, concatenates stripped text, calls `lines`, then reparses from a synthetic string whose offsets start at zero (`parser.ml:326-333`). `parse_callout` does the same for callout contents (`parser.ml:308-315`). This breaks the invariant that every AST node carries byte offsets into the original source. It also has downstream indexing impact: block IDs inside blockquotes/callouts are collected from nested blocks, and `create_blocks_bulk` uses those positions to slice the original source (`indexer.ml:349-382`). A block ID inside a quote can therefore produce the wrong `Block.byte_start`, `Block.byte_end`, and `Block.text`.

**Suggestion:** preserve original `Parser_line.t` offsets when stripping quote markers. Instead of converting quoted text back into a new source string, build adjusted `Parser_line.t` values whose `start_offset` points after the `>` marker in the original source.

**2. Major — code span emission is not parse-stable for contents containing backticks.**
The emitter chooses a fence one longer than the longest run in the contents, then concatenates `fence ^ contents ^ fence` (`emitter.ml:9-19`). For `Code_span "\`"`, the emitted markdown is five consecutive backticks: the parser sees one run, not opening/content/closing delimiters. This violates `inv-p2bh`.

**Suggestion:** when code span contents start or end with backticks, emit surrounding spaces per CommonMark-style escaping, for example ` ` ` `` `` rather than ````` ``. Add round-trip tests for contents `""`, ``"`"`, `"`"`, `" a "`, and strings ending in backticks.

**3. Major — trailing spaces after block IDs prevent extraction.**
`extract_trailing_block_id` only recognizes a `Block_id` when it is the last inline after reversing (`parser_inline.ml:513-546`). If a paragraph ends `text ^id  `, the last inline is `Text "  "`, so the block ID remains inline and `block_id` is not set. Obsidian users commonly leave trailing spaces, so explicit blocks will silently disappear from `Block` rows, violating `inv-g4ks` / `inv-g0ag`.

**Suggestion:** first drop trailing whitespace-only `Text` nodes, then check for `Block_id`, then trim whitespace before the ID. Do not use `String.trim` on the whole preceding text because that also removes leading whitespace.

**4. Medium — `extract_trailing_block_id` over-trims preceding text.**
`trim_reversed_trailing_space` calls `String.trim` (`parser_inline.ml:493-503`), which removes both leading and trailing whitespace. When block ID extraction succeeds, leading spaces inside the preceding text node can be lost. This is a smaller fidelity violation under `inv-p2bh`.

**Suggestion:** implement right-trim only.

**5. Medium — empty ATX headings with closing hashes are parsed incorrectly.**
`# ###` should be an empty H1 with a closing hash sequence. The current `strip_closing_hashes` only strips when `before_hashes >= 0` (`parser.ml:34-44`). When the entire trimmed content is hashes, `before_hashes = -1`, so the content becomes literal `"###"`.

**Suggestion:** treat `before_hashes < 0` as empty content when raw content had a separating space before the hash run.

**6. Medium — fenced code closing accepts invalid closing lines.**
`parse_non_heading` checks only `fence_marker next.text` and `fence_closes ~opening:fence closing` (`parser.ml:249-252`). It ignores the closing line’s trailing info text. A line like ` ``` not a close ` is treated as a closing fence even though closing fences should not have non-space trailing content. Also, `fence_marker` trims the whole line before detection (`parser.ml:68-82`), which allows fences indented more than three spaces.

**Suggestion:** have `fence_marker` return indentation and trailing info. For closing fences, require indentation ≤ 3 and trailing info to be blank.

**7. Medium — blockquote parsing is too narrow for CommonMark-style blockquotes.**
`collect_quoted` only collects consecutive lines that themselves start with `>` after trimming (`parser.ml:288-294`). It does not handle lazy continuation lines or quoted blank lines. This means blockquotes containing paragraphs with lazy continuations, lists separated by blank quoted lines, or multi-paragraph content will split incorrectly. That is a gap against the stated CommonMark parser scope in `inv-p4dl`.

**Suggestion:** parse blockquotes using a block continuation state, not a pre-strip-and-reparse pass.

**8. Medium — callout parsing accepts malformed callouts and has wrong title offsets.**
`parse_callout` gets the first `]` with `Option.value ~default:(String.length first)` (`parser.ml:296-305`). If the marker is malformed, it still creates a callout with a synthetic kind. The title base offset is `line.start_offset + close + 3` (`parser.ml:320-323`), which is wrong when the line has indentation or when `>` is followed by no space.

**Suggestion:** require a real closing `]`; compute title offset from the original line by locating the marker in the original string.

**9. Medium — frontmatter unsupported-feature rejection misses keys.**
`reject_yaml_feature` catches anchors, aliases, tags, and block scalars in scalar/value text (`frontmatter.ml:81-102`), but `parse_object` applies it to `value_text`, not the key (`frontmatter.ml:244-256`). A key such as `&anchor: value` or `!tag: value` can slip through as a plain key even though `inv-p6fn` says unsupported YAML features must reject with a parse error.

**Suggestion:** run feature rejection on keys too, or parse keys with a stricter key grammar.

**10. Medium — flow YAML parsing silently accepts malformed lists/objects.**
`split_top_level_commas` drops empty values (`frontmatter.ml:104-140`), so `[a,,b]` becomes `[a,b]`. `parse_flow_object` treats fields without a colon as `Yaml_null` (`frontmatter.ml:170-186`). For a deliberately supported YAML subset, malformed YAML should reject, not normalize silently.

**Suggestion:** make empty list elements and colonless object fields parse errors with line/column context.

**11. Medium — quoted flow-object keys containing `:` are parsed incorrectly.**
`parse_flow_object` uses `String.index_opt field ':'` (`frontmatter.ml:175-180`), which does not respect quotes. A key like `"a:b": 1` splits at the colon inside the quoted key.

**Suggestion:** reuse a top-level separator scanner for `:` that tracks quotes and nested brackets.

**12. Medium — inline parser lacks general backslash escapes.**
It implements backslash-newline hard breaks (`parser_inline.ml:385-388`) but does not implement CommonMark backslash escapes for punctuation. For example `\*not emphasis\*` remains with literal backslashes and may still interact with later parsing in adjacent cases. This is a CommonMark inline gap under `inv-p4dl`.

**Suggestion:** add escaped punctuation handling before delimiter detection.

**13. Minor — wikilink parsing is intentionally simple but not bracket-aware.**
Wikilinks are closed by the first `]]` via `find_from` (`parser_inline.ml:237-244`, `parser_inline.ml:266-273`). This handles `[[target]]]` as a wikilink plus a trailing `]`, which is fine, but it does not support escaped `]]` in aliases or nested bracket text.

**Suggestion:** document this limitation or scan wikilinks with escape awareness.

**14. Minor — pipe tables are absent.**
There is no table block AST variant and no parser branch for pipe table headers. The prompt’s spec says CommonMark inline plus Obsidian extensions; pipe tables are an Obsidian/GFM-adjacent feature. This is a feature gap rather than a strict bug unless tables are in the intended supported subset.

**15. Positive — several inline examples do compose.**
The recursive inline parser should handle `**[[note]]**`, `` `**bold**` ``, `[[note#^id|**alias**]]`, and `#tag**text**`: wikilink aliases recurse through `parse_inlines` (`parser_inline.ml:187-200`), code spans skip markup (`parser_inline.ml:389-401`), tags stop before `*` (`parser_inline.ml:466-473`), and strong/emphasis contents recurse (`parser_inline.ml:402-420`).

---

### Link Resolution

**1. Major — target matching uses frontmatter `title`, not H1, violating `inv-l1qy`.**
`inv-l1qy` says wikilink targets match filename, frontmatter aliases, then H1 text. `note_candidate_of_file` computes `h1_title`, but if frontmatter `title` exists, `title` becomes the frontmatter title (`indexer.ml:493-503`). `Indexer_link_resolver.build` indexes that `title` into `by_title` (`indexer_link_resolver.ml:89-100`). As a result, `[[H1 Text]]` may fail when a note has a different frontmatter title, while `[[frontmatter title]]` incorrectly succeeds.

**Suggestion:** store both `frontmatter_title` and `h1_title` separately. Use H1 for `by_title` matching; use frontmatter title only for display/`Note.title`.

**2. Major — links to planned-but-not-yet-indexed files can be lost.**
`index_vault_sync` builds `planned_candidates` for all files before indexing (`indexer.ml:960-965`). During `index_file_sync`, unresolved targets are considered ghosts only if they are not in the candidate table (`indexer.ml:867-874`). If file `A.md` links to `B.md`, and `B.md` is planned but not yet in the DB, no ghost row is created for `B`; then `create_links_bulk` does `MATCH ... (t:Note {id: $target})` (`indexer.ml:626-639`), which creates no edge because `B` does not exist yet. When `B` is indexed later, there is no ghost edge to promote. This violates `inv-g8ow` and `inv-g9px`, and makes graph correctness depend on file walk order.

**Suggestion:** create a `Note` stub/ghost row for every resolved target ID before creating edges unless the target row already exists in the DB. Better: phase indexing into “upsert all Note rows/candidates” first, then create edges.

**3. Major — ghost promotion misses H1 aliases when frontmatter title exists.**
`promotion_ghost_ids` includes relative path stem, basename stem, display `title`, and aliases (`indexer.ml:858-865`). Because `title` may be frontmatter title rather than H1, a ghost created from `[[Actual H1]]` will not be promoted when the target file appears if the note also has a different frontmatter title.

**Suggestion:** include the H1 text explicitly in `promotion_ghost_ids`, independent of display title.

**4. Major — section/block links are not reconciled when the target appears later.**
`create_section_and_block_links` only attempts `LinksToSection` / `LinksToBlock` at source indexing time (`indexer.ml:591-610`). `promote_ghost_notes` later promotes only `LinksTo` and `Embeds` edges (`indexer.ml:641-669`). If `A` links to `[[B#Heading]]` before `B`’s sections exist, the note-level edge may eventually be repaired, but the section edge is never created until `A` is reindexed. This violates `inv-l3sa` / `inv-l4tb`.

**Suggestion:** persist unresolved fragment intents or re-run fragment edge creation for incoming links when a target note is indexed.

**5. Medium — `[[folder/note]]` path scoping mostly exists but tie-breaking is global.**
`resolve` scopes candidates under a prefix (`indexer_link_resolver.ml:107-131`), but `choose_candidate` sorts using `index.all`, not the scoped candidate set (`indexer_link_resolver.ml:69-72`, `indexer_link_resolver.ml:133-138`). In edge cases with duplicate names, the “shortest unique path” metric may be influenced by notes outside the requested folder. That may or may not match `inv-l2rz`; it is at least worth pinning with tests.

**Suggestion:** decide whether shortest-unique-path uniqueness is global or scoped, document it, and test both.

**6. Medium — Unicode heading fragment matching depends on DB `lower`.**
Filename/alias/title resolution uses `Unicode_string.lowercase` (`indexer_link_resolver.ml:9`), but heading resolution uses `lower(s.heading) = lower($heading)` in Cypher (`indexer.ml:558-572`). If LadybugDB lowercasing is ASCII-only or locale-dependent, Unicode headings will violate the Unicode edge-case requirement.

**Suggestion:** store a normalized `heading_key` computed by `Unicode_string.lowercase`, or resolve fragments in OCaml using the same normalization.

**7. Positive — path traversal rejection is present.**
Absolute targets and `..` segments are rejected before resolution (`indexer.ml:87-95`, `indexer.ml:756-765`), which supports `inv-f6fx`.

---

### Schema & Indexing

**1. Major — index rebuilds can make read-only queries fail during indexing.**
`index_vault_sync` drops and recreates the FTS index after structural writes (`indexer.ml:1007-1016`). `embed_pending` drops and recreates the vector index around embedding (`indexer.ml:1174-1180`, `indexer.ml:1273-1279`). Read-only commands do not take locks per `inv-ibfn`, so `search` / `vsearch` can observe a missing index. That violates `inv-i8ck` (“query operators never see a stale index”) and weakens `inv-ibfn`.

**Suggestion:** rebuild indexes transactionally if LadybugDB supports it, build a new index name and swap, or make search handle “index temporarily rebuilding” deterministically. At minimum, document that read-only queries can fail during indexing.

**2. Major — locking blocks instead of aborting with holder PID.**
`with_vault_lock_sync` and `acquire_vault_lock_sync` call `Unix.lockf fd Unix.F_LOCK 0` (`indexer.ml:185-211`). `F_LOCK` blocks. `inv-iaem` requires a second concurrent `nema index` to abort with a structured stderr error naming the holding PID; it must not queue.

**Suggestion:** use non-blocking locking (`F_TLOCK` or `flock LOCK_EX | LOCK_NB`), write the PID into the lock file, and return a typed lock error.

**3. Major — cache-only embedding updates do not rebuild the vector index.**
If all needed embeddings are found in `EmbeddingCache`, `pending = []`, so `embed_pending` returns `initial` without dropping/recreating the vector index (`indexer.ml:1219-1239`, `indexer.ml:1273-1279`). But it may still have updated `Section.embedding` from cache (`indexer.ml:1226-1228`). The vector index can remain stale or absent, violating `inv-i7bj` / `inv-i8ck`.

**Suggestion:** track whether any section embedding was updated from cache and rebuild the vector index whenever embedding columns changed.

**4. Major — planned candidate graph bug also violates schema edge completeness.**
The “planned but not DB-materialized” target bug described above means `LinksTo` / `Embeds` edges are not complete (`inv-g0ai`, `inv-g8ow`). The problem is here:

```ocaml
let ghost_ids =
  List.filter (fun id -> not (Hashtbl.mem candidate_table id)) all_targets
```

at `indexer.ml:872-874`, followed by edge creation that requires target nodes to already exist (`indexer.ml:903-907`).

**Suggestion:** materialize all target notes before edge creation.

**5. Medium — `Note.title` and link-title semantics are conflated.**
The same computed `title` is used both as display `Note.title` (`indexer.ml:815-825`, `indexer.ml:883-887`) and as the title candidate for link matching via `note_candidate`. Because the invariant’s link fallback is H1, not display title, this conflation causes both indexing and resolution bugs.

**Suggestion:** create a `note_metadata` record with `note_id`, `display_title`, `h1_title`, `aliases`, `relative`, `filename`.

**6. Medium — `inline_fields` as a JSON object can lose duplicate Dataview keys.**
`inline_field_values` serializes fields as an `Output.Json.Object` (`indexer.ml:150-154`). If the same Dataview key appears more than once, JSON object consumers may collapse duplicates. That weakens `inv-g0aj` because inline annotation intent is not reliably preserved.

**Suggestion:** store inline fields as a JSON array of `{key,value}` records, or as an object of arrays.

**7. Medium — frontmatter-only CRLF files can get wrong synthetic section text.**
`Indexer_sections.frontmatter_only_body_start` only detects `String.sub source 0 4 = "---\n"` (`indexer_sections.ml:21-38`). A CRLF frontmatter-only file begins `"---\r\n"`, so the helper returns `None`; the synthetic level-0 section can include frontmatter bytes instead of the body. This affects `inv-g0am`.

**Suggestion:** reuse `Parser_line` or parser frontmatter state instead of rescanning raw bytes with `---\n`.

**8. Medium — file freshness check is not snapshot-safe.**
`fresh` computes hash, mtime, and DB state separately (`indexer.ml:931-944`). Unlike `read_snapshot`, it does not stat before and after reading. A concurrent write can produce inconsistent freshness decisions, which matters under `inv-i6ai`.

**Suggestion:** use `Indexer_freshness.read_snapshot` for freshness too, or stat before/after hashing.

**9. Medium — embedding truncation can split UTF-8 codepoints.**
`truncate_payload` cuts with `String.sub text 0 max_bytes` (`indexer_embedding_queue.ml:65-72`). Since OCaml strings are bytes, this can create invalid UTF-8 if byte 32768 lands inside a multibyte character.

**Suggestion:** truncate to the last valid UTF-8 boundary at or before the byte limit.

**10. Medium — `note_candidate_of_file` swallows parse and I/O errors.**
Candidate collection returns `None` on parser errors or `Sys_error` (`indexer.ml:470-518`). That makes link resolution silently degrade before the actual file indexing pass logs a failure.

**Suggestion:** return `(note_candidate option, error) result` and report candidate-building failures in the indexing summary.

**11. Positive — core schema columns match the invariant list.**
`Schema.node_tables` declares the required `Note`, `Section`, `Block`, `Tag`, and `Meta` columns (`schema.ml:21-106`) matching `inv-g0ac` through `inv-g0al`. Relationship tables match `inv-g0ai` (`schema.ml:108-143`).

**12. Positive — schema and embedding config mismatch are checked on open.**
`Db.check_meta` compares schema version, provider, model, dimensions, input types, payload version, and hash (`db.ml:161-224`), satisfying the intent of `inv-g0al` / `inv-g0af`.

---

### Search

**1. Medium — BM25 results are not explicitly ordered or tie-broken.**
`bm25` relies on `CALL QUERY_FTS_INDEX` result order and applies `LIMIT` without `ORDER BY` (`search.ml:80-107`). `inv-s5fn` requires deterministic results given identical state. If the procedure does not guarantee ordering/ties, results can drift.

**Suggestion:** add `ORDER BY score DESC, node.id ASC LIMIT $top_k` if LadybugDB permits ordering procedure outputs.

**2. Medium — vector ties are not deterministically tie-broken.**
`vector` sorts only by distance (`search.ml:179-185`). Equal distances can produce nondeterministic order, affecting `inv-s5fn`.

**Suggestion:** sort by `(distance ASC, section_id ASC)`.

**3. Medium — RRF duplicate handling undercounts rank positions.**
In `rrf`, duplicate section IDs do not advance the rank index (`search.ml:191-205`). If a retrieval source returns duplicates, later rows get artificially better ranks. This is harmless only if upstream guarantees uniqueness.

**Suggestion:** increment rank for every row, but add score only the first time each section appears.

**4. Medium — `bm25_query_text` tokenizes only on literal spaces.**
It rejects control characters (`search.ml:54-58`) and splits on `' '` only (`search.ml:72-78`). Tabs or other whitespace become control-character errors rather than separators.

**Suggestion:** define the intended query grammar. If “words separated by whitespace” is intended, split on all Unicode/ASCII whitespace and reject only unsafe control characters that remain.

**5. Positive — backlink cap is implemented.**
`backlinks` returns direct incoming `LinksTo` / `Embeds`, orders by title/id, and applies `LIMIT $cap` (`search.ml:216-231`), matching `inv-sakt`.

**6. Positive — vector compatibility is checked before vector search.**
`check_embedding_config` compares stored hash and section embedding hashes before vector search (`search.ml:109-139`), supporting `inv-s6gh`.

---

### Edge Cases

**1. Empty vault.**
Likely handled structurally: `Vault.walk_files` can return `[]` (`vault.ml:134-165`), `index_vault_sync` scans zero files (`indexer.ml:946-1001`), and fresh bootstrap creates the FTS index (`db.ml:123-140`, `schema.ml:163-181`). Vector search will still fail until embeddings/vector index exist, which is acceptable if reported clearly.

**2. Empty markdown file.**
`Parser_line.split` returns `[]` for empty source (`parser_line.ml:14-17`), parser returns no blocks (`parser.ml:657-664`), and `Indexer_sections.build` creates a synthetic `level = 0` section (`indexer_sections.ml:74-126`). This satisfies `inv-g0am`.

**3. Whitespace-only file.**
Parser skips blank lines, so blocks are empty. `Indexer_sections.build` with no frontmatter uses `body_start = 0` and `first_heading_start = String.length source` (`indexer_sections.ml:76-83`), so the synthetic section text is whitespace. The embedding queue excludes only synthetic sections with `text = ''` (`indexer.ml:1038-1043`), so whitespace-only notes may be embedded. That is probably wasted work.

**Suggestion:** treat whitespace-only synthetic sections like empty synthetic sections.

**4. File with only frontmatter.**
Handled for LF frontmatter by `frontmatter_only_body_start`; CRLF case is buggy as noted above.

**5. Non-UTF-8 files.**
`Vault.walk_files` validates UTF-8 and skips invalid files (`vault.ml:123-132`, `vault.ml:152-161`), satisfying `inv-f4dv` for normal vault indexing. However public `Indexer.index_file` reads a path directly without UTF-8 validation (`indexer.ml:791-819`). If callers use it directly, the invariant can be bypassed.

**6. Symlinks.**
Vault walking uses `Unix.lstat` and skips `S_LNK` (`vault.ml:117-121`, `vault.ml:146-149`), satisfying `inv-f3cu`.

**7. Unicode tags.**
Inline tags are limited to ASCII alnum plus `_`, `-`, `/` (`parser_inline.ml:165-167`, `parser_inline.ml:466-473`). Obsidian supports broader tag text in practice. Unicode wikilink targets are better handled because resolver uses `Unicode_string.lowercase`, but Unicode tags are a gap.

**8. Unclosed fenced code block.**
The parser consumes the rest of the file as a `Code_block` if no closing fence is found (`parser.ml:242-259`). The emitter will emit a closing fence (`emitter.ml:84-94`). This is parse-stable on emitted output, though not source-preserving.

**9. File starting with `---`.**
If the first line is `---`, `parse_frontmatter` scans for a later exact `---` close (`parser.ml:642-654`). A note intended to start with a thematic break and later another thematic break can be interpreted as frontmatter and may error if the intervening text is not valid YAML. That is a known ambiguity from supporting frontmatter at file start; tests should pin the intended behavior.

---

## 2. Code Quality Review

### Module Organization

**1. `indexer.ml` is doing too much.**
At 1,292 lines, it owns locking, freshness, metadata extraction, note upsert, section/block/tag writes, link resolution, ghost promotion, FTS rebuilds, embedding cache, embedding batching, vector index management, and provider construction. This makes correctness bugs like the planned-candidate/ghost issue easier to introduce.

**Suggestion:** split into `Indexer_metadata`, `Indexer_writer`, `Indexer_edges`, `Indexer_lock`, `Indexer_embedding`, and `Indexer_rebuild_indexes`.

**2. `parser.ml` is still a large block parser despite `parser_inline.ml`.**
The block parser has headings, code fences, lists, callouts, blockquotes, HTML, footnotes, and paragraphs in one mutually recursive cluster (`parser.ml:204-640`). This makes continuation rules hard to reason about.

**Suggestion:** keep the recursive block driver, but move each block family into a small module with explicit “can_start” and “parse” functions.

**3. `note.ml` mixes CLI-ish behavior with note rendering and parsing.**
It includes UUID generation, template lookup, editor invocation, note path resolution, JSON input parsing, frontmatter rendering, atomic writes, and show/update logic (`note.ml:1-670`).

**Suggestion:** split pure note rendering/parsing from filesystem/editor effects.

**4. Internal `.mli` files expose more than necessary.**
For example, `indexer_ast_collect.mli` exposes the accumulator type and all walkers, not just the top-level collection API. That may be acceptable for internal modules, but it makes the internal surface area look more public/stable than it is.

**Suggestion:** expose only `blocks` and the result type unless tests need finer-grained functions.

---

### Error Handling

**1. Overall, typed errors are a strength.**
`Config.error`, `Indexer.error`, `Search.error`, `Cypher.error`, `Db.error`, and `Note.error` are sum types with pretty-printers. That is production-quality OCaml directionally.

**2. Several errors lose operation/path context.**
`File_error of string`, `Io_error of string`, and `Embedding_error of string` are common (`indexer.ml:1-17`, `note.ml:37-45`). Many call sites pass only the OS message, not the path or operation. This makes errors less actionable.

**Suggestion:** use records such as `{operation; path; cause}` for file I/O.

**3. Candidate parsing errors are swallowed.**
`note_candidate_of_file` returns `None` on parse errors and `Sys_error` (`indexer.ml:470-518`). This can hide why links do not resolve.

**Suggestion:** accumulate candidate errors and report them once before indexing.

**4. Locking errors are not typed distinctly.**
Lock acquisition failures become `File_error message` (`indexer.ml:185-214`). This makes it impossible for CLI code to distinguish “lock held” from “permission denied” from “bad path”.

**Suggestion:** add `Lock_held of {path; pid option}` and `Lock_error of {path; cause}`.

**5. No `assert false` or `Option.get` in the included code.**
The prompt mentioned an `assert false` in `parse_list`, but the current uploaded source has no `assert false` and no `Option.get`. That is good.

**6. `invalid_arg` appears in library code.**
`Json_view.number` raises on invalid AST numbers (`json_view.ml:28-36`), and `Indexer_embedding_queue.batches` raises on invalid batch size (`indexer_embedding_queue.ml:81-89`). For a library, typed `result` errors are safer.

---

### Code Patterns

**1. Repeated `String.sub` scanning is pervasive in hot parser paths.**
Inline delimiter scanning and block parsing repeatedly allocate substrings (`parser_inline.ml:98-105`, `parser_inline.ml:202-232`, `parser.ml:17-85`). This is acceptable for small notes but can become costly on large vault files.

**Suggestion:** for parser hot paths, prefer index ranges and create substrings only at AST boundaries.

**2. `uniq` is O(n²).**
`uniq` checks `List.exists` for every element (`indexer.ml:108-112`). Tags and links are usually small, but vault-scale indexing can accumulate many.

**Suggestion:** use `Set.Make(String)` or a `Hashtbl` preserving insertion order.

**3. Resolver sorting recomputes uniqueness during comparisons.**
`candidate_sort` calls `shortest_unique_suffix_length`, which rebuilds `all_paths` and scans suffixes (`indexer_link_resolver.ml:41-67`). Sorting can multiply this cost.

**Suggestion:** precompute each candidate’s sort key once.

**4. Effects are mostly placed sensibly, but not consistently.**
Parser and transformations are pure, satisfying `inv-e2nv`. `Indexer.index_vault` and `Note.create` return `Effect.t`. But `Vault.walk_files`, `Note.update`, and `Note.show` perform filesystem I/O and return plain `result` (`vault.ml:134-165`, `note.ml:617-670`). That may be a deliberate “sync library” choice, but it is not fully aligned with `inv-e1mu`.

**Suggestion:** define a clear rule: either all runtime I/O returns `Effect.t`, or only async/externally scheduled I/O does.

---

### Redundancy

**1. Note metadata extraction is duplicated.**
`note_candidate_of_file` and `index_file_sync` both compute relative path, note ID, H1 title, display title, aliases, created, tags, and frontmatter-derived values (`indexer.ml:470-518`, `indexer.ml:791-845`).

**Suggestion:** centralize into `extract_note_metadata : relative:string -> Document.t -> metadata`.

**2. Timestamp formatting is duplicated.**
`Note.pad2` / `timestamp` / `iso8601` (`note.ml:1-10`), `Indexer_freshness.timestamp_of_mtime_ms`, and `Output.Stderr.timestamp` each format time separately.

**Suggestion:** introduce a small `Time_format` module.

**3. String-search helpers are duplicated.**
There is `String_util.contains_substring`, `Parser_inline.find_from`, and `Cypher.find_substring`, all hand-rolled substring searches.

**Suggestion:** keep one helper or use stdlib search primitives consistently.

**4. Cypher execution loops are repetitive.**
There are many `List.fold_left` patterns that bind `result` and call `exec` (`indexer.ml:318-347`, `indexer.ml:384-459`, `indexer.ml:626-639`, `indexer.ml:671-695`).

**Suggestion:** add `Result.List.iter` / `fold` helpers and batch more writes through `UNWIND`.

---

### Naming & Documentation

**1. “bulk” names are misleading in several functions.**
`create_has_sections_bulk`, `create_parent_sections_bulk`, `create_has_blocks_bulk`, `create_tags_bulk`, and `create_links_bulk` mostly loop and execute one query per item (`indexer.ml:318-347`, `indexer.ml:384-459`, `indexer.ml:626-639`). Only `create_sections_bulk` and `create_blocks_bulk` actually use `UNWIND`.

**Suggestion:** either make them truly bulk or rename to `create_*`.

**2. Public `.mli` documentation is sparse.**
`position.mli` and `db.mli` have useful comments, but many public functions in `parser.mli`, `search.mli`, `note.mli`, and `indexer.mli` have no doc comments.

**Suggestion:** document invariants and failure modes for public entry points.

**3. Some names hide important behavior.**
`title` in indexer code is both display title and link-match title; `fresh` performs I/O and DB reads; `create_note` also promotes ghost state by merging into an existing row indirectly.

**Suggestion:** use names like `display_title`, `h1_title`, `is_file_fresh_snapshot`, and `upsert_indexed_note`.

---

### Testing Gaps (inferred)

High-value tests to add:

1. Parser round-trip (`parse -> emit -> parse`) for code spans containing backticks, empty-ish code spans, nested emphasis, wikilinks with formatted aliases, trailing block IDs with spaces, and block IDs inside aliases.

2. Position tests for nested blockquotes, callouts, nested lists, and footnote continuations. Assert original byte offsets, especially for block IDs.

3. ATX heading edge tests: `#`, `##`, `# ###`, `# title ###`, `# title###`, and indented headings.

4. Fenced code tests with different opening/closing fence lengths, trailing text on closing fence, >3-space indentation, unclosed fences, and tilde/backtick mismatch.

5. Frontmatter rejection tests for anchors/tags/aliases in keys and values, malformed flow lists, quoted keys with colons, block scalars, nested lists/objects, CRLF frontmatter-only files.

6. Indexing order tests: A links to B where A sorts before B; A links to `B#Heading`; A links to `B#^block`; B later appears; B has frontmatter title different from H1.

7. Locking tests for concurrent `index_vault` / `embed_pending`, requiring non-blocking failure if `inv-iaem` is desired.

8. Search determinism tests for BM25 and vector ties.

9. FTS/vector index availability tests while indexing/embedding is in progress.

10. Unicode tests for wikilink targets, aliases, headings, tags, and case-folding.

---

## 3. AI Slop Review

### Finding 1: Copy-paste delimiter parser — medium

* **Location:** `parser_inline.ml:402-450`
* **Pattern:** Copy-paste with minor variations.
* **Severity:** medium
* **Details:** The `*`, `_`, triple, double, and highlight branches repeat the same control structure with small delimiter differences.
* **Suggestion:** parameterize delimiter families: delimiter string, width, intraword rule, close validation, AST constructor. This will also make CommonMark delimiter-run fixes easier.

### Finding 2: Duplicated note metadata extraction — major

* **Location:** `indexer.ml:470-518` and `indexer.ml:791-845`
* **Pattern:** Repetitive block structure / copy-paste with semantic drift.
* **Severity:** major
* **Details:** Candidate extraction and actual indexing compute note IDs, H1 titles, display titles, aliases, and frontmatter data separately. This contributed to the H1/frontmatter-title bug.
* **Suggestion:** create one metadata extractor and reuse it in both candidate planning and file indexing.

### Finding 3: “Bulk” functions that are not bulk — medium

* **Location:** `indexer.ml:318-347`, `indexer.ml:384-459`, `indexer.ml:626-639`
* **Pattern:** Misleading abstraction / repetitive query loops.
* **Severity:** medium
* **Details:** Several `*_bulk` functions execute one DB statement per edge/tag.
* **Suggestion:** either rename them or convert them to `UNWIND $rows` writes.

### Finding 4: Hand-rolled JSON wrapper around Yojson — minor

* **Location:** `output.ml:1-45`
* **Pattern:** Gratuitous abstraction.
* **Severity:** minor
* **Details:** The project depends on Yojson but defines its own JSON AST and converters. This adds another JSON representation that downstream modules must learn.
* **Suggestion:** use `Yojson.Safe.t` directly, or keep `Output.Json` but make it a very thin boundary type with fewer conversions.

### Finding 5: Skeletal health module — medium

* **Location:** `health.ml:43-62`
* **Pattern:** Placeholder/skeletal implementation.
* **Severity:** medium
* **Details:** `inv-h2dc` describes many doctor checks, but the library module only exposes generic query helpers and embedding coverage. The real orchestration may be in excluded CLI code, but this module looks underdeveloped relative to the invariant.
* **Suggestion:** add a `run_checks` library function returning stable check IDs for vault discovery, config, DB, schema, embedding config, indexes, and API key presence.

### Finding 6: Custom list batching helpers — cosmetic

* **Location:** `indexer_embedding_queue.ml:74-89`
* **Pattern:** Gratuitous abstraction.
* **Severity:** cosmetic
* **Details:** `take_loop`, `take`, and `batches` are simple list chunking helpers, but they are isolated and not reused broadly.
* **Suggestion:** keep if avoiding dependencies is intentional; otherwise use or add a shared list utility module.

### Finding 7: Duplicate timestamp formatting — minor

* **Location:** `note.ml:1-10`, `output.ml:66-74`, `indexer_freshness.ml:56-62`
* **Pattern:** Duplicate helper functions.
* **Severity:** minor
* **Details:** Multiple modules format dates/timestamps by hand.
* **Suggestion:** centralize timestamp formatting and timezone policy.

### Finding 8: String-search helpers repeated — minor

* **Location:** `string_util.ml:1-10`, `parser_inline.ml:8-15`, `cypher.ml:47-55`
* **Pattern:** Duplicate helper functions.
* **Severity:** minor
* **Details:** Three substring scanning helpers exist with similar implementations.
* **Suggestion:** keep one tested helper and reuse it.

### Finding 9: Overly stringly Cypher construction — medium

* **Location:** `indexer.ml:238-459`, `indexer.ml:613-724`, `search.ml:80-185`, `graph_query.ml:55-118`
* **Pattern:** Repetitive block structure / brittle string literals.
* **Severity:** medium
* **Details:** Schema-critical relationships and columns are repeated as raw Cypher strings across modules. This increases drift risk.
* **Suggestion:** define constants for labels, relationship names, and common query fragments, or build small typed query helpers.

### Finding 10: Frontmatter parser accepts malformed constructs instead of rejecting — medium

* **Location:** `frontmatter.ml:170-186`, `frontmatter.ml:104-140`
* **Pattern:** Defensive but useless checks / placeholder normalization.
* **Severity:** medium
* **Details:** Colonless flow-object fields become null and empty list items disappear. This looks like “make it work” parsing rather than a strict supported subset.
* **Suggestion:** reject malformed subset syntax explicitly.

### Finding 11: `Mode.resolve` has surprising conflict behavior — minor

* **Location:** `output.ml:55-62`
* **Pattern:** Inconsistent style / defensive policy without explanation.
* **Severity:** minor
* **Details:** `json=true` and `pretty=true` resolves to `Pretty`, although `inv-o2qy` says `--json` forces JSONL and `--pretty` forces pretty. The CLI may disallow both, but this function silently chooses one.
* **Suggestion:** return an error on conflicting flags, or document precedence.

### Finding 12: Repeated manual `Result.bind` folds — minor

* **Location:** `indexer.ml:318-347`, `indexer.ml:671-695`, `graph_query.ml:26-53`
* **Pattern:** Redundant pattern matching.
* **Severity:** minor
* **Details:** The same “fold until error” pattern is implemented repeatedly.
* **Suggestion:** add `Result_list.fold_left` / `iter` helpers.

### Finding 13: Resolver sort key recomputation — medium

* **Location:** `indexer_link_resolver.ml:41-72`
* **Pattern:** Looks-correct but inefficient generated-style implementation.
* **Severity:** medium
* **Details:** The sort comparator recomputes suffix uniqueness repeatedly, including full `all_paths` reconstruction.
* **Suggestion:** precompute candidate sort keys in the resolver index.

### Finding 14: Sparse public documentation — minor

* **Location:** `parser.mli`, `indexer.mli`, `search.mli`, `note.mli`
* **Pattern:** Under-documented public surface.
* **Severity:** minor
* **Details:** Types and functions are exposed without explaining invariants, side effects, or error conditions.
* **Suggestion:** add doc comments with invariant IDs where behavior is contractually important.

### Finding 15: Mixed pure/effectful style — medium

* **Location:** `vault.ml:134-165`, `note.ml:617-670`, `indexer.ml:913-1022`
* **Pattern:** Inconsistent style.
* **Severity:** medium
* **Details:** Some I/O entry points return `Effect.t`; others do synchronous I/O and return plain `result`. The invariants emphasize effect placement, so the inconsistency should be intentional and documented.
* **Suggestion:** establish a module-level rule for sync vs effectful I/O.

### Finding 16: Comments are mostly absent due packed-source stripping — cosmetic

* **Location:** repository-wide
* **Pattern:** Not excessive commentary; rather, insufficient rationale remains.
* **Severity:** cosmetic
* **Details:** The packed source says comments were removed, so I cannot fairly judge excessive AI comments. The remaining code would benefit from “why” comments in the parser, lock, and index-rebuild sections.
* **Suggestion:** add targeted comments for non-obvious choices, not line-by-line restatements.

### Summary

* **Total AI slop findings:** 16
* **By severity:** cosmetic 2, minor 6, medium 7, major 1

 Thermo-Nuclear Review: Pending Diff on master

 Scope: ~3.7k lines changed across 35 files + 14 new modules; net +762 LOC.
 lib/nema/parser.ml shrank 1000→664; lib/nema/indexer.ml shrank 1363→1292.
 Decomposition added: parser_{inline,line,reference},
 indexer_{ast_collect,embedding_provider,embedding_queue,freshness,frontmatter,link_reso
 lver,sections}, and three trivial utility modules slug / string_util / unicode_string.

 Bottom line: do not approve as-is. The decomposition is mostly in the right direction,
 but the cut wasn't taken far enough, and several of the new helpers introduce thin
 wrappers, magic, or partially-initialized types that the diff should not be normalizing
 into the codebase. There are clear code-judo moves still on the table.

 ────────────────────────────────────────────────────────────────────────────────

 1. Structural regressions and missed code-judo

 ### 1.1 — Indexer.embedding_provider and Indexer_embedding_provider.openrouter are
 duplicate types stitched together by an identity wrapper

 lib/nema/indexer.ml:1282-1290:

 ```ocaml
   let openrouter_embedding_provider client ~api_key ~model_id ~dimensions =
     let provider =
       Indexer_embedding_provider.openrouter client ~api_key ~model_id ~dimensions
         ~embedding_error:(fun message -> Embedding_error message)
     in
     { model_id      = provider.model_id;
       dimensions    = provider.dimensions;
       config_hash   = provider.config_hash;
       embed         = provider.embed; }
 ```

 Indexer_embedding_provider.openrouter returns a record with the same four fields,
 parameterized only by 'error. The new module's only purpose is to be flipped into
 Indexer.embedding_provider immediately. This is exactly the "thin wrapper / identity
 abstraction" anti-pattern the skill flags.

 Fix: delete the helper module and inline its body (~30 lines) into
 Indexer.openrouter_embedding_provider. The 'error parameterization is buying nothing —
 there is one caller, one error type. If the goal is to keep "build the request / decode
 the response" out of indexer.ml, do that with a private function, not a parallel record
 type.

 ### 1.2 — indexer.ml is still 1292 lines after the refactor; the obvious next cut
 wasn't taken

 The skill's hard rule: do not let a file sit above 1000 lines without a strong reason.
 This one was over 1k before and the refactor preserved that. There are two clear,
 mechanical extractions left:

 - Lines ~228-720 are ~500 lines of one-shot Cypher write helpers: create_note,
 update_note_created, update_note_json, create_sections_bulk, create_has_sections_bulk,
 create_parent_sections_bulk, create_blocks_bulk, create_has_blocks_bulk,
 create_tags_bulk, create_ghost_notes_bulk, create_links_bulk, create_section_link,
 create_section_and_block_links, promote_ghost_notes, cleanup_note,
 delete_indexed_note*, indexed_note_paths. They're cohesive, share no state, and have
 one logical owner: extract them into indexer_writes.ml.
 - Lines ~1024-1180 belong to embedding persistence, not the indexer: sections (read
 query), update_embedding, cache_id, vector_of_db_value, cached_embedding,
 write_embedding_cache, apply_batch. There is already an Indexer_embedding_queue for
 non-DB queue concerns; the persistence half should be its sibling
 (indexer_embedding_writes.ml).

 After both cuts, indexer.ml becomes purely orchestration — well under 700 lines. As-is
 the file is a strong code-quality smell that the diff actively normalizes.

 ### 1.3 — index_file_sync repeats match document.frontmatter with four times

 lib/nema/indexer.ml:791-913:

 ```ocaml
   let note_id = match document.frontmatter with
     | Some frontmatter -> (match yaml_string "id" ... with ...)
     | None -> ...
   in
   let title = match document.frontmatter with ...
   let frontmatter = frontmatter_fields document.frontmatter in
   let created = match document.frontmatter with | None -> None | Some f -> ...
   let aliases = match document.frontmatter with | None -> [] | Some f -> ...
   let frontmatter_tags = match document.frontmatter with | None -> [] | Some f -> ...
 ```

 This is the textbook "repeated conditionals signal a missing model" pattern. The whole
 122-line orchestration is also intermixed with a 17-step let* () = ... chain. The clean
 structure is:

 ```ocaml
   type note_metadata = {
     id : string; title : string; created : string option;
     aliases : string list; frontmatter_tags : string list;
     fields : (string * string) list;
   }
   val Note_metadata.of_document : Ast.document -> relative:string -> path:string ->
 h1_title:string option -> note_metadata
 ```

 Then index_file_sync reduces to: parse → build metadata → resolve links → run
 transaction. The transaction body becomes a simple list of writes (or a single
 write_indexed : Db.Connection.t -> indexed -> result), where indexed is a record
 holding everything that was computed. That separates "what to persist" from "how it's
 persisted" and makes both halves trivially testable. Right now they're tangled.

 ### 1.4 — Indexer_embedding_queue.section.section_payload is structurally lying

 lib/nema/indexer.ml:1059:

 ```ocaml
   section_payload = section_text;  (* placeholder, overwritten below *)
   ...
   |> Indexer_embedding_queue.attach_payloads
 ```

 The required field section_payload is initialized with the wrong value, then
 re-computed by an external pass. Anyone reading section reasonably has to ask "what's
 the difference between section_text and section_payload, and why is one a placeholder
 of the other?". Make that distinction explicit:

 ```ocaml
   type raw_section = { ... ; section_text : string }                 (* read from DB *)
   type ready_section = { raw : raw_section ; payload : string }      (* after attach *)
   val attach_payloads : raw_section list -> ready_section list
 ```

 This is a model-illegal-states-out-of-existence move — the rest of the embedding
 pipeline can be typed against ready_section and the placeholder pattern disappears.

 ### 1.5 — Embedding_config hash is computed by mutating Config.default with two fields

 lib/nema/indexer_embedding_provider.ml:30-37:

 ```ocaml
   let config_hash =
     Embedding_config.(
       (of_config { Config.default with
                    embedding_model = model_id;
                    embedding_dimensions = dimensions; }).hash)
 ```

 The hash inputs (per embedding_config.ml) are provider, model, dimensions,
 document_input_type, query_input_type, payload_version. Two of those (model,
 dimensions) come from the call site; the others are inherited from Config.default. In
 practice this happens to work because Config.default.embedding_provider = "openrouter"
 matches the only provider we have today, but the design quietly assumes that. The day
 someone adds a second provider or changes Config.default.embedding_provider for any
 reason, vector hashes will silently mismatch what's in the DB.

 Either:
 - Add Embedding_config.for_openrouter ~model_id ~dimensions : t that explicitly sets
 provider = "openrouter", and use that, or
 - Have the embedding provider take a real Embedding_config.t and stop reaching into
 Config.default.

 This is a hidden boundary leak: provider construction reaches across to global config
 defaults to compute identity. Make the boundary explicit.

 ### 1.6 — Slug.heading silently destroys non-ASCII headings

 lib/nema/slug.ml:

 ```ocaml
   let ascii_words text = (* keeps only [A-Za-z0-9-]; everything else → '-' *)
   let heading text = ascii_words text
 ```

 Used in Indexer_sections.unique_heading_id (indexer_sections.ml:42), where empty slugs
 fall through to "section". Result: every heading consisting of non-ASCII characters
 (Polish, Cyrillic, CJK, accented Latin) collides on section, section-2, section-3, ….
 The codebase already pulls uucp/uutf in for Unicode_string.lowercase; the slug should
 at minimum lowercase + NFKD-decompose + drop combining marks before its ASCII filter,
 or accept any Unicode letter category. As-is, this is a behavioral regression hidden
 inside a "trivial helper" module.

 (Slug.filename has the same bug, but at least its fallback "note" is a single-file
 concern; heading is per-section.)

 ### 1.7 — Indexer_link_resolver builds three Hashtbls then ignores them on the prefixed
 path

 lib/nema/indexer_link_resolver.ml:104-130:

 ```ocaml
   type index = { all : ...; by_filename : ...; by_alias : ...; by_title : ... }
   let resolve index target =
     match path_prefix target with
     | None    -> (* uses by_filename / by_alias / by_title *)
     | Some _  -> (* scans index.all 3× with linear filters *)
 ```

 The Hashtbls are dead weight when the wikilink contains a /. Worse, on the unprefixed
 path choose_candidate still calls shortest_unique_suffix_length which is O(n²) per call
 (it does List.map (… |> lowercase) all per invocation, then a find_opt over suffixes).
 Since candidate_sort calls it inside List.sort's comparator, the total cost is O(n³ log
 n) per resolve. That's "fine on tiny vaults, trap on real ones."

 Either:
 - Precompute shortest_unique_suffix_length once at build time, store it in the
 candidate, and have candidate_sort read it; or
 - Drop the Hashtbls entirely and live with List.filter if vaults stay small (then index
  collapses to note_candidate list and build/resolve get much shorter).

 Pick one model. Right now the module pretends to be indexed but isn't.

 ### 1.8 — Three single-function utility modules is over-modularization

 lib/nema/string_util.{ml,mli} (1 function), lib/nema/unicode_string.{ml,mli} (1
 function), lib/nema/slug.{ml,mli} (2 functions). Each carries a .mli file. That's six
 new files for ~40 lines of code. AGENTS.md asks for direct, boring code; this is the
 opposite.

 Either consolidate them into a single string_util.ml (lowercase, contains_substring,
 slug_filename, slug_heading) or inline the call sites. As a side benefit, one canonical
 home makes #1.6 a one-line fix instead of an architectural debate.

 Also: String_util.contains_substring is O(n × m) with a String.sub allocation per index
 step. Used at parser.ml:351 and :363 inside HTML-block detection (called per line).
 Replace with a non-allocating scan; this is the kind of helper that's easy to write
 once and worth doing right.

 ### 1.9 — Indexer_embedding_queue.take / batches are list-utility, not embedding-queue
 logic

 indexer_embedding_queue.ml:71-91:

 ```ocaml
   let take n items = ...
   let batches size items = ...
 ```

 These are generic chunking primitives. They are also called once from indexer.ml:1265
 (Indexer_embedding_queue.take concurrency batches), where concurrency and batches
 aren't even embedding-queue concepts — take is being used as a generic windowing
 function over a list of batches. This is logic in the wrong layer. Move to a
 list_util.ml (or fold into a single util module per #1.8) or, better, inline at the
 call site since the run loop is the only consumer.

 The earlier commit 2f75030 refactor: extract shared 'take' helper, remove dead
 ?concurrency parameter suggests this take was supposed to be the canonical one. Now
 there's a take shaped slightly differently inside the queue module. Pick one.

 ### 1.10 — Indexer_sections.frontmatter_only_body_start re-scans for ---/...

 lib/nema/indexer_sections.ml:21-39 reimplements a tiny YAML-fence finder. The parser
 already locates frontmatter spans (Parser.parse_frontmatter); the parsed Ast.document
 should carry the frontmatter byte span (start/end), and Indexer_sections.build should
 use that directly. As-is, two pieces of code claim to know where frontmatter ends and
 they can disagree.

 This is a clean code-judo move: Ast.document already has frontmatter : Ast.frontmatter
 option; give it a body_start : int (or expose frontmatter.position.end_offset) and
 delete the rescanner.

 ### 1.11 — Indexer.section is re-exported with a duplicate definition

 indexer.ml:1024:

 ```ocaml
   type section = Indexer_embedding_queue.section = {
     section_id : ...; note_id : ...; ...  (* full record copied verbatim *)
   }
 ```

 Same for note_candidate (line 462) and indexed_section (line 156). These transparent
 re-exports duplicate the field list; if a field is added in one place and not the
 other, OCaml catches it, but the cognitive cost of maintaining two parallel definitions
 is real. Pick a canonical home and module Section = Indexer_embedding_queue (or type
 section = Indexer_embedding_queue.section without the = { ... } redefinition, which is
 allowed when the inner module's type is re-exported by the .mli).

 This is minor compared to #1.1–#1.6 but lands the same lesson: don't normalize
 duplicate definitions into the codebase.

 ────────────────────────────────────────────────────────────────────────────────

 2. Things that are fine

 - The parser split into parser_inline / parser_line / parser_reference is genuine
 simplification: parser.ml shrank from 1000→664 lines and the inline state machine has
 one clear home.
 - Indexer_ast_collect, Indexer_freshness, Indexer_sections are well-scoped.
 - The 300-line parse_inlines loop in parser_inline.ml is irreducibly branchy —
 CommonMark inline parsing always is. The emit_delimited / emit_single_delimited helpers
 already capture the repeated patterns. I would not push to decompose this further.

 ────────────────────────────────────────────────────────────────────────────────

 3. Approval bar

 Blockers (must address before merge):

 - #1.1 — delete the Indexer_embedding_provider identity wrapper or have it return
 Indexer.embedding_provider directly.
 - #1.2 — extract the ~500 lines of Cypher write helpers and the ~150 lines of embedding
 persistence so indexer.ml lands under 1000 lines.
 - #1.3 — kill the four duplicate match document.frontmatter blocks; introduce
 Note_metadata.
 - #1.4 — fix the placeholder section_payload; make payload-attached vs raw distinct in
 the type.
 - #1.5 — stop computing the embedding config hash by reaching into Config.default; the
 openrouter assumption is implicit.
 - #1.6 — Slug.heading must not silently collide all non-ASCII headings.

 Strongly recommended (don't merge with multiple still open):

 - #1.7 — Indexer_link_resolver: pick "indexed by hashtable" or "linear scan", don't
 ship both half-built.
 - #1.8 — collapse slug / string_util / unicode_string into one utility module; replace
 the O(n·m)-with-allocation contains_substring.
 - #1.9 — take/batches don't live in the embedding queue.
 - #1.10 — let Ast.document expose where the frontmatter ends; delete the re-scanner.
 - #1.11 — drop the duplicate transparent type re-exports.

 The diff is heading the right way — the parser split in particular is good — but it
 preserves too much incidental complexity in indexer.ml, ships a couple of
 structurally-lying types (section.section_payload, embedding_provider duplicate
 record), and lands two real latent bugs (Slug.heading for non-ASCII, embedding config
 hash silently inheriting from Config.default). Fix the blockers, take the second cut on
 indexer.ml, and this becomes a clean merge.
