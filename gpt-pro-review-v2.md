
# Nema Library Review

Static review of the uploaded packed source only; line numbers below are per original file in the packed corpus. I did not compile against Eta/LadybugDB or run tests. 

## 1. Correctness Review

### Parser

**Major — Inline emphasis/strong parsing is greedy and not CommonMark-compatible, violating `inv-p2bh`.**
`parse_inlines` pairs `**` with the next `**` and `*` with the next `*` by raw substring search (`parser.ml:273-316`). This breaks nested and adjacent delimiter cases. For example, `*a **b** c*` will close the outer emphasis on the first `*` of the inner `**`, producing the wrong tree and leaving malformed trailing text. `***bold-italic***` is also not represented as nested strong/emphasis. The `_` parser has the same problem and also parses intraword underscores such as `foo_bar_baz`, which CommonMark deliberately avoids. Replace this with a delimiter-stack algorithm or explicitly document a smaller Markdown dialect and adjust `inv-p2bh`.

**Major — Code spans only support one backtick delimiter.**
The code-span parser looks for the next single backtick (`parser.ml:265-272`). It cannot represent CommonMark code spans such as ``` ``code ` inside`` ```. The emitter always emits code spans as `` `contents` `` (`emitter.ml:9`), so a parsed AST containing a backtick in `contents` will emit invalid/reparsed markup. This directly threatens parse → emit → parse stability under `inv-p2bh`.

**Major — Markdown links/images are parsed with first `]` and first `)`, so nested brackets and parentheses in destinations fail.**
The link parser uses `String.index_from_opt` for `]` and then `)` (`parser.ml:194-213`); images do the same (`parser.ml:157-176`). This misparses `[a [b]](x)`, `[x](https://host/a(b)c)`, and titles/destinations with escaped delimiters. It also means emitted links from `emitter.ml:16` and `emitter.ml:23` can reparse differently if label or destination contains delimiter characters.

**Medium — Wikilink aliases are stored as raw strings, not inline AST.**
`Ast.wikilink.alias` is `string option`, and `parse_wikilink` simply splits at `|` (`parser.ml:102-116`). This preserves raw alias text for emission, but it cannot represent `[[note#^id|**alias**]]` as formatted inline content. It also prevents indexing tags/links inside aliases and prevents `extract_trailing_block_id` from seeing `[[note|text ^id]]`.

**Medium — Empty/self-fragment wikilinks are parsed but cannot resolve correctly.**
`[[#heading|alias]]` parses as `target = ""`, `heading = Some "heading"` (`parser.ml:102-116`), but `resolve_one_link_target` later attempts to resolve the empty target against global candidates instead of the current note (`indexer.ml:703-706`). This breaks Obsidian-style current-file heading links and `inv-l3sa`.

**Medium — `extract_trailing_block_id` only checks top-level inlines and Dataview values.**
The extractor recognizes a final `Block_id` or a final Dataview field containing one (`parser.ml:368-391`). It does not inspect `Strong`, `Emphasis`, `Highlight`, Markdown link labels, image alt text, or wikilink aliases. Cases such as `**text ^id**` and `[[note|text ^id]]` therefore fail to extract a trailing block ID. The helper also uses `String.trim` on the text preceding the block ID (`parser.ml:371`), removing leading whitespace as well as trailing whitespace.

**Medium — Dataview inline fields consume the rest of the paragraph and can swallow later syntax.**
On seeing `::`, the parser constructs one `Dataview_field` from `text_start` to end-of-line and returns immediately (`parser.ml:351-362`). This makes `key:: value [[x]]` work as a field value, but it also means any later non-field content is unavailable as sibling inlines. It will also classify broad prose like `Meeting notes:: follow-up` as a field without stronger context checks.

**Medium — ATX heading parsing is too strict and too loose in the wrong places.**
`count_heading` requires the line to start at column 0, requires a literal space after the hashes, and does not allow empty headings (`#`) or headings indented up to three spaces (`parser.ml:393-399`). Conversely, it does not strip closing ATX hashes, so `# Heading ###` stores `Heading ###` as heading text (`parser.ml:551-559`). That affects heading IDs, section text, and `inv-l3sa`.

**Medium — Fenced code block matching ignores fence length.**
`fence_marker` canonicalizes every backtick fence to exactly ``and every tilde fence to exactly `~~~` (`parser.ml:420-426`). The collector then only compares those three-character markers (`parser.ml:569-580`). An opening ```` ```` ```` can be closed by`` and the extra backtick becomes part of the info string. CommonMark requires the closing fence to use the same character and at least the opening length.

**Medium — Unclosed fenced code/math block positions are wrong.**
If a fenced code block has no closing fence, `collect` returns `line.end_offset` for the block end even after collecting content lines (`parser.ml:570-578`). The same pattern exists for math blocks (`parser.ml:584-592`). The block content includes the later lines, but the `Position.t` excludes them, violating `inv-p7go`.

**Medium — Indented code blocks cannot contain blank lines and do not support continuation.**
`parse_indented_code` collects only consecutive lines where `indented_code_line next <> None` (`parser.ml:701-710`). Blank lines inside an indented code block end the block, although CommonMark allows them.

**Major — Lists are not block containers.**
`parse_list` only parses list marker lines and recursively nested list markers (`parser.ml:719-784`). It does not attach continuation lines, paragraph continuations, blank lines, code blocks, blockquotes, or fenced code blocks to list items. As soon as it sees a non-list-marker line, the list ends (`parser.ml:768-769`). This breaks nested lists, loose lists, task item bodies, and “list continuation after code blocks” from the review brief.

**Medium — List item block IDs are parsed but not indexed.**
`parse_list` extracts `item.block_id` (`parser.ml:752-763`), and the emitter can write it back (`emitter.ml:110-117`), but `Indexer.collect_block` does not add list-item block IDs to `collected.block_ids`; it only collects inline content from list items (`indexer.ml:126-145`). A link to a task/list item block therefore cannot create a `Block` row or `LinksToBlock`, violating `inv-g4ks` and `inv-l4tb`.

**Medium — Blockquotes and callouts are stored as raw strings, not parsed block trees.**
`Block_quote` stores a `string` (`ast.ml`), and `parse_block_quote` only strips one `>` layer into a raw string (`parser.ml:639-645`). Nested blockquotes, lists, code blocks, and inline/block constructs inside quotes are not parsed as blocks. `collect_quoted` accepts lines with leading spaces before `>` (`parser.ml:604-608`), but `strip_quote` only strips exact `"> "` or `">"` (`parser.ml:443-447`), so indented blockquotes can retain the marker.

**Medium — Callout title positioning is likely off by one and callout body is opaque.**
`parse_callout` computes the title base as `line.start_offset + close + 3` (`parser.ml:633-635`), but `close` is measured in the stripped quote text. For `> [!note] title`, the title starts after the original `"> "` prefix and the space after `]`. The body is a raw string (`parser.ml:624-628`), so links/tags inside callout body are not indexed.

**Medium — HTML block recognition is a small ad-hoc subset, not CommonMark type 1–7 detection.**
`html_block_closer` handles comments, processing instructions, declarations, and a short hardcoded paired-tag list (`parser.ml:449-461`). It misses many CommonMark HTML block starts and misclassifies tags whose names merely start with a listed tag, e.g. `<diverse>` as `<div>`. `parse_html_block` then collects until a closer or blank line (`parser.ml:647-685`), which is not equivalent to CommonMark HTML block rules.

**Medium — Footnote definitions are single-line only.**
`parse_footnote_or_paragraph` parses `[^label]: content` on one line (`parser.ml:687-698`). It does not collect indented continuation lines, blank continuations, or nested inline/block content. It also trims content but uses the pre-trim offset as the base (`parser.ml:692-696`), so positions are wrong when there is whitespace after the colon.

**Medium — Tables are not implemented.**
There is no pipe table block recognizer. This may be acceptable if the library intentionally excludes GFM/Obsidian tables, but the spec says “Obsidian-compatible” and the review prompt explicitly asks whether tables are handled. At minimum, document that pipe tables are parsed as paragraphs.

**Major — Frontmatter does not reject all unsupported YAML features required by `inv-p6fn`.**
`reject_yaml_feature` only checks whether the trimmed value starts with `&`, `*`, or `!` (`frontmatter.ml:53-61`). It does not reject block scalars (`|` or `>`), anchors/tags after a scalar, unsupported tags on keys, or many flow-level cases. A value like `body: |` is parsed as a string instead of producing a parse error.

**Medium — Frontmatter “top-level comma” splitting is not top-level.**
`split_top_level_commas` is just an alias for `split_commas` (`frontmatter.ml:63`), and flow lists/objects use that simple split (`frontmatter.ml:71-80`). Nested flow values such as `aliases: ["a,b"]` or `{a: [x, y], b: z}` are split incorrectly. This undermines the stated “lists and nested objects” subset in `inv-p6fn`.

**Minor — Frontmatter number recognition is too permissive.**
`is_number` accepts multiple decimal points after a digit (`frontmatter.ml:17-30`). Values like `1.2.3` become `Yaml_number`, then later JSON/DB conversion may fall back to strings or raise depending on path.

### Link Resolution

**Major — Unresolved wikilinks are silently dropped instead of creating ghost notes.**
`resolve_pairs` keeps only links where `resolve_one_link_target` returns `Some target` (`indexer.ml:770-779`). `all_targets` is built only from those resolved targets (`indexer.ml:780`), and `ghost_ids` is computed as resolved IDs not present in the candidate table (`indexer.ml:781-788`). Since resolved IDs come from candidates, `ghost_ids` is normally empty. `create_ghost_notes_bulk` exists (`indexer.ml:648-659`) but is effectively unreachable for genuinely unresolved links. This violates `inv-g2iq`, `inv-g8ow`, and `inv-g9px`.

**Major — Vault indexing resolves links against a stale candidate set.**
`index_vault_sync` fetches candidates once before the file loop (`indexer.ml:852-855`) and reuses them for every file (`indexer.ml:875-881`). In a fresh vault, the candidate set can be empty, so inter-note links are dropped. Even in a non-empty vault, links to files indexed earlier in the same run are not visible until the next indexing run.

**Major — Current-note fragment links do not resolve.**
For `[[#Heading]]` or `[[#^block]]`, `link.target = ""` after parsing (`parser.ml:102-116`), but `resolve_one_link_target` strips the extension and calls global candidate resolution (`indexer.ml:703-706`). It should special-case an empty target to the current `note_id`.

**Medium — Path-scoped alias/H1 matching compares aliases and titles against the full target path.**
`resolve_from_candidates` scopes candidates by folder prefix (`indexer.ml:557-564`) and correctly compares filename stems against the basename (`indexer.ml:565-568`). But alias matching compares `alias` to `target`, not `basename` (`indexer.ml:573-578`), and title matching does the same (`indexer.ml:583-585`). `[[folder/My Alias]]` will not match alias `My Alias` under that folder.

**Medium — H1 resolution is implemented through `Note.title`, not actual H1 text.**
`query_note_candidates` returns `n.title` (`indexer.ml:496-517`). `index_file_sync` sets that title from frontmatter `title` if present, falling back to H1 (`indexer.ml:736-754`). `inv-l1qy` says target matching priority is filename > frontmatter aliases > H1 text. A frontmatter title can therefore incorrectly participate in H1 matching while the actual H1 is unavailable.

**Medium — “Shortest-unique-path” is approximated by raw path length.**
`candidate_sort` sorts by full path length, then lowercase alphabetical path (`indexer.ml:538-543`). That is not the same as shortest unique path tiebreaking from `inv-l2rz`, which should depend on the minimal suffix/path segment sequence that disambiguates candidates.

**Medium — Unicode case-insensitive matching is not implemented.**
The resolver uses `String.lowercase_ascii` (`indexer.ml:519`) for filenames, aliases, and titles. Unicode wikilinks/headings/aliases with non-ASCII case pairs will not match case-insensitively as required by `inv-l1qy`.

**Medium — Unsafe wikilinks are silently ignored.**
`unsafe_wikilink_target` rejects absolute targets and `..` segments (`indexer.ml:70-75`), but `resolve_one_link_target` simply returns `None` (`indexer.ml:703-706`). `inv-f6fx` calls for rejection at resolution time with a structured stderr warning.

### Schema & Indexing

**Major — Required `Note` columns are declared but not fully populated.**
The schema declares `zk_id`, `created`, `modified`, `mtime_ms`, `content_hash`, `state`, `aliases`, `frontmatter`, and `inline_fields` (`schema.ml:27-40`). `create_note` sets only `title`, `relative_path`, `filename`, `content_hash`, `mtime_ms`, `aliases`, and `state` (`indexer.ml:333-347`). `created` is only conditionally set later (`indexer.ml:349-356`), while `modified` and `zk_id` are never populated. This violates `inv-g0ac` and weakens `inv-g0ak`.

**Major — `Tag.parent` is never populated.**
The schema includes `Tag.parent` (`schema.ml:75-78`), but `create_tags_bulk` only merges `Tag {name}` and creates `Tagged {source = "inline"}` (`indexer.ml:465-480`). Nested tags such as `project/work` do not populate parent `project`, violating `inv-g0ah`.

**Major — Frontmatter tags are not indexed.**
The collector gathers inline `Tag` nodes (`indexer.ml:112-145`) and `create_tags_bulk` hardcodes `source = "inline"` (`indexer.ml:469-472`). There is no extraction of Obsidian frontmatter tags and no `Tagged {source = "frontmatter"}` relationship, violating the source distinction in `inv-g0ai` and `inv-g0aj`.

**Medium — Empty files produce no `Section` row.**
`build_sections` omits the synthetic section when `first_heading_start = 0` (`indexer.ml:274-295`). For an empty markdown file, there are no heading seeds and `String.length source = 0`, so `sections = []`. `inv-g0am` requires every note to have at least one `Section`.

**Medium — Section text includes frontmatter.**
`build_sections` receives the entire source string and creates the synthetic section from byte `0` to the first heading (`indexer.ml:274-290`). For frontmatter-only files or files with frontmatter before the first heading, section text includes YAML delimiters and metadata. That may hurt search relevance and embedding payloads.

**Medium — Section and block IDs can collide when `note_id` contains delimiters.**
Section IDs are `note_id ^ "#" ^ index` (`indexer.ml:312`), and block IDs are `note_id ^ "^" ^ block_id` (`indexer.ml:433`). Since `note_id` can come from arbitrary frontmatter `id` (`indexer.ml:728-734`), IDs containing `#` or `^` can become ambiguous.

**Major — Duplicate frontmatter IDs merge distinct notes.**
`Note.id` comes from `frontmatter.id` when present (`indexer.ml:728-734`), and `create_note` uses `MERGE (n:Note {id: $id})` (`indexer.ml:347`). `note new` generates `id` at minute precision (`note.ml:394-400`), so two notes created in the same minute receive the same frontmatter ID even if filenames differ. Indexing will merge them into one `Note`, violating `inv-g0ad` and undermining `inv-n1go`.

**Medium — Stale notes for deleted files are not removed.**
`index_vault_sync` walks current files and indexes/skips them (`indexer.ml:852-899`), but there is no pass that deletes `Note` rows whose `relative_path` no longer exists. The derived index can retain deleted files indefinitely.

**Positive with caveat — Per-file structural writes are wrapped in one DB transaction.**
`index_file_sync` uses `Db.Connection.transaction` around cleanup, note creation, section/block/tag creation, and link edge creation (`indexer.ml:789-816`). This satisfies the shape of `inv-i9dl` for structural writes, assuming the Ladybug transaction rolls back on the mapped `Invalid_value` errors. The caveat is that candidate lookup and freshness checks happen outside that transaction.

**Major — Exclusive flock for indexing is absent.**
No code in `indexer.ml`, `vault.ml`, or `db.ml` acquires `<vault>/.nema/lock`. `inv-iaem` requires an exclusive `flock` for structural and embedding write phases. The current implementation allows concurrent indexers to race on cleanup, `MERGE`, FTS index drop/create, and vector index drop/create.

**Major — FTS/vector index lifecycle is inconsistent with `inv-i7bj` and `inv-i8ck`.**
`Schema.fts_index` and `Schema.vector_index` are defined (`schema.ml:152-163`), but `Schema.indexes` returns `[]` (`schema.ml:165`), so bootstrap DDL never creates them (`schema.ml:167-170`). `index_vault_sync` creates the FTS index only if at least one file was indexed in that run (`indexer.ml:890-899`); an empty vault or all-skipped run can lack the index. `embed_pending` drops the vector index before embedding (`indexer.ml:1142-1148`), but unlike the FTS path it does not ignore a missing-index drop (`indexer.ml:1070-1075`), so a fresh vault can fail before embeddings are written.

**Medium — `Meta` compatibility checks are partial.**
The `Meta` table declares provider/model/input-type/payload/hash fields (`schema.ml:80-93`), and `insert_meta` writes them (`db.ml:97-121`). `Db.open_vault` only reads and checks schema version and embedding dimensions (`db.ml:142-166`). Vector search separately checks hash (`search.ml:98-128`), but normal open does not validate the full stored config described in `inv-g0al`.

**Medium — Embedding cache invariant is weaker than documented.**
`needs_embedding` only checks `embedding_model_id` and `embedding_config_hash` (`indexer.ml:989-994`), not the section `content_hash`. Re-indexing creates fresh sections with new `content_hash` and unset embedding fields, so this may work in practice after cleanup, but it does not implement the explicit `(content_hash, embedding_config_hash)` cache key from `inv-i3xf`/`inv-i4yg`.

**Medium — Embedding payload truncation can split UTF-8.**
`truncate_payload` uses `String.sub text 0 max_bytes` (`indexer.ml:1003-1011`). Because positions/strings are byte-based, this can cut inside a multibyte UTF-8 sequence, violating `inv-cavi`’s “byte boundary” intent if that means valid UTF-8 boundary rather than arbitrary byte offset.

### Search

**Medium — BM25 query is passed raw to FTS.**
`bm25` sends the user query as `$query` to `CALL QUERY_FTS_INDEX` without tokenization or escaping (`search.ml:63-80`). If Ladybug/DuckDB FTS has query syntax, punctuation, quotes, operators, or malformed query strings can error or change semantics. The review brief explicitly asks for escaping.

**Medium — BM25 has a substring fallback that is not BM25.**
If FTS returns `Ok []`, `bm25` runs `contains(lower(s.text), lower($query))` and returns score `1.0` (`search.ml:87-96`). That changes the meaning of `nema search` from BM25-ranked sections (`inv-s1bj`) to substring search for no-hit cases. It also masks tokenization/index issues.

**Positive — RRF formula is basically correct.**
`rrf` uses `1.0 / (k + rank)` for each ranked list and sorts by fused score descending, then section ID ascending (`search.ml:175-194`). That is the standard reciprocal rank fusion form and gives deterministic tie-breaking.

**Medium — `hydrate_hit` does not compute a heading breadcrumb.**
The `hit` type has `heading_breadcrumb` (`search.ml:9-18`), but hydration sets `heading_breadcrumb = heading` (`search.ml:237-244`). This loses ancestor headings and diverges from the embedding payload breadcrumb logic.

**Positive — Backlinks cap/order matches the invariant for direct note backlinks.**
`backlinks` returns incoming `LinksTo|Embeds`, orders by `src.title` and `src.id`, and applies `$cap` (`search.ml:196-211`). That matches the capped deterministic backlinks part of `inv-sakt`, although it depends on link indexing being complete.

**Medium — Cypher read-only validation is string scanning, not parse-time validation.**
`validate_read_only` scans for keywords in the raw query (`cypher.ml:91-98`). It will reject read-only queries containing `"CREATE"` in a string literal or comment, and it can miss namespaced mutating procedures because `find_mutating_call` reads only word characters after `CALL` (`cypher.ml:55-89`). This is not the robust parse-time rejection promised by `inv-s7hq`.

**Medium — Cypher result-column inference is knowingly incomplete.**
`return_columns` contains a comment stating it does not handle `WITH ... RETURN`, `UNION`, `RETURN *`, `CALL ... YIELD`, and other shapes (`cypher.ml:154-159`). The decoder then expects exact field names derived from the raw `RETURN` text (`cypher.ml:176-190`). This will fail for common valid read-only Cypher.

### Edge Cases

**Empty vault:** `index_vault_sync` returns without creating an FTS index when `files_indexed = 0` (`indexer.ml:890-899`). Subsequent search may fail with a schema/index error instead of returning no hits.

**Empty markdown file:** parser returns an empty document, but `build_sections` produces no synthetic section for zero-byte source (`indexer.ml:274-295`), violating `inv-g0am`.

**File with only frontmatter:** parser handles it, but indexing creates a synthetic section over the entire source, including YAML frontmatter bytes (`indexer.ml:274-290`), which is probably undesirable for search/embedding.

**Whitespace-only file:** produces a synthetic section if length > 0; this is acceptable structurally but can produce empty/low-value embeddings.

**Extremely long lines:** the vault size cap is enforced in `Vault.walk_files` (`vault.ml:130-138`), but public `Indexer.index_file` does not enforce size or UTF-8 validation before reading (`indexer.ml:716-724`). Parser hot paths repeatedly use `String.sub`, `String.trim`, and linear searches, so a 10 MB single-line markdown file can be expensive.

**Non-UTF-8 files:** `Vault.validate_utf8` checks continuation-byte shape but accepts overlong encodings, surrogate code points, and code points above U+10FFFF (`vault.ml:75-93`). That is not strict UTF-8 decoding under `inv-f4dv`.

**Symlinks:** `Vault.walk_files` skips symlinks (`vault.ml:95-126`), satisfying `inv-f3cu` for indexing. `Note.collect_markdown_files`, used by `note show/update`, uses `Sys.is_directory` recursion and does not skip symlinks or hidden directories other than `.nema` (`note.ml:475-487`).

**Unicode wikilinks/headings/aliases:** parser positions are byte offsets, which is consistent with `inv-p7go`, but resolver case folding is ASCII-only (`indexer.ml:519`), so Unicode case-insensitive matching is not met.

**Concurrent note creation/update:** `note new` uses `Sys.file_exists` followed by `Out_channel.with_open_bin` (`note.ml:384-435`), not `O_CREAT | O_EXCL`, violating `inv-ibga`. `note update` uses atomic rename (`note.ml:452-459`) but no `notes-lock`, violating `inv-ibhb`.

**Path traversal through note folder:** `note_dir` only checks that `note_folder` is relative and contains no NUL (`note.ml:377-382`). A config value like `../outside` writes outside the vault.

## 2. Code Quality Review

### Module Organization

`parser.ml` and `indexer.ml` are doing too much. `parser.ml` combines line splitting, block parsing, inline parsing, frontmatter dispatch, reference definitions, HTML recognition, list parsing, and block ID extraction in one file (`parser.ml:1-840`). `indexer.ml` combines path handling, note metadata extraction, AST traversal, link resolution, schema writes, freshness checks, FTS index management, embedding queue logic, OpenRouter provider construction, and embedding index management (`indexer.ml:1-1199`). These should be split into at least: inline parser, block parser, link resolver, schema writer, embedding queue, and provider adapter.

The `Ast` module exposes every constructor and record field in the `.mli`. That is convenient for tests and clients, but it means invariants such as “block IDs are valid identifiers” or “positions are source byte ranges” cannot be enforced outside parser/indexer conventions.

`Health.ml` is not a real health module yet. It contains only `int_query_result` and `section_embedding_coverage` (`health.ml:1-20`), while `inv-h2dc` expects discovery, config layering, DB presence, schema compatibility, embedding compatibility, index presence, and API key checks.

Effect placement is mixed. Parser and most AST transforms are pure, which aligns with `inv-e1mu–inv-e3ow`. But `Note.create`, `Note.update`, and `Note.show` perform filesystem, time, editor, random, and process effects while returning plain `result` (`note.ml:414-446`, `note.ml:523-579`). `Random.self_init` is a module-load side effect (`note.ml:304`). If the project is serious about Eta `Effect.t` at runtime boundaries, note operations should either live in a CLI boundary module or return `Effect.t`.

### Error Handling

Errors are inconsistent across modules. Parser errors are typed (`Parse_error.t`), Indexer errors are a sum type, DB errors are a sum type, but Config and Note use bare strings. That makes it difficult for CLI and JSON output to produce stable machine-readable diagnostics.

Several errors are swallowed or degraded. `index_vault_sync` ignores FTS index drop errors (`indexer.ml:893-897`), while `embed_pending` treats vector index drop errors as fatal (`indexer.ml:1142-1148`). `to_ladybug_error` converts any indexing error inside a transaction into `Eta_ladybug.Invalid_value` text (`indexer.ml:708-714`), losing structured error details.

There are reachable-looking `assert false` cases. `parse_list` has `| Some _ -> assert false` after guards on `<`, `>`, and `=` indentation (`parser.ml:725-768`). It may be logically unreachable, but the compiler cannot prove the ordering of integer comparisons, and future edits can make it reachable. `Frontmatter.parse_list` also asserts after expecting a recursive parse to always return `Yaml_list` (`frontmatter.ml:210-214`). Replace both with explicit error cases.

`Option.get` is used in places guarded by prior checks, e.g. setext marker extraction (`parser.ml:537-540`) and indented code collection (`parser.ml:707-710`). These are probably safe today but brittle. Prefer carrying the matched value through the pattern.

`Position.unsafe_make` is used throughout the parser (`parser.ml:3`). Given the number of offset adjustments after trimming and stripped syntax, unsafe construction can convert a position bug into a runtime exception. Keep unsafe construction private to a small position builder that asserts in tests.

### Code Patterns

The inline parser repeats nearly identical code for `*`, `_`, and `==` delimiter families (`parser.ml:273-327`). This is both a correctness risk and a maintainability problem. Parameterize a generic delimited-inline parser, or better, replace it with a delimiter-stack implementation.

Many parsing paths repeatedly allocate substrings and trims. Examples include `parse_inlines`, `parse_link_target`, frontmatter rows, and paragraph assembly (`parser.ml:74-94`, `parser.ml:140-366`, `frontmatter.ml:107-139`, `parser.ml:786-803`). For a parser advertised around 10 MB file handling, consider indexing over source ranges and materializing strings only when constructing AST leaves.

Several list folds use append in a loop. `Graph_query.links` and `backlinks` append `rows @ next` repeatedly, and `neighborhood` appends `next @ ids` (`graph_query.ml`). That is O(n²) on result size. Use difference lists, accumulators, or `List.rev_append`.

`uniq` is O(n²) (`indexer.ml:153-157`). For tags/links in large vaults, use `Set.Make(String)` or a `Hashtbl`.

The JSON parser in `Output.Json` is hand-rolled and mutates a `pos` ref (`output.ml:150-260`). That is not inherently wrong, but the Unicode escape handling is broken: `\uXXXX` in `string()` is converted through `Char.chr`, which only supports byte-sized chars (`output.ml:189-193`). The unused `unescape_string` has a separate bug where non-surrogate `\u` advances by `index + 2` instead of `index + 6` (`output.ml:97-128`).

### Redundancy

There is duplicated string utility logic across modules: `contains_substring` exists in parser and search (`parser.ml:429-432`, `search.ml:29-36`); `slug` exists in both note creation and indexing with different behavior (`note.ml:30-52`, `indexer.ml:243-272`); XDG/home helpers are duplicated in Config and Vault.

YAML-to-JSON/frontmatter conversion is duplicated in `Json_view`, `Indexer`, and `Note` (`json_view.ml`, `indexer.ml:175-198`, `note.ml:84-125`). These conversions can diverge on numbers, dates, and strings.

Emitter logic duplicates wikilink and embed rendering almost exactly (`emitter.ml:28-53`). It also mirrors parser assumptions rather than centralizing escaping/rendering rules, which is risky for `inv-p2bh`.

DB error wrapping helpers named `db` or `exec` are repeated in graph, search, cypher, indexer, and db modules. A small shared DB-result module would reduce drift.

### Naming & Documentation

Many public `.mli` files lack doc comments despite exposing important semantics: `parser.mli`, `emitter.mli`, `frontmatter.mli`, `search.mli`, `graph_query.mli`, `indexer.mli`, and `note.mli`. The invariants file is detailed, but the public interfaces do not carry those contracts.

Several names are too generic in large modules: `db`, `exec`, `sections`, `section`, `collected`, `candidate`, and `slug`. In a 1199-line `indexer.ml`, more specific names would reduce cognitive load.

The code contains comments that admit correctness gaps rather than isolating them behind safer APIs. The Cypher `return_columns` comment explicitly says the parser is fragile (`cypher.ml:154-159`), and `update_note_json` says JSON casting is lossy (`indexer.ml:358-364`). Those should be tracked as TODOs with test cases or converted into typed limitations.

### Testing Gaps (inferred)

The highest-priority tests should be golden parse/emit/parse suites for inline delimiter nesting, code spans with multiple backticks, links with nested delimiters, wikilinks with aliases/fragments, Dataview fields, block IDs, and mixed tags.

Block parser tests should cover ATX/setext headings, trailing ATX hashes, fenced code with variable fence lengths, unclosed fences, indented code with blank lines, loose/nested lists, task continuations, blockquotes containing lists/code, callouts, footnotes with continuation, and HTML block types.

Frontmatter tests should assert rejection of anchors, aliases, tags, block scalars, malformed indentation, nested block objects/lists, flow lists/objects with quoted commas, and ISO dates.

Indexer tests need a temporary vault and fake DB or integration DB covering unresolved ghost links, ghost promotion, same-run link resolution, path-scoped alias/H1 matching, current-note fragments, block links to list items, tag parent population, frontmatter tags, empty files, deleted files, and duplicate frontmatter IDs.

Search tests should cover FTS query escaping, missing/stale index behavior, RRF deterministic tie-breaking, vector dimension mismatch, stale embedding config, and backlink capping/order.

Concurrency tests are needed for `note new` and `note update`, especially same-minute duplicate note IDs, file creation races, update locking, and indexing races.

## 3. AI Slop Review

### Finding 1: Repetitive delimiter parsing — medium

* **Location:** `parser.ml:273-327`
* **Pattern:** Copy-paste with minor variations; repetitive block structure.
* **Severity:** medium
* **Suggestion:** Replace the separate `**`, `*`, `__`, `_`, and `==` branches with either a parameterized helper or a real delimiter-stack parser. Add tests for `***x***`, `*a **b** c*`, and intraword underscores.

### Finding 2: Placeholder “top-level” comma splitting — major

* **Location:** `frontmatter.ml:63`
* **Pattern:** Placeholder implementation.
* **Severity:** major
* **Suggestion:** Implement depth/quote-aware flow YAML splitting or remove flow object/list support. A function named `split_top_level_commas` must not be `String.split_on_char ','`.

### Finding 3: Duplicate `find_keyword` definition — minor

* **Location:** `cypher.ml:35-51`
* **Pattern:** Copy-paste with no variation.
* **Severity:** minor
* **Suggestion:** Delete one definition and add tests around keyword boundaries.

### Finding 4: Comment admits fragile Cypher parser — medium

* **Location:** `cypher.ml:154-159`
* **Pattern:** Hedging/commentary instead of robust implementation.
* **Severity:** medium
* **Suggestion:** Do not infer result columns from Cypher text. Require aliases for arbitrary queries, or ask LadybugDB for prepared result metadata as the comment suggests.

### Finding 5: Defined-but-unused broken JSON unescape helper — medium

* **Location:** `output.ml:80-148`
* **Pattern:** Dead code path / hallucinated parser helper.
* **Severity:** medium
* **Suggestion:** Remove `unescape_string` or use it. Fix `\u` advancement and surrogate validation. Prefer a proven JSON library unless the no-dependency requirement is strict.

### Finding 6: Hand-rolled JSON parser despite TOML/DB dependencies — medium

* **Location:** `output.ml:1-260`
* **Pattern:** Gratuitous abstraction / reinvention.
* **Severity:** medium
* **Suggestion:** Use a standard OCaml JSON library, or confine the parser to CLI-only input with comprehensive tests. The current Unicode handling is unsafe.

### Finding 7: Schema index definitions not wired into schema — major

* **Location:** `schema.ml:152-170`
* **Pattern:** Placeholder implementation.
* **Severity:** major
* **Suggestion:** Either include `fts_index`/`vector_index` in a real index lifecycle module or remove `indexes` from schema. Returning `[]` while defining index values is misleading.

### Finding 8: Skeletal health module — major

* **Location:** `health.ml:1-20`
* **Pattern:** Placeholder implementation.
* **Severity:** major
* **Suggestion:** Implement explicit check records for `inv-h2dc`/`inv-h3dc`, or move these helpers out of a module named `Health` until doctor support exists.

### Finding 9: Unreachable ghost-note pipeline — major

* **Location:** `indexer.ml:648-659`, `indexer.ml:770-788`
* **Pattern:** Defensive but useless checks / misunderstood data flow.
* **Severity:** major
* **Suggestion:** Preserve unresolved raw targets, create ghost IDs from them, and resolve/promote them deterministically when files appear.

### Finding 10: Indexer monolith — medium

* **Location:** `indexer.ml:1-1199`
* **Pattern:** Repetitive block structure and excessive responsibility.
* **Severity:** medium
* **Suggestion:** Split into `Metadata_extract`, `Section_builder`, `Link_resolver`, `Graph_writer`, `Freshness`, and `Embedding_queue`.

### Finding 11: Repeated bulk-write boilerplate — medium

* **Location:** `indexer.ml:375-480`, `indexer.ml:621-675`
* **Pattern:** Repetitive transaction/bulk row patterns.
* **Severity:** medium
* **Suggestion:** Create a small bulk writer abstraction for `UNWIND $rows`, row construction, and operation naming.

### Finding 12: Duplicated YAML/JSON conversion logic — medium

* **Location:** `json_view.ml`, `indexer.ml:175-198`, `note.ml:84-125`
* **Pattern:** Copy-paste with minor variations.
* **Severity:** medium
* **Suggestion:** Move YAML/value conversion to a single module and share it across JSON view, DB indexing, and note rendering.

### Finding 13: Duplicate slug implementations — minor

* **Location:** `note.ml:30-52`, `indexer.ml:243-272`
* **Pattern:** Copy-paste with behavioral drift.
* **Severity:** minor
* **Suggestion:** Use one slug module. Decide whether heading IDs and note filename slugs should intentionally differ; if yes, name them differently.

### Finding 14: Duplicated wikilink/embed rendering — minor

* **Location:** `emitter.ml:28-53`
* **Pattern:** Copy-paste with minor prefix variation.
* **Severity:** minor
* **Suggestion:** Extract `emit_wikilink_like ~embed link`.

### Finding 15: Random UUID implementation at module load — medium

* **Location:** `note.ml:304-319`
* **Pattern:** Hallucinated/weak standard-library pattern.
* **Severity:** medium
* **Suggestion:** Do not call `Random.self_init` at module load. Inject randomness through the effect boundary or use a proper UUID generator.

### Finding 16: Weak note creation atomicity despite invariant — major

* **Location:** `note.ml:384-435`
* **Pattern:** Defensive but incomplete filesystem logic.
* **Severity:** major
* **Suggestion:** Replace `Sys.file_exists` + `Out_channel.with_open_bin` with `Unix.openfile [O_CREAT; O_EXCL; O_WRONLY]`, retrying suffixes on `EEXIST`.

### Finding 17: “Lossy JSON” comment left as production path — medium

* **Location:** `indexer.ml:358-364`
* **Pattern:** Comment documents a defect instead of eliminating it.
* **Severity:** medium
* **Suggestion:** Store frontmatter/inline fields using a DB-supported structured value if available, or add escaping/round-trip tests proving the current string-to-JSON cast is safe.

### Finding 18: Output comment is confused about JSON UTF-8 — minor

* **Location:** `output.ml:11-15`
* **Pattern:** Overconfident/incorrect commentary.
* **Severity:** minor
* **Suggestion:** Raw UTF-8 for non-BMP characters is valid JSON. The real issue is invalid source UTF-8 or surrogate handling. Rewrite the comment and fix validation.

### Finding 19: Repeated XDG/home helpers — minor

* **Location:** `config.ml:31-44`, `vault.ml:13-23`
* **Pattern:** Duplicate helper functions.
* **Severity:** minor
* **Suggestion:** Put XDG path resolution in one module.

### Finding 20: Inconsistent formatting in `parse_callout` — cosmetic

* **Location:** `parser.ml:612-637`
* **Pattern:** Inconsistent style / suspicious generated indentation.
* **Severity:** cosmetic
* **Suggestion:** Reformat and simplify the function; compute parsed callout header with a small helper.

### Finding 21: O(n²) append folds — minor

* **Location:** `graph_query.ml` link/backlink/neighborhood folds
* **Pattern:** Inefficient repetitive pattern.
* **Severity:** minor
* **Suggestion:** Accumulate reversed lists or use `List.rev_append`.

### Finding 22: Over-broad `Ast` equality ignores positions — minor

* **Location:** `ast.ml:83-211`
* **Pattern:** Gratuitous custom equality with implicit semantics.
* **Severity:** minor
* **Suggestion:** Rename to `equal_document_ignoring_positions` or provide both structural and position-sensitive equality. Current name can mislead tests for `inv-p7go`.

### Finding 23: Manual UTF-8 validator is under-specified — medium

* **Location:** `vault.ml:75-93`
* **Pattern:** Synthetic-looking low-level implementation.
* **Severity:** medium
* **Suggestion:** Use a tested UTF-8 decoder/validator or implement full Unicode scalar validation, including overlong sequence and surrogate rejection.

### Finding 24: Provider config hash reconstructed from defaults — medium

* **Location:** `indexer.ml:1168-1199`
* **Pattern:** Gratuitous workaround.
* **Severity:** medium
* **Suggestion:** Pass an `Embedding_config.t` directly into provider construction. Do not rebuild compatibility state from `Config.default` plus two overrides.

### Summary

* **Total findings:** 24
* **By severity:** cosmetic 1, minor 7, medium 13, major 3
