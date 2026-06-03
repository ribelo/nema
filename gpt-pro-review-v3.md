
# Nema Library Review

Reviewed source: uploaded packed library snapshot. Line references below use the per-file line numbers from the packed source entries. 

## 1. Correctness Review

### Parser

**Major — inline delimiter matching is not syntax-aware, so nested code/link/math can prematurely close emphasis or strong.** In `parser.ml:L319-L345`, strong parsing finds the next raw `"**"` with `find_from`; it does not skip code spans, wikilinks, links, math, or escaped delimiters. For example, `**a \`**` b**`will close at the`**`inside the code span instead of the intended final delimiter. The same issue exists for triple emphasis/strong,`_`, `==`, and `$`branches at`parser.ml:L319-L431`. This violates the AST faithfulness needed by `inv-p2bh`.

**Major — `_` emphasis is parsed inside words, contrary to CommonMark-style delimiter rules.** The `_` branch at `parser.ml:L393-L412` accepts any later single underscore that is not adjacent to another underscore. `foo_bar_baz` becomes text `foo` + emphasis `bar` + text `baz`, which CommonMark does not allow for intraword underscores. This creates false inline structure and unstable emit behavior.

**Major — wikilink aliases are stored as raw strings, so formatted aliases are not part of the inline AST.** `parse_wikilink` splits `body` into `target_part` and `alias` as `string option` at `parser.ml:L143-L157`; the `Ast.wikilink.alias` field is also a `string option` (`ast.ml:L32-L37`). `[[note#^id|**alias**]]` therefore does not contain a `Strong` node for the alias. It may round-trip textually, but the parser does not produce the “full inline AST” promised by `inv-p2bh`.

**Medium — `extract_trailing_block_id` cannot extract a trailing block ID inside a wikilink alias.** The extraction function recurses into `Dataview_field`, `Emphasis`, `Strong`, `Highlight`, `Markdown_link`, and `Image`, but not `Wikilink` or `Embed` (`parser.ml:L464-L508`). Since wikilink alias text is raw anyway, `[[note|text ^id]]` cannot expose `^id` as a trailing block ID.

**Medium — Dataview inline fields are over-eager and miss common bracketed forms.** The `::` branch at `parser.ml:L447-L459` turns the rest of the line into one `Dataview_field` if the current text segment before `::` is nonempty. That means bracketed Dataview syntax like `[key:: value]` is parsed as key `"[key"` with value `"value]"`, and arbitrary `foo:: bar` inside normal prose becomes a field. The implementation should explicitly support Obsidian/Dataview field forms rather than treating any `::` as terminal syntax.

**Medium — autolinks at the beginning of a line are parsed as HTML blocks, not inline autolinks.** `parse_non_heading` dispatches any line whose trimmed text starts with `<` to `parse_html_block` (`parser.ml:L754-L757`). A paragraph containing only `<https://example.com>` will therefore become `Html_block`, bypassing the inline autolink parser at `parser.ml:L279-L290`.

**Medium — HTML block detection is too broad and too shallow.** `html_block_closer` treats tags by simple prefix checks such as `String.starts_with ~prefix:("<" ^ tag)` (`parser.ml:L600-L612`), so names like `<divergent>` match `<div`. For unknown inline tags such as `<span>text</span>`, `parse_non_heading` still routes the line to `parse_html_block`, then collects until a blank line (`parser.ml:L807-L845`). This over-classifies inline HTML as block HTML.

**Major — a file containing only `---` at byte 0 is a parse error rather than a thematic break.** `parse_frontmatter` treats the first exact `---` line as frontmatter start unconditionally (`parser.ml:L974-L990`). With no closing delimiter, it returns `"unterminated frontmatter"`. That means a valid Markdown file containing only a thematic break at the start fails the parser. This is a direct edge-case failure called out in the review prompt and conflicts with robust parsing under `inv-p2bh`.

**Medium — setext headings are recognized after any previous line, not only paragraph-like content.** `parse_blocks` turns any `line :: marker :: rest` into a setext heading if `marker` is `---` or `===`, unless the first line is a fence (`parser.ml:L688-L701`). A list marker followed by `---`, an HTML block opener followed by `---`, or other non-paragraph constructs can be misparsed as headings.

**Medium — fenced code closing requires exact fence length rather than same character and length ≥ opening.** The closing check requires `closing = fence` (`parser.ml:L728-L730`). CommonMark accepts a closing fence with the same marker character and at least the opening length. For example, an opening ` ``` ` can be closed by ` ```` `; this parser will treat it as unclosed.

**Medium — indented code blocks do not allow blank lines or continuation.** `parse_indented_code` only collects consecutive lines for which `indented_code_line` returns `Some` (`parser.ml:L861-L877`). Blank lines inside an indented code block terminate it, which is not CommonMark-compatible.

**Major — list parsing only handles nested marker lines, not continuation blocks.** `parse_list` stops as soon as a non-marker line appears (`parser.ml:L885-L929`). It cannot attach continuation paragraphs, code blocks, blockquotes, or blank-line-separated loose items to the preceding list item. This is a large correctness gap for nested notes.

**Medium — blockquotes are stored as opaque strings and are not recursively block-parsed.** `parse_block_quote` strips quote markers and stores `Ast.Block_quote contents` as a string (`parser.ml:L799-L805`). Lists, code blocks, nested blockquotes, inline links, and headings inside a blockquote are not represented as AST blocks. This weakens indexing and round-trip semantics for `inv-p2bh` and `inv-p4dl`.

**Medium — callout body content is opaque and only the title is inline-parsed.** `parse_callout` parses `title` as inlines, but `contents` remains a raw string (`parser.ml:L772-L797`). Links, tags, tasks, embeds, and block IDs inside callout bodies are not collected by the indexer, because `collect_block` only traverses callout titles (`indexer.ml:L150-L156`).

**Medium — footnote definitions only support a single line.** `parse_footnote_or_paragraph` parses `[^label]: content` from one line only (`parser.ml:L847-L858`). Indented continuation lines are not consumed into the footnote definition.

**Minor — ATX headings strip closing hashes, but the emitted heading may not preserve empty-heading edge cases.** `atx_heading` accepts empty heading content and strips closing hashes (`parser.ml:L510-L540`). This mostly works, but because the emitter always writes `String.make level '#' ^ " " ^ emit_inlines content` (`emitter.ml:L77-L80`), an input like `###` becomes `### ` on emit. It may reparse, but byte-level fidelity is not maintained.

**Medium — math span parsing is a raw next-dollar search.** The `$` branch uses `String.index_from_opt` for the next `$` (`parser.ml:L424-L431`) without checking escaping, whitespace, or double-dollar block context. This will misparse currency/prose and nested code cases.

**Medium — pipe tables are not implemented.** There is no table block in `Ast.block_value` (`ast.ml:L73-L88`) and no table recognition in `parse_non_heading` or `parse_paragraph`. Given the prompt’s CommonMark + Obsidian scope, this is a feature gap rather than an internal logic bug, but it should be documented or tested as unsupported.

### Frontmatter

**Major — the YAML subset accepts malformed numbers.** `is_number` allows multiple dots after the first digit (`frontmatter.ml:L17-L30`), so `1.2.3` becomes `Yaml_number`. Later JSON views may throw or silently stringify depending on the path (`json_view.ml:L28-L36`, `indexer.ml:L177-L189`). The parser should reject malformed numbers with a `Parse_error`.

**Medium — unsupported YAML features are only rejected when they are the first non-space character of the value.** `reject_yaml_feature` checks `text.[0]` only (`frontmatter.ml:L53-L62`). Values like `key: value &anchor`, `key: value !tag`, or flow items containing anchors after a scalar are accepted as strings. That weakens `inv-p6fn`.

**Medium — common list-of-object syntax is not parsed.** A list item like `- key: value` is parsed by `parse_value` as a scalar string, because only flow objects `{...}` and nested objects after an empty `-` are recognized (`frontmatter.ml:L244-L263`). If the supported subset includes nested objects inside lists, this is incomplete.

**Medium — quoted YAML strings are unquoted but not unescaped.** `unquote` simply removes matching quotes (`frontmatter.ml:L41-L47`). Escapes such as `\"`, `\\`, or `\n` remain literal. That is acceptable only if explicitly documented as a non-YAML string subset; otherwise it violates the expectation of YAML subset parsing in `inv-p6fn`.

**Minor — comments are only recognized as whole-line comments after indentation.** `row_of_line` skips lines whose content starts with `#` (`frontmatter.ml:L160-L168`), but inline comments are treated as part of values. This is probably acceptable for a narrow subset, but should be specified.

### Block parsing

**Major — frontmatter and thematic breaks are ambiguous at file start and currently biased toward frontmatter parse failure.** See `parse_frontmatter` at `parser.ml:L974-L990`. A robust implementation should either require a valid closing delimiter before committing to frontmatter, or treat a lone first-line `---` as `Thematic_break`.

**Medium — blockquote stripping fails for indented quote markers.** `collect_quoted` includes lines whose trimmed text starts with `>` (`parser.ml:L764-L770`), but `strip_quote` only strips when the original string starts with `"> "` or equals `">"` (`parser.ml:L594-L598`). An indented quote line like `"  > text"` is collected but not stripped correctly.

**Medium — fenced code block contents and emitter can concatenate the closing fence onto the last content line.** Unclosed fences are parsed by collecting the rest of the file (`parser.ml:L721-L737`). If the last content line lacks a newline, `emit_block` writes `contents ^ fence` with no inserted newline (`emitter.ml:L83-L89`), producing invalid/changed Markdown.

**Medium — paragraphs stop before any setext marker line, even when the marker should be paragraph text.** `parse_paragraph` refuses to collect a line if `setext_marker next <> None` (`parser.ml:L946-L957`). This interacts badly with lines of dashes used as prose or with table separators.

### Link Resolution

**Major — same-run link resolution is based on a stale candidate snapshot.** `index_vault_sync` computes `candidates_result = query_note_candidates conn` once before iterating files (`indexer.ml:L1009-L1011`) and passes the same candidate list into every `index_file_sync` call (`indexer.ml:L1036-L1038`). On a fresh vault, links cannot resolve to aliases, H1s, or folder-scoped filenames of files indexed later in the same run. Many links become ghosts permanently unless the target’s unresolved string exactly equals the future `Note.id`. This violates `inv-l1qy`, `inv-l2rz`, `inv-g8ow`, and `inv-g9px`.

**Major — reindexing a note deletes incoming `LinksTo` and `Embeds` edges from other notes.** `cleanup_note` deletes `MATCH (:Note)-[r:LinksTo]->(n:Note {id: $note_id}) DELETE r` and the analogous `Embeds` edge (`indexer.ml:L771-L786`). When note B is reindexed, all links from A to B are removed, but A is not necessarily reindexed. This breaks graph completeness and determinism.

**Major — frontmatter ID changes leave stale `Note` rows behind.** Freshness is keyed by `relative_path` (`indexer.ml:L974-L982`), but `index_file_sync` cleans up only the new `note_id` (`indexer.ml:L867-L873`, `indexer.ml:L937-L947`). If a file’s `frontmatter.id` changes, the old `Note` row with the same `relative_path` is not deleted by `cleanup_deleted_files`, because that path is still current (`indexer.ml:L816-L828`). This violates `inv-g0ad`.

**Medium — link matching is ASCII-case-insensitive, not Unicode-case-insensitive.** Candidate tables use `String.lowercase_ascii` (`indexer.ml:L591-L650`). Non-ASCII note names, aliases, and headings will not match case-insensitively, contrary to the Unicode edge case in the prompt and the spirit of `inv-l1qy`.

**Medium — shortest-unique-path resolution is approximated by shortest full relative path.** `candidate_sort` sorts by `String.length candidate_path_key` and then alphabetically (`indexer.ml:L617-L627`). That is not the same as computing the shortest unique suffix/path tiebreaker required by `inv-l2rz`.

**Medium — scoped alias/title resolution compares aliases and titles against only the basename.** For `[[folder/alias]]`, the code scopes candidates under `folder`, then compares aliases/titles to `target_key = lowercase basename` (`indexer.ml:L652-L678`). This may be intended, but it should be tested because it means path components are only a scope filter, not part of alias/title matching.

**Medium — unresolved ghost notes are created, but promotion is incomplete for many Obsidian links.** `create_ghost_notes_bulk` creates unresolved rows (`indexer.ml:L743-L754`), and `create_note` can promote when the real note has exactly the same ID (`indexer.ml:L375-L406`). It does not fix ghosts created from basename/alias/H1 fallbacks that later resolve to a different canonical `Note.id`.

**Medium — path traversal rejection is Unix-centric.** `contains_parent_segment` splits only on `'/'` (`indexer.ml:L79-L84`). On platforms or inputs using backslashes, `..` segments may evade detection. Absolute target rejection uses `Filename.is_relative`, which is platform-sensitive, but wikilink syntax often uses slash-like path strings independent of the host OS.

### Schema & Indexing

**Major — schema bootstrap does not create FTS or vector indexes.** `Schema.fts_index` and `Schema.vector_index` are defined (`schema.ml:L152-L163`), but `indexes` returns `[]` (`schema.ml:L165-L170`). `Db.open_fresh` runs only `Schema.ddl` (`db.ml:L123-L131`), so a newly initialized empty vault has no FTS/vector index until indexing or embedding later creates one. This conflicts with `inv-i7bj` and `inv-i8ck`.

**Major — FTS index is not rebuilt after deletion-only indexing runs.** `cleanup_deleted_files` can delete notes/sections (`indexer.ml:L816-L828`), but `index_vault_sync` only drops/recreates the FTS index when `summary.files_indexed > 0` (`indexer.ml:L1046-L1055`). If the only change is file deletion, the derived FTS index can remain stale, violating `inv-i7bj` and `inv-i8ck`.

**Major — embedding freshness ignores section content hash.** Structural reindexing updates `Section.content_hash` and `Section.text` (`indexer.ml:L434-L453`) but does not clear `embedding_model_id` or `embedding_config_hash`. `needs_embedding` only checks model/config hash (`indexer.ml:L1154-L1159`), so a changed section with the same ID and same embedding config can be skipped, leaving a stale vector. This violates `inv-i3xf`, `inv-i4yg`, and `inv-i8ck`.

**Major — no embedding cache keyed by `(content_hash, embedding_config_hash)` exists.** The implementation embeds based on row-level model/config fields (`indexer.ml:L1154-L1159`) and updates the section directly (`indexer.ml:L1185-L1202`). There is no cache table or lookup by `(content_hash, embedding_config_hash)`, despite `inv-i4yg`.

**Major — indexing lock invariant is not implemented in this library.** There is no `flock` acquisition around `index_vault`, `index_file`, or `embed_pending`. `inv-iaem` requires an exclusive lock on `<vault>/.nema/lock` for structural and embedding write phases.

**Medium — per-file structural writes are transaction-wrapped, but cleanup of deleted files is not.** `index_file_sync` uses `Db.Connection.transaction` (`indexer.ml:L934-L965`), satisfying `inv-i9dl` for a normal file reindex. Deletion cleanup runs through multiple `exec` calls outside a surrounding transaction (`indexer.ml:L799-L828`), so stale-note deletion can partially apply.

**Medium — `Note.created` is not cleared when frontmatter removes `created`.** `update_note_created` is a no-op for `None` (`indexer.ml:L408-L415`). Reindexing a note that used to have `created` but no longer does leaves the old DB column value intact, violating extracted-column correctness under `inv-g0ak`.

**Medium — duplicate block IDs are silently merged.** `create_blocks_bulk` uses `MERGE (b:Block {id: r.id})` where `id = note_id ^ "^" ^ block_id` (`indexer.ml:L486-L507`). Two blocks with the same `^id` in one note collapse into one `Block` row, with whichever text was last set. `LinksToBlock` then resolves ambiguously, violating `inv-l4tb` expectations.

**Medium — parent tag rows are incomplete for nested tags.** For `a/b/c`, `create_tags_bulk` creates a parent `:Tag {name: "a/b"}` but does not set that parent’s own `parent` to `"a"` unless `a/b` appears separately (`indexer.ml:L523-L551`). `inv-g0ah` says nested tags populate `parent` with the immediate ancestor.

**Medium — frontmatter JSON does not preserve raw frontmatter.** `frontmatter_fields` reparses and serializes frontmatter values to `Output.Json` (`indexer.ml:L191-L196`). Formatting, comments, duplicate keys, quoting style, and possibly numeric/date distinctions are lost. If `inv-g0ak`’s “full original frontmatter remains in `Note.frontmatter` unchanged” is intended literally, this is a violation.

**Minor — heading IDs are not uniqueness-adjusted.** `heading_id = slug heading` (`indexer.ml:L282-L295`) can duplicate within a note. The `Section.id` remains numeric and unique, but `heading_id` is not enough for stable anchor-like lookup if exposed later.

**Minor — empty/whitespace-only files lose whitespace section text.** For no blocks, `build_sections` sets the synthetic section start and end to `String.length source` (`indexer.ml:L298-L318`), so a whitespace-only file gets a synthetic section with empty text rather than the whitespace body. This is probably harmless for search but should be decided explicitly.

### Search

**Medium — BM25 query text is not escaped/tokenized beyond control-character rejection.** `bm25` passes the raw query string to `QUERY_FTS_INDEX` (`search.ml:L63-L89`). If LadybugDB FTS has reserved syntax, quotes, operators, or parser errors, user input can fail or mean something different from a literal search. The prompt explicitly asks whether it is tokenized/escaped; it is not.

**Medium — vector index health depends on indexes that may not exist.** `vector` expects `hnsw_section_embedding` (`search.ml:L147-L166`), but schema bootstrap does not create it and `embed_pending` only creates it when there are pending sections (`indexer.ml:L1306-L1312`). Empty or already-embedded vaults can miss the vector index.

**Minor — RRF formula is correct, but duplicate section IDs in an input list would be double-counted.** `rrf` adds a score for every occurrence in each ranked list (`search.ml:L168-L187`). If BM25 or vector search returns duplicate section IDs, RRF overweights them. If upstream indexes guarantee uniqueness, document that assumption.

**Medium — hydrated search hits do not compute a real heading breadcrumb.** `hydrate_hit` sets `heading_breadcrumb = heading` (`search.ml:L224-L240`). It ignores `ParentSection` ancestry, so nested H2/H3 hits cannot show `H1 > H2 > H3` even though embedding payload construction computes breadcrumbs elsewhere (`indexer.ml:L1078-L1116`).

**Good — backlink cap/order mostly matches `inv-sakt`.** `backlinks` returns incoming `LinksTo|Embeds`, `DISTINCT`, ordered by `src.title ASC, src.id ASC`, and applies `LIMIT $cap` (`search.ml:L189-L204`). It returns `[]` for `cap <= 0`.

### Cypher

**Major — mutating procedure detection misses dotted names.** `find_mutating_call` reads procedure names using `is_word`, which excludes `.` (`cypher.ml:L63-L97`). A call like `CALL db.CREATE_THING()` reads the procedure as `DB`, not `DB.CREATE_THING`, and `CREATE` is not caught as a standalone keyword because it is followed by `_`. This violates `inv-s7hq`.

**Medium — read-only validation does not ignore comments.** `find_keyword_outside_literals` skips string literals only (`cypher.ml:L44-L59`). `// CREATE` or `/* DELETE */` can cause false rejections; comment-contained mutating words are not Cypher mutations.

**Medium — property names can trigger false mutation rejection.** Since the keyword scan uses non-word boundaries, a property like `n.set` or map key `remove` may be rejected as `SET`/`REMOVE` even in a read-only expression (`cypher.ml:L26-L59`, `cypher.ml:L99-L110`).

**Major — return column extraction is a fragile source parser.** `return_columns` finds the first `RETURN` without skipping literals or comments and admits that it does not handle `WITH ... RETURN`, `UNION`, `RETURN *`, or `CALL ... YIELD ...` (`cypher.ml:L166-L186`). This can break valid read-only queries or decode the wrong columns.

### Graph Queries

**Medium — `links`/`backlinks` can return duplicate note IDs across edge types and section/block edges.** `Graph_query.links` concatenates four query results with `rows @ next` and no deduplication (`graph_query.ml:L26-L47`). That may be intended if edge kind matters, but consumers expecting note IDs can see duplicates.

**Medium — `orphans` includes all `Note` rows, including ghosts.** `note_ids` matches every `Note` (`graph_query.ml:L83-L87`). Depending on product semantics, unresolved ghost notes may appear as graph nodes rather than derived placeholders. If `orphans` is user-facing, it should likely filter `state = 'indexed'`.

### Edge Cases and Boundary Conditions

**Empty vault:** The indexer returns a zero summary, but no FTS index is created because `files_indexed = 0` (`indexer.ml:L1046-L1055`) and `Schema.indexes` is empty (`schema.ml:L165-L170`). Search may fail on a freshly initialized empty vault.

**Empty Markdown file:** Parser returns no blocks (`parser.ml:L993-L1000`), and indexer creates a synthetic level-0 section (`indexer.ml:L298-L350`). This mostly satisfies `inv-g0am`.

**Frontmatter-only file:** Parser can parse frontmatter and no body blocks (`parser.ml:L974-L1000`); indexer creates an empty synthetic section. This is acceptable.

**Whitespace-only file:** Parser ignores blank lines (`parser.ml:L683-L687`), and indexer creates an empty section rather than indexing whitespace. Probably acceptable, but should be tested.

**Non-UTF-8 files:** `Vault.walk_files` attempts validation (`vault.ml:L75-L110`), but the validator accepts overlong encodings and does not reject surrogate-range code points. It is not a strict UTF-8 validator, weakening `inv-f4dv`.

**Symlinks:** `Vault.walk_files` uses `Unix.lstat` and skips symlinks (`vault.ml:L95-L127`), satisfying `inv-f3cu` for indexing. Separate note resolution code uses `Sys.is_directory` and does not have the same symlink policy (`note.ml:L525-L537`), but that path is note CLI behavior rather than indexing.

**Concurrent indexing:** There is no flock in the reviewed library, so concurrent `index` runs can interleave writes. This violates `inv-iaem`.

**Concurrent file modification:** `fresh` reads hash, mtime, and DB state separately (`indexer.ml:L984-L999`), and `index_file_sync` reads the file again (`indexer.ml:L855-L865`). A file modified between these reads can produce inconsistent freshness/indexing decisions.

---

## 2. Code Quality Review

### Module Organization

`parser.ml` is about 1000 lines and mixes line splitting, inline parsing, block parsing, frontmatter dispatch, HTML detection, list parsing, and reference definition handling. It should be split into at least `Line`, `Inline_parser`, `Block_parser`, and `Reference` modules.

`indexer.ml` is about 1363 lines and has too many responsibilities: file identity, frontmatter extraction, AST traversal, link resolution, graph writes, stale cleanup, section construction, embedding payload construction, batching, vector index rebuilds, and OpenRouter provider construction. This makes invariants hard to enforce. Split it into `Note_identity`, `Ast_collect`, `Link_resolver`, `Graph_writer`, `Freshness`, `Embedding_queue`, and `Embedding_provider`.

`health.ml` has no `.mli` and only two helper functions (`health.ml:L1-L20`). Given the detailed doctor invariants (`inv-h1dc`–`inv-h4dc`), this module is skeletal and not production-shaped.

The `.mli` files are mixed. `position.mli` is nicely restrictive with a private record (`position.mli:L1-L8`). `ast.mli` necessarily exposes AST constructors, but many public modules expose raw implementation details or no documentation. `health.ml` has no interface; `nema.mli` re-exports everything wholesale (`nema.mli:L1-L19`), which makes it hard to maintain a stable public API.

### Error Handling

Error handling is inconsistent. DB/search/index errors use sum types with operation context (`indexer.ml:L1-L24`, `search.ml:L1-L27`, `db.ml:L13-L32`), while `Config`, `Vault`, and `Note` mostly return bare strings (`config.ml:L95-L128`, `vault.ml:L60-L66`, `note.ml:L464-L496`). For a production library, use typed errors at public boundaries and convert to strings only in CLI/output modules.

Several errors are swallowed or downgraded. FTS index drop errors are ignored outright (`indexer.ml:L1049-L1053`), and vector index drop errors are logged but treated as success (`indexer.ml:L1226-L1236`). That may be acceptable for “drop if exists,” but the code should distinguish expected “index not found” from real DB failures.

`Note.yaml_at` contains an `assert false` inside a branch guarded by `List.for_all` (`note.ml:L182-L191`). It is probably unreachable, but a local helper for scalar rendering would be cleaner and safer.

There are no `Option.get` uses in the uploaded code. That is good.

### Code Patterns

The parser uses repeated raw `String.sub` and repeated linear searches through the same text (`parser.ml:L31-L43`, `parser.ml:L181-L462`). For large notes, this can degrade into quadratic behavior in hot paths. A cursor-based parser or delimiter stack would be more reliable and faster.

Many DB accumulation loops use `rows @ next` or `acc @ ...` inside folds/recursion (`graph_query.ml:L40-L47`, `graph_query.ml:L63-L70`, `graph_query.ml:L151-L158`). These are O(n²). Prefer cons/reverse accumulation or `List.rev_append`.

Result-handling style is inconsistent. Some code uses `let*` (`indexer.ml:L799-L804`, `indexer.ml:L935-L962`), some uses `Result.bind`, and some manually matches results. Standardizing would improve readability.

`Note.create` performs time, randomness, filesystem writes, and process spawning but returns a plain `result` (`note.ml:L464-L496`). Under `inv-e1mu`–`inv-e3ow`, this should probably be at an effect boundary rather than a plain library function.

### Redundancy

There are duplicate or near-duplicate helpers:

* `slug` exists in `note.ml:L35-L52` and `indexer.ml:L240-L262`, with different behavior.
* `contains_substring` exists in `parser.ml:L580-L583` and `search.ml:L29-L36`.
* YAML-to-JSON/frontmatter rendering logic is spread across `json_view.ml:L19-L36`, `indexer.ml:L177-L196`, and `note.ml:L86-L129`.
* Wikilink and embed emission duplicate anchor/alias logic (`emitter.ml:L38-L63`).
* Parser handling for `*` and `_` emphasis/strong is almost literal copy-paste (`parser.ml:L319-L412`).

There are unused helpers: `frontmatter.ml:L49-L51` (`split_commas`), `indexer.ml:L169-L175` (`yaml_number_value`), and `note.ml:L142-L143` (`yaml_string_or_bare`). Remove or use them.

### Naming & Documentation

Most function names are understandable, but several encode implementation rather than intent: `fresh`, `sections`, `inline_field_values`, and `create_note` could be more precise (`is_file_fresh`, `sections_needing_embedding_source`, `inline_fields_json`, `upsert_note_row`).

Public `.mli` documentation is sparse. The AST, parser, emitter, indexer, search, and cypher interfaces would benefit from doc comments describing invariants, failure modes, and stability promises.

Several comments in the code are useful because they explain non-obvious constraints, such as the vector literal limitation in `search.ml:L142-L146`. Others document known brokenness rather than bounding it with tests or types, especially `cypher.ml:L166-L171`.

### Testing Gaps (inferred)

High-priority tests should cover:

* Parse → emit → parse stability for inline combinations: code spans containing delimiters, strong/emphasis nesting, wikilink aliases, Dataview fields, block IDs, tags adjacent to emphasis, Unicode targets.
* Block parsing for first-line thematic breaks, setext false positives, fenced code with longer closing fences, list continuation, nested blockquotes, callout bodies, footnote continuations, HTML/autolinks.
* Frontmatter subset rejection: malformed numbers, anchors/aliases/tags/block scalars in nested/flow positions, list-of-object forms, quoted escapes.
* Index rekeying: frontmatter `id` changes, duplicate IDs, duplicate relative paths, ghost promotion.
* Reindexing one note must not delete other notes’ incoming edges.
* Deletion-only indexing must rebuild/drop FTS rows.
* Embedding invalidation when `Section.text` changes but embedding config does not.
* Locking behavior for concurrent index and concurrent note update.
* `note new` concurrency with same timestamp/title.
* Cypher validation for dotted procedure names, comments, `RETURN *`, aliases, `WITH`, and `UNION`.

---

## 3. AI Slop Review

### Finding 1: Copy-paste delimiter parser — medium

**Location:** `parser.ml:L319-L412`
**Pattern:** Copy-paste with minor variations; repetitive block structure.
**Issue:** `*`, `_`, `**`, `__`, `***`, and `___` parsing are duplicated with only delimiter characters changed. This increases the chance of inconsistent fixes.
**Suggestion:** Replace with a parameterized delimiter-run parser that accepts delimiter char and width, and implements CommonMark delimiter flanking rules in one place.

### Finding 2: Monolithic inline loop — major

**Location:** `parser.ml:L181-L462`
**Pattern:** Repetitive block structure; gratuitous single-function accumulation.
**Issue:** One very large recursive loop handles every inline construct with raw substring searches. It is difficult to audit composition rules and has known correctness failures.
**Suggestion:** Split scanner primitives from construct parsers. Use a cursor and parse functions like `parse_code_span`, `parse_link`, `parse_delimited`, `parse_wikilink`, each returning either `None` or `(node, next_index)`.

### Finding 3: Known-fragile Cypher parser shipped as production — major

**Location:** `cypher.ml:L166-L171`
**Pattern:** Hedging/known brokenness in comments.
**Issue:** The comment says the client-side `RETURN` parser does not handle several valid Cypher shapes. This is not just a comment problem; it documents a production correctness hole.
**Suggestion:** Avoid source parsing for result columns. Use prepared-query metadata from LadybugDB/Eta if available, or require explicit aliases/columns in the CLI and reject unsupported shapes clearly.

### Finding 4: Placeholder index list — major

**Location:** `schema.ml:L152-L170`
**Pattern:** Placeholder implementation.
**Issue:** `fts_index` and `vector_index` are defined, then `indexes` returns `[]`. This looks like an unfinished implementation and causes real index bootstrap gaps.
**Suggestion:** Either include the index definitions in `indexes`, or rename the function to clarify indexes are intentionally built by later phases and ensure empty-vault search handles missing indexes.

### Finding 5: Skeletal health module — major

**Location:** `health.ml:L1-L20`
**Pattern:** Placeholder implementation.
**Issue:** The module has two helper functions and no `.mli`, far short of the doctor invariants.
**Suggestion:** Implement a typed check record model with stable check IDs, severity, status, message, remediation, and JSON output, or remove the module until it is ready.

### Finding 6: Duplicate JSON/frontmatter serialization paths — medium

**Location:** `json_view.ml:L19-L36`, `indexer.ml:L177-L196`, `note.ml:L86-L129`
**Pattern:** Copy-paste with minor variations.
**Issue:** YAML/frontmatter values are converted in multiple places with different numeric/date behavior.
**Suggestion:** Centralize YAML/frontmatter conversion in one module, with shared tests for numeric, date, string, list, and object handling.

### Finding 7: Hand-rolled JSON despite Yojson dependency — medium

**Location:** `output.ml:L1-L99`
**Pattern:** Gratuitous abstraction / reinvented utility.
**Issue:** The project depends on `yojson`, but defines its own JSON AST and renderer. This increases risk around floats, duplicate keys, UTF-8, and escaping.
**Suggestion:** Use `Yojson.Safe.t` or wrap it behind a small project-specific module rather than maintaining a parallel JSON implementation.

### Finding 8: Misleading JSON comment — minor

**Location:** `output.ml:L11-L15`
**Pattern:** Excessive/incorrect commentary.
**Issue:** The comment says non-BMP characters passed as UTF-8 are “technically invalid JSON,” which is not true for valid UTF-8 JSON strings. The real risk is invalid UTF-8 entering the renderer.
**Suggestion:** Replace with a precise comment: the renderer assumes input strings are valid UTF-8 and does not validate them.

### Finding 9: Duplicate slug implementations — medium

**Location:** `note.ml:L35-L52`, `indexer.ml:L240-L262`
**Pattern:** Duplicate helper functions with subtle behavioral differences.
**Issue:** Note filename slugs and heading slugs are generated by separate functions. Future fixes to Unicode, punctuation, or dash behavior can diverge.
**Suggestion:** Move slugging into a shared `Slug` module with separate named policies if filename and heading slugs intentionally differ.

### Finding 10: Dead helpers — minor

**Location:** `frontmatter.ml:L49-L51`, `indexer.ml:L169-L175`, `note.ml:L142-L143`
**Pattern:** Dead code paths / unused functions.
**Issue:** `split_commas`, `yaml_number_value`, and `yaml_string_or_bare` are unused.
**Suggestion:** Remove them, or add tests and call sites if they represent intended behavior.

### Finding 11: Useless `ignore scoped` — cosmetic

**Location:** `indexer.ml:L656-L680`
**Pattern:** Defensive but useless check / dead binding.
**Issue:** `scoped` is computed as part of a tuple and then ignored solely to silence a warning.
**Suggestion:** Restructure the match so only the needed values are bound, or use `_scoped` if it is genuinely retained for readability.

### Finding 12: Repetitive DB query folding — minor

**Location:** `graph_query.ml:L26-L70`, `graph_query.ml:L89-L111`
**Pattern:** Repetitive block structure.
**Issue:** Links, backlinks, and edge note ID queries use repeated fold-and-append patterns.
**Suggestion:** Extract `concat_queries : ... -> ('a list, error) result` using reverse accumulation or `List.concat`.

### Finding 13: `assert false` after a guard — minor

**Location:** `note.ml:L182-L191`
**Pattern:** Defensive but useless check.
**Issue:** The scalar-list branch has a guard proving only scalar constructors are present, then uses `assert false` for the impossible case.
**Suggestion:** Extract `is_scalar` and `render_scalar`, or use a filtered/error-returning path instead of assertion.

### Finding 14: Hidden global side effect for randomness — medium

**Location:** `note.ml:L348-L363`
**Pattern:** Inconsistent effect placement.
**Issue:** `Random.self_init ()` runs at module load, and `uuid4` uses global PRNG state. This is surprising in a library and complicates deterministic tests.
**Suggestion:** Move randomness to an effect/runtime boundary and inject UUID generation, as `create ?uuid` already partially supports.

### Finding 15: Comments describing a lossy workaround instead of containing it — medium

**Location:** `indexer.ml:L417-L432`
**Pattern:** Hedging/known compromise comment.
**Issue:** The comment says JSON string serialization is lossy, but the code continues to rely on it for `Note.frontmatter` and `Note.inline_fields`.
**Suggestion:** Either prove the serialization is safe with tests, or introduce a typed DB JSON parameter abstraction in the Ladybug boundary and keep the workaround local.

### Finding 16: Note creation violates its concurrency invariant — major

**Location:** `note.ml:L434-L496`
**Pattern:** Looks complete but omits the critical atomic primitive.
**Issue:** `available_path` checks `Sys.file_exists`, then `Out_channel.with_open_bin` creates/writes the chosen path. This is a classic check-then-create race and contradicts the invariant requiring `O_CREAT | O_EXCL`.
**Suggestion:** Use `Unix.openfile [O_WRONLY; O_CREAT; O_EXCL]` in the retry loop and write through the returned file descriptor/channel.

### Finding 17: Over-broad `Nema` re-export module — minor

**Location:** `nema.ml:L1-L19`, `nema.mli:L1-L19`
**Pattern:** Gratuitous API surface.
**Issue:** Every internal module is re-exported as public API, including unstable implementation modules.
**Suggestion:** Re-export only stable API modules, or split `Nema.Private` from `Nema`.

### Finding 18: Repeated manual option/result plumbing — minor

**Location:** examples include `config.ml:L130-L140`, `db.ml:L58-L73`, `indexer.ml:L789-L797`
**Pattern:** Redundant pattern matching.
**Issue:** Many folds manually propagate errors with repeated `match result with Error _ -> ... | Ok ... -> ...`.
**Suggestion:** Standardize on `let*`/`Result.bind` helpers for readability, and use traversal helpers for lists of effectful DB operations.

### Summary

* Total findings: 18
* By severity: cosmetic 1, minor 6, medium 7, major 4
