
# Nema Library Review

## 1. Correctness Review

### Parser
- **Emphasis and Strong nesting (`inv-p2bh`)**: The algorithm in `parse_inlines` (`parser.ml:182`) searches for the *next* occurrence of the delimiter using `find_from`. It is completely oblivious to nesting or overlapping constructs. For example, `*a **b** c*` or `***bold-italic***` will match the wrong closing delimiter, leading to malformed ASTs where emphasis/strong bounds cross. A stack-based delimiter run approach (as in the CommonMark spec) is required to parse inline formatting correctly.
- **Block ID extraction (`inv-p4dl`)**: `extract_trailing_block_id` (`parser.ml:265`) only inspects the outermost `Ast.inline` list (and recurses specifically into `Dataview_field`). If a block ID is placed inside formatting (e.g., `**text ^id**` or inside a wikilink alias), it is parsed into `Strong [Text "text "; Block_id "id"]` and the extraction logic silently bypasses it.
- **Fenced code blocks**: The logic in `fence_marker` (`parser.ml:299`) rigidly extracts exactly the first 3 characters (`String.sub text 0 3`). If a user provides a 4-backtick fence (```` ```` ````), `fence` becomes ` ``` ` and the remaining backtick bleeds into the info string. The block will then only close on exactly 3 backticks, breaking on symmetric 4-backtick fences.
- **Frontmatter YAML restrictions (`inv-p6fn`)**: The spec demands rejection of anchors, aliases, and tags. While `reject_yaml_feature` correctly identifies these, `parse_flow_object` (`frontmatter.ml:59`) parses `{ key: *alias }` by calling `parse_scalar` directly, entirely bypassing the rejection check.

### Link Resolution
- **Path traversal rejection (`inv-f6fx`)**: `unsafe_wikilink_target` (`indexer.ml:283`) successfully identifies absolute paths and `..` segments. However, when it detects one, `resolve_one_link_target` merely returns `None`, creating an unresolved ghost note. It fails to emit the required structured `stderr` warning explicitly demanded by `inv-f6fx`.

### Schema & Indexing
- **Empty file sections (`inv-g0am`)**: `inv-g0am` guarantees that every note has at least one Section row (synthetic level-0 if headingless). However, in `build_sections` (`indexer.ml:191`), if `first_heading_start = 0` (which is true for a 0-byte file), `synthetic` is set to `None`. This leaves empty files with zero sections, violating the DB schema invariant.
- **Missing index flock (`inv-iaem`)**: The invariant states the `flock` must be correctly acquired and released during indexing. `indexer.ml` handles the entirety of `index_vault` but never issues a lock acquisition. Unless this is managed exclusively at the CLI boundary (which risks race conditions if library consumers call `index_vault`), the core library is missing the file lock.

### Search
- **Cypher mutation detection (`inv-s7hq`)**: `validate_read_only` (`cypher.ml:68`) iterates over the query looking for keywords using `find_keyword`, but it is entirely unaware of string literals. A valid, read-only query like `MATCH (n:Note) WHERE n.title = 'DROP_ME' RETURN n` will be incorrectly rejected as mutating.

### Edge Cases
- **0-byte empty vault**: Fails the synthetic section invariant (see above).
- **Files with only frontmatter**: Because `build_sections` evaluates block positions against the full file `source`, notes consisting entirely of frontmatter end up with a synthetic section spanning `0` to `String.length source`. The embedding payload will therefore literally contain the raw YAML frontmatter instead of being empty.
- **Extremely long lines**: Properly skipped by `vault.ml` checking `max_file_size_bytes`.

---

## 2. Code Quality Review

### Module Organization
- `indexer.ml` is heavily overloaded. It acts as the AST-to-DB transformer, Cypher string builder, HTTP embedding orchestrator, and concurrent mapping queue. The embedding sync logic should ideally be extracted to `embedder.ml`.
- Effect placement (`inv-e1mu–inv-e3ow`) is well respected. Database execution and openrouter calls are correctly wrapped in `Eta.Effect.t`, while parsing and AST handling remain strictly pure.

### Error Handling
- **Exception use in pure code**: In `cypher.ml:132`, `row_decoder` uses `invalid_arg` for empty columns. In a module that strictly uses `Result.t` to bubble up `Db_error` and `Parse_error`, throwing standard library exceptions represents a brittle boundary.
- **Duplicated Error Wrappers**: `search.ml`, `graph_query.ml`, and `indexer.ml` all define an identical local helper `let db operation = function Ok v -> Ok v | Error cause -> Error (Db_error { operation; cause })`. This should be lifted to `Db`.

### Code Patterns
- **$O(N^2)$ candidate resolution**: In `index_vault_sync` (`indexer.ml:593`), `query_note_candidates` is loaded into memory (which is great). But `resolve_from_candidates` (`indexer.ml:334`) resolves wikilinks by executing `List.filter` sequentially over the *entire vault's* candidate list for *every single link*. In a 10,000 note vault with 10 links per note, this executes 1 billion string operations. It needs to utilize a `Hashtbl` or prefix trie.
- **$N+1$ Graph Query**: `Graph_query.orphans` reads all note IDs, then calls `has_edges` for every single one. Because `has_edges` fires 8 separate DB queries per call, finding orphans in a 5k note vault triggers 40,001 individual queries. This should be a single Cypher query: `MATCH (n:Note) WHERE NOT (n)--() RETURN n.id`.

### Redundancy
- `contains_substring` is hand-rolled identically in both `parser.ml:308` and `search.ml:25`.
- The `query` functions in `graph_query.ml` (`links` and `backlinks`) iterate over hardcoded lists of `(operation, cypher)` tuples with identical folding logic. 

### Naming & Documentation
- Public `.mli` files are generally clean but lack descriptive docstrings for complex types (e.g., explaining `embedding_provider` record in `indexer.mli`).

### Testing Gaps (inferred)
- **Inline markup nesting**: Overlapping emphasis, strong, and highlight markers.
- **Code fence variants**: 4+ backticks and tildes, indented code blocks.
- **Cypher string literal masking**: Ensuring `cypher.ml` doesn't flag keywords inside quotes.

---

## 3. AI Slop Review

### Finding 1: Literal Duplicated Functions — [Major]
- **Location**: `cypher.ml:25` and `cypher.ml:34`
- **Pattern**: Copy-paste with minor variations (Exact copy).
- **Suggestion**: Delete the second instance of `find_keyword`. The model lost its context window and regurgitated the exact same recursive function back-to-back.

### Finding 2: Hallucinated Parallel AST — [Medium]
- **Location**: `note.ml:42` (`type frontmatter_value`)
- **Pattern**: Gratuitous abstraction / Hallucinated patterns.
- **Suggestion**: The AI hallucinated a completely separate representation for YAML just to handle `nema note update`. It wrote its own serializer (`yaml_at`) and JSON converter (`to_json`). Delete `frontmatter_value` entirely and reuse `Ast.yaml`, `Json_view.yaml`, and the existing `Emitter`.

### Finding 3: Hand-rolled JSON Parser — [Medium]
- **Location**: `output.ml:52` (`let parse text = ...`)
- **Pattern**: Over-engineered error types / Hallucinated OCaml patterns.
- **Suggestion**: The model hand-rolled a 120-line recursive descent JSON parser, complete with raw UTF-16 surrogate pair math (`0xD800` masking), to parse CLI input. This is extreme AI boilerplate. Replace with Ladybug's built-in JSON parsing or `yojson` (if allowed).

### Finding 4: Copy-paste Emphasis Parsing — [Minor]
- **Location**: `parser.ml:228-261`
- **Pattern**: Copy-paste with minor variations.
- **Suggestion**: The match blocks for `*`, `**`, `_`, and `__` are literal character-by-character copies of each other. Parameterize the delimiter string and AST constructor into a helper function (e.g., `parse_emphasis_run delim ctor index text_start acc`).

### Finding 5: Defensive but Useless Checks — [Cosmetic]
- **Location**: `position.ml:3` and `position.ml:9`
- **Pattern**: Defensive but useless checks.
- **Suggestion**: The `Position.make` function dynamically checks `start_offset < 0` and `end_offset < start_offset`. `parser.ml` then calls `Position.unsafe_make` billions of times, incurring branch overhead for values proven valid by the parser's forward-moving `index`. Simplify `Position.t` to an unprotected record for parser internals.

### Summary
- **Total findings**: 5
- **By severity**: cosmetic 1, minor 1, medium 2, major 1
