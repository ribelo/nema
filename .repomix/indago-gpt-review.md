# Indago Library Review Instructions for GPT-Pro

You are reviewing the **Indago** OCaml library — a markdown parser and query engine for linked notes (Obsidian-compatible). This is the **pure library code only** (~62K tokens, 49 files). Tests, CLI binaries, scratch experiments, and reference code are excluded.

**Your task**: perform three independent reviews. Structure your output with these three top-level sections.

---

## 1. Correctness Review

Focus on bugs, logic errors, and violations of the design invariants documented in `.spec/invariants.md`. The invariants carry stable IDs (e.g. `inv-p2bh`, `inv-g0ac`). Cite them where relevant.

### Parser correctness (parser.ml)

- **inv-p2bh**: parse → emit → parse must be stable. The parser is single-pass inline (no separate tokenization). Examine:
  - Do all inline constructs (wikilinks, standard links, emphasis, code spans, tags, math, dataview fields, footnotes, block IDs) compose correctly when nested or adjacent? For example: `**[[note]]**` (strong wrapping wikilink), `` `**bold**` `` (code span containing markup), `[[note#^id|**alias**]]` (wikilink with formatted alias), `#tag**text**` (tag immediately before strong).
  - Does the emphasis/strong parser handle edge cases like `***bold-italic***`, `**a *b* c**`, `*a **b** c*`?
  - Does the `extract_trailing_block_id` function correctly extract block IDs from within nested inline structures like `[[note|text ^id]]` or `:key:: value[[link]] ^id`?
  - Does the `**` / `__` strong parser and `*` / `_` emphasis parser handle single-character delimiters vs. double correctly? Is there a priority/delimited-run issue where `***` is ambiguous?
  - Are `\n` soft/hard breaks handled correctly? The `\\` + newline → hard break — is that implemented?
  - Wikilink parsing (`parse_wikilink`): does it handle edge cases like `[[#heading|alias]]` (no target, only fragment), `[[|alias]]` (empty target with pipe), `[[target]]]` (trailing brackets outside wikilink)?

### Block parsing correctness

- **Headings**: ATX headings (`# H1` through `###### H6`), setext headings (underlined with `=` or `-`), empty heading content, trailing `#` characters in ATX headings.
- **Code blocks**: Fenced code blocks (backtick and tilde, with info strings). Indented code blocks (4-space indent). Does the fence-matching work when the opening fence and closing fence differ in backtick count?
- **Lists**: Nested lists, mixed ordered/unordered, task list items (`[ ]`, `[x]`), blank lines between list items, list continuation after other block types.
- **Blockquotes**: Nested blockquotes, blockquotes containing code blocks or lists.
- **HTML blocks**: Type detection, proper closing tag matching for `script`, `pre`, `style`, `div`.
- **Frontmatter**: YAML subset round-trip. Only `---` delimited, must be at file start. The supported subset: scalars, ISO dates, lists, nested objects. Unsupported YAML features (anchors, aliases, tags, block scalars) must reject with parse error. Check `frontmatter.ml` for correctness of the YAML subset parser.
- **Callouts**: `> [!note]` etc. Check callout kind extraction and title parsing.
- **Footnote definitions**: `[^label]: content`. Does inline parsing in footnote content work?
- **Tables**: Are they handled? The spec mentions CommonMark inline + Obsidian extensions. Check if pipe tables are missing (a gap, not a bug per se).
- **Thematic breaks**: `---`, `***`, `___` — are they distinguished from frontmatter delimiters and setext underlines?

### Link resolution logic (indexer.ml, note.ml)

- **inv-l1qy**: Wikilink target matching: filename (without .md) > frontmatter aliases > H1 text, case-insensitive.
- **inv-l2rz**: Shortest-unique-path tiebreaker, then alphabetical.
- **inv-l3sa**, **inv-l4tb**: Heading/block fragment resolution within resolved notes.
- Ghost notes (`state = unresolved`): do they get created for unresolved wikilink targets? Do they get promoted correctly when the file appears?
- **inv-f6fx**: Path traversal rejection (`..` segments, absolute paths in wikilinks).

### Schema and indexing correctness (indexer.ml, schema.ml)

- **inv-g0ac–inv-g0am**: Are all Note, Section, Block, Tag columns populated as specified?
- Are edge relationships (`LinksTo`, `Embeds`, `LinksToSection`, `LinksToBlock`, `Tagged`, `HasSection`, `HasBlock`, `ParentSection`) created correctly and completely?
- Does `Section.id` uniqueness hold? What about the synthetic level-0 section?
- **inv-g0al**: Does the Meta table hold the expected fields? Is schema/embedding dimension mismatch detected at connection open?
- Does indexing handle re-indexing correctly (mtime comparison, content hash)?
- **inv-i9dl**: Are per-file writes in one transaction?
- **inv-iaem**: Is the flock correctly acquired and released?
- **inv-i7bj**: Are FTS/vector indexes rebuilt at the right times?

### Search correctness (search.ml, graph_query.ml, cypher.ml)

- BM25 FTS search: is the query properly tokenized/escaped for LadybugDB FTS?
- Vector search: does `vsearch` produce correct results given an embedding?
- Reciprocal Rank Fusion in `query`: is the fusion formula correct?
- **inv-s7hq**: Cypher mutation rejection — does the parse-time check catch all mutating keywords and procedures?
- **inv-sakt**: Backlinks in search hits — correct capping at `search.backlinks_cap`?

### Edge cases and boundary conditions

- Empty vault (no .md files).
- Empty markdown file (zero bytes).
- File with only frontmatter.
- File with only whitespace/blank lines.
- Non-UTF-8 files (`inv-f4dv`).
- Symlinks (`inv-f3cu`).
- Wikilink with Unicode targets/headings/aliases.
- Concurrent file modifications during indexing.
- Files with only a thematic break or a single code fence that never closes.

---

## 2. Code Quality Review

Evaluate the codebase as production OCaml. Focus on structure, clarity, maintainability.

### Module organization

- Are the module boundaries clear and minimal? Does each `.ml`/`.mli` pair have a single responsibility?
- Are `.mli` files properly restrictive? Do they expose only what's needed or leak implementation details?
- **inv-e1mu–inv-e3ow**: Effect placement. Is `Effect.t` used only at I/O boundaries? Are pure functions kept pure?
- Are there modules that should be split (e.g., `indexer.ml`, `parser.ml`)?

### Error handling

- Are errors typed as sum types (`type error = A of ... | B of ...`) or using bare strings/exceptions?
- Are errors actionable? Do they carry enough context (operation name, file path, cause)?
- Are there swallowed errors, `ignore`'d results, or silent fallthroughs?
- Are `assert false` cases reachable? In `parse_list`, there's an `assert false` — is it truly unreachable?
- How are `Option.get` uses justified? Are they guarded by prior checks?

### Code patterns and idioms

- Use of pipelines (`|>`), combinators, `Option.map`/`Option.bind` vs. explicit pattern matching.
- Recursive helper functions: are they tail-recursive where needed? Are large lists (vault files) processed with `List.rev` accumulation?
- String operations: are there performance concerns with repeated `String.sub`, `String.concat`, `String.trim` in parsing hot paths?
- Use of mutable state (`ref`): is it justified and local to a function body?
- Pattern matching: are matches exhaustive? Does the compiler warn about partial matches?

### Redundancy and duplication

- Are there duplicate helper functions across modules (e.g., `contains_substring`, `trim_slashes`, `pad2`)?
- Does `emitter.ml` mirror parser logic? Is there DRY violation?
- Are there dead code paths, unreachable match branches, unused functions?

### Naming and documentation

- Are function names clear and consistent?
- Do `.mli` files have doc comments on public functions/types?
- Are internal helper names concise but self-documenting?

### Testing surface

- Beyond this review, note where test coverage gaps are likely (infer from code complexity and invariant count).

---

## 3. AI Slop Review

This codebase is partially AI-generated. Identify telltale signs and patterns that degrade quality.

### What to look for

1. **Excessive commentary**: Comments that restate the code verbatim, especially single-line comments like `(* increment counter *)` above `counter := !counter + 1`.

2. **Overly verbose docstrings**: Multi-paragraph module-level comments that say nothing beyond the module name. Docstrings that explain *what* is obvious rather than *why* a non-obvious choice was made.

3. **Gratuitous abstraction**: Type aliases that are only used once. Helper functions that are one-line wrappers around a stdlib function. Intermediate types that don't add safety or clarity.

4. **Redundant pattern matching**: `match x with Some v -> do v | None -> None` instead of `Option.map do x`. Explicit `match` where `Option.bind`/`Result.bind`/`List.map` would suffice.

5. **Hedging language in comments**: "This should probably work", "TODO: maybe handle this", "This is a bit hacky but...". Comments that express uncertainty instead of fixing the issue.

6. **Inconsistent style**: Some functions use `List.map`, others the equivalent `for` loop. Some use `|>` pipelines, others deeply nested function calls. Flag this as AI slop when there's no apparent intent behind the inconsistency.

7. **Hallucinated OCaml patterns**: Uses of non-existent stdlib functions, incorrect module paths, types that don't exist. Synthetic-looking code that would not compile.

8. **Over-engineered error types**: A `type error` variant with many constructors where fewer would suffice. Error types that distinguish cases the caller never needs to differentiate.

9. **Defensive but useless checks**: `if x > 0 && x < max then ... else assert false` where `x` is already proven to be in range. Belt-and-suspenders guards.

10. **Repetitive block structure**: Multiple functions with identical preambles (e.g., `let text = line_text_without_newline line.text in let len = String.length text in ...`). Extractable patterns that weren't extracted.

11. **Placeholder implementations**: Functions that return `Ok ()` or `[]` with a comment like "implement later". Dead stubs.

12. **Copy-paste with minor variations**: Two functions that differ only by one character/string (e.g., `**` vs `__` emphasis handling literally duplicated instead of parameterized).

### Specific areas to inspect

- **parser.ml**: The inline parsing loop. Look for duplicated emphasis/strong/highlight handling (the `*`, `_`, `=` families).
- **indexer.ml**: Check for repetitive transaction patterns, duplicated error wrapping.
- **emitter.ml**: Does it reconstruct markdown from AST? Check if it mirrors parser logic instead of being an independent emitter.
- **output.ml / json_view.ml**: JSON serialization — is there a hand-rolled JSON type separate from whatever the rest of the codebase uses?
- **note.ml**: Slug generation, timestamp formatting — small utility functions that might be duplicated or over-engineered.
- **health.ml**: Is this a skeletal module with mostly placeholder checks?

### Output format for AI slop findings

For each finding, provide:
- **Location**: file:line or function name
- **Pattern**: which telltale sign (from the list above)
- **Severity**: cosmetic / minor / medium / major
- **Suggestion**: what to replace it with (be specific)

---

## Output Format

Structure your review as:

```markdown
# Indago Library Review

## 1. Correctness Review
### Parser
Findings...
### Link Resolution
Findings...
### Schema & Indexing
Findings...
### Search
Findings...
### Edge Cases
Findings...

## 2. Code Quality Review
### Module Organization
Findings...
### Error Handling
Findings...
### Code Patterns
Findings...
### Redundancy
Findings...
### Naming & Documentation
Findings...
### Testing Gaps (inferred)
Findings...

## 3. AI Slop Review
### Finding 1: [Pattern] — [Severity]
...
### Summary
- Total findings: N
- By severity: cosmetic X, minor Y, medium Z, major W
```

Be specific. Cite line numbers where possible. Quote code snippets for the most important findings. Do not summarize — be exhaustive within reason.

---

Below is the complete library source code to review.
This file is a merged representation of a subset of the codebase, containing specifically included files, combined into a single document by Repomix.
The content has been processed where comments have been removed.

# File Summary

## Purpose
This file contains a packed representation of a subset of the repository's contents that is considered the most important context.
It is designed to be easily consumable by AI systems for analysis, code review,
or other automated processes.

## File Format
The content is organized as follows:
1. This summary section
2. Repository information
3. Directory structure
4. Repository files (if enabled)
5. Multiple file entries, each consisting of:
  a. A header with the file path (## File: path/to/file)
  b. The full contents of the file in a code block

## Usage Guidelines
- This file should be treated as read-only. Any changes should be made to the
  original repository files, not this packed version.
- When processing this file, use the file path to distinguish
  between different files in the repository.
- Be aware that this file may contain sensitive information. Handle it with
  the same level of security as you would the original repository.

## Notes
- Some files may have been excluded based on .gitignore rules and Repomix's configuration
- Binary files are not included in this packed representation. Please refer to the Repository Structure section for a complete list of file paths, including binary files
- Only files matching these patterns are included: lib/indago/*.ml, lib/indago/*.mli, lib/indago/dune, dune-project, indago.opam, .spec/invariants.md
- Files matching patterns in .gitignore are excluded
- Files matching default ignore patterns are excluded
- Code comments have been removed from supported file types
- Files are sorted by Git change count (files with more changes are at the bottom)

# Directory Structure
```
.spec/
  invariants.md
lib/
  indago/
    ast.ml
    ast.mli
    config.ml
    config.mli
    cypher.ml
    cypher.mli
    db.ml
    db.mli
    document.ml
    document.mli
    dune
    embedding_config.ml
    embedding_config.mli
    embedding.ml
    embedding.mli
    emitter.ml
    emitter.mli
    frontmatter.ml
    frontmatter.mli
    graph_query.ml
    graph_query.mli
    health.ml
    health.mli
    indago.ml
    indago.mli
    indexer_ast_collect.ml
    indexer_ast_collect.mli
    indexer_embedding_queue.ml
    indexer_embedding_queue.mli
    indexer_freshness.ml
    indexer_freshness.mli
    indexer_link_resolver.ml
    indexer_link_resolver.mli
    indexer_note_writer.ml
    indexer_note_writer.mli
    indexer_sections.ml
    indexer_sections.mli
    indexer.ml
    indexer.mli
    json_view.ml
    json_view.mli
    note.ml
    note.mli
    output.ml
    output.mli
    parse_error.ml
    parse_error.mli
    parser_inline.ml
    parser_inline.mli
    parser_line.ml
    parser_line.mli
    parser_reference.ml
    parser_reference.mli
    parser.ml
    parser.mli
    position.ml
    position.mli
    query_embed.ml
    query_embed.mli
    schema.ml
    schema.mli
    search.ml
    search.mli
    slug.ml
    slug.mli
    string_util.ml
    string_util.mli
    unicode_string.ml
    unicode_string.mli
    vault.ml
    vault.mli
dune-project
indago.opam
```

# Files

## File: lib/indago/embedding.ml
```
let error_to_string = function
  | Eta_ai.Eta_http_error _ -> "http error"
  | Provider_error { provider; status; code; message; _ } ->
      Printf.sprintf "%s provider error%s%s: %s" provider
        (match status with None -> "" | Some status -> " status " ^ string_of_int status)
        (match code with None -> "" | Some code -> " code " ^ code)
        message
  | Decode_error { provider; message; _ } ->
      Printf.sprintf "%s decode error: %s" provider message
  | Invalid_tool { name; message } ->
      Printf.sprintf "invalid tool %s: %s" name message
  | Unsupported { provider; feature } ->
      Printf.sprintf "%s does not support %s" provider feature

let request ~model ~dimensions ~input =
  let open Eta_ai in
  {
    embedding_model = model;
    embedding_input = input;
    encoding_format = Some "float";
    dimensions = Some dimensions;
    user = None;
  }
```

## File: lib/indago/embedding.mli
```
val error_to_string : Eta_ai.ai_error -> string
val request :
  model:string -> dimensions:int -> input:Eta_ai.embedding_input -> Eta_ai.embedding_request
```

## File: lib/indago/emitter.mli
```
val emit : Document.t -> string
```

## File: lib/indago/frontmatter.mli
```
val parse :
  source:string ->
  start_offset:int ->
  raw:string ->
  (Ast.frontmatter, Parse_error.t) result
```

## File: lib/indago/graph_query.mli
```
type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val links : Db.Connection.t -> note_id:string -> ((string * string) list, error) result
val backlinks : Db.Connection.t -> note_id:string -> ((string * string) list, error) result
val tagged : Db.Connection.t -> tag:string -> (string list, error) result
val orphans : Db.Connection.t -> unit -> (string list, error) result
val neighborhood : Db.Connection.t -> note_id:string -> depth:int -> ((string * int) list, error) result
```

## File: lib/indago/health.mli
```
type severity = Info | Warning | Error
type status = Pass | Fail | Unknown

type check = {
  id : string;
  severity : severity;
  status : status;
  message : string;
  remediation : string option;
}

val make :
  ?remediation:string ->
  id:string ->
  severity:severity ->
  status:status ->
  message:string ->
  unit ->
  check

val severity_to_string : severity -> string
val status_to_string : status -> string
val check_to_json : check -> Output.Json.t
val checks_to_json : check list -> Output.Json.t

val int_query_result :
  Db.Connection.t -> string -> (int option, Eta_ladybug.error) result

val section_embedding_coverage :
  Db.Connection.t -> Embedding_config.t -> (int * int, Eta_ladybug.error) result
```

## File: lib/indago/indexer_ast_collect.ml
```
let inline_text inlines =
  let buffer = Buffer.create 64 in
  let rec inline ({ Ast.value; _ } : Ast.inline) =
    match value with
    | Text text | Code_span text | Autolink text | Html_inline text | Math_span text ->
        Buffer.add_string buffer text
    | Emphasis children | Strong children | Highlight children -> List.iter inline children
    | Markdown_link { label; _ } | Image { alt = label; _ } -> List.iter inline label
    | Soft_break | Hard_break -> Buffer.add_char buffer '\n'
    | Wikilink link | Embed link -> (
        match link.alias with
        | Some alias -> List.iter inline alias
        | None -> Buffer.add_string buffer link.target)
    | Tag tag -> Buffer.add_string buffer ("#" ^ tag)
    | Block_id id -> Buffer.add_string buffer ("^" ^ id)
    | Dataview_field { key; value } ->
        Buffer.add_string buffer key;
        Buffer.add_string buffer ":: ";
        List.iter inline value
    | Footnote_ref label -> Buffer.add_string buffer label
  in
  List.iter inline inlines;
  Buffer.contents buffer

type t = {
  links : Ast.wikilink list;
  embeds : Ast.wikilink list;
  tags : string list;
  block_ids : (string * Position.t) list;
  inline_fields : (string * string) list;
}

let empty =
  { links = []; embeds = []; tags = []; block_ids = []; inline_fields = [] }

let rec inline acc ({ Ast.value; _ } : Ast.inline) =
  match value with
  | Wikilink link ->
      let acc = { acc with links = link :: acc.links } in
      (match link.alias with None -> acc | Some alias -> List.fold_left inline acc alias)
  | Embed link ->
      let acc = { acc with embeds = link :: acc.embeds } in
      (match link.alias with None -> acc | Some alias -> List.fold_left inline acc alias)
  | Tag tag -> { acc with tags = tag :: acc.tags }
  | Emphasis children | Strong children | Highlight children
  | Markdown_link { label = children; _ } | Image { alt = children; _ } ->
      List.fold_left inline acc children
  | Dataview_field { key; value = children } ->
      let acc =
        { acc with inline_fields = (key, inline_text children) :: acc.inline_fields }
      in
      List.fold_left inline acc children
  | _ -> acc

and list_item acc (item : Ast.list_item) =
  let acc = List.fold_left inline acc item.content in
  let acc =
    match item.block_id with
    | None -> acc
    | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }
  in
  let acc = List.fold_left list_item acc item.children in
  List.fold_left block acc item.blocks

and block acc (item : Ast.block) =
  let acc =
    match item.value with
    | Heading { content; _ } | Paragraph content | Footnote_def { content; _ } ->
        List.fold_left inline acc content
    | Callout { title; contents; _ } ->
        let acc = List.fold_left inline acc title in
        List.fold_left block acc contents
    | Block_quote contents -> List.fold_left block acc contents
    | List items -> List.fold_left list_item acc items
    | _ -> acc
  in
  match item.block_id with
  | None -> acc
  | Some id -> { acc with block_ids = (id, item.position) :: acc.block_ids }

let blocks blocks = List.fold_left block empty blocks
```

## File: lib/indago/indexer_ast_collect.mli
```
val inline_text : Ast.inline list -> string

type t = {
  links : Ast.wikilink list;
  embeds : Ast.wikilink list;
  tags : string list;
  block_ids : (string * Position.t) list;
  inline_fields : (string * string) list;
}

val empty : t
val inline : t -> Ast.inline -> t
val list_item : t -> Ast.list_item -> t
val block : t -> Ast.block -> t
val blocks : Ast.block list -> t
```

## File: lib/indago/indexer_embedding_queue.ml
```
type provider = {
  model_id : string;
  config_hash : string;
}

type section = {
  section_id : string;
  note_id : string;
  note_title : string;
  section_text : string;
  section_payload : string;
  content_hash : string;
  level : int;
  heading : string;
  byte_start : int;
  embedding_model_id : Db.Value.t;
  embedding_config_hash : Db.Value.t;
}

let payload ~title ~breadcrumb ~text =
  if String.equal breadcrumb "" then title ^ "\n\n" ^ text
  else title ^ "\n" ^ breadcrumb ^ "\n\n" ^ text

let attach_payloads rows =
  let sorted =
    List.sort
      (fun left right ->
        match String.compare left.note_id right.note_id with
        | 0 -> Int.compare left.byte_start right.byte_start
        | value -> value)
      rows
  in
  let rec run current_note stack acc = function
    | [] -> List.rev acc
    | section :: rest ->
        let stack = if String.equal current_note section.note_id then stack else [] in
        let stack = List.filter (fun parent -> parent.level < section.level) stack in
        let breadcrumb =
          if section.level = 0 || String.equal section.heading "" then ""
          else
            List.rev_map (fun parent -> parent.heading) stack
            @ [ section.heading ]
            |> String.concat " > "
        in
        let section =
          {
            section with
            section_payload =
              payload ~title:section.note_title ~breadcrumb
                ~text:section.section_text;
          }
        in
        let stack = if section.level = 0 then stack else section :: stack in
        run section.note_id stack (section :: acc) rest
  in
  run "" [] [] sorted

let needs_embedding provider section =
  match (section.embedding_model_id, section.embedding_config_hash) with
  | Db.Value.String model_id, Db.Value.String config_hash ->
      (not (String.equal model_id provider.model_id))
      || not (String.equal config_hash provider.config_hash)
  | _ -> true

let utf8_char_width byte =
  if byte land 0b1000_0000 = 0 then 1
  else if byte land 0b1110_0000 = 0b1100_0000 then 2
  else if byte land 0b1111_0000 = 0b1110_0000 then 3
  else if byte land 0b1111_1000 = 0b1111_0000 then 4
  else 1

let valid_utf8_prefix_length text max_bytes =
  let limit = min (String.length text) max_bytes in
  let rec codepoint_start index =
    if index <= 0 then 0
    else
      let byte = Char.code text.[index] in
      if byte land 0b1100_0000 = 0b1000_0000 then
        codepoint_start (index - 1)
      else index
  in
  if limit = String.length text then limit
  else
    let start = codepoint_start (limit - 1) in
    let width = utf8_char_width (Char.code text.[start]) in
    if start + width <= limit then limit else start

let truncate_payload ?(max_bytes = 32 * 1024) ~section_id text =
  if String.length text <= max_bytes then text
  else (
    let length = valid_utf8_prefix_length text max_bytes in
    Output.Stderr.warn
      (Printf.sprintf "embedding payload truncated for %s by %d bytes" section_id
         (String.length text - length));
    String.sub text 0 length)

let rec take_loop n acc = function
  | [] -> (List.rev acc, [])
  | rest when n = 0 -> (List.rev acc, rest)
  | item :: rest -> take_loop (n - 1) (item :: acc) rest

let take n items = take_loop n [] items

(* Batching is local to embedding queue scheduling for now; keeping it here avoids
   a shared list utility whose only production caller would be this module. *)
let batches size items =
  if size <= 0 then invalid_arg "Indexer.embed_pending: batch_size must be positive";
  let rec loop acc = function
    | [] -> List.rev acc
    | items ->
        let batch, rest = take size items in
        loop (batch :: acc) rest
  in
  loop [] items
```

## File: lib/indago/indexer_embedding_queue.mli
```
type provider = {
  model_id : string;
  config_hash : string;
}

type section = {
  section_id : string;
  note_id : string;
  note_title : string;
  section_text : string;
  section_payload : string;
  content_hash : string;
  level : int;
  heading : string;
  byte_start : int;
  embedding_model_id : Db.Value.t;
  embedding_config_hash : Db.Value.t;
}

val attach_payloads : section list -> section list
val needs_embedding : provider -> section -> bool
val truncate_payload : ?max_bytes:int -> section_id:string -> string -> string
val take : int -> 'a list -> 'a list * 'a list
val batches : int -> 'a list -> 'a list list
```

## File: lib/indago/indexer_freshness.ml
```
type error = File_error of string

let pp_error ppf = function
  | File_error message -> Format.pp_print_string ppf message

type file_snapshot = {
  source : string;
  mtime_ms : int64;
}

let file_stat path =
  try Ok (Unix.stat path)
  with Unix.Unix_error (_, _, message) -> Error (File_error message)

let mtime_ms_of_stat stat = Int64.of_float (stat.Unix.st_mtime *. 1000.)

let read_snapshot path =
  let ( let* ) = Result.bind in
  let* before = file_stat path in
  let source =
    try Ok (In_channel.with_open_bin path In_channel.input_all)
    with Sys_error message -> Error (File_error message)
  in
  let* source = source in
  let* after = file_stat path in
  if
    before.Unix.st_size <> after.Unix.st_size
    || before.Unix.st_mtime <> after.Unix.st_mtime
  then
    Error
      (File_error
         "file changed while it was being indexed; rerun indexing after writes finish")
  else Ok { source; mtime_ms = mtime_ms_of_stat after }

let timestamp_of_mtime_ms mtime_ms =
  let time = Int64.to_float mtime_ms /. 1000. in
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d"
    (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday tm.tm_hour tm.tm_min tm.tm_sec
```

## File: lib/indago/indexer_freshness.mli
```
type error = File_error of string

val pp_error : Format.formatter -> error -> unit

type file_snapshot = {
  source : string;
  mtime_ms : int64;
}

val read_snapshot : string -> (file_snapshot, error) result
val timestamp_of_mtime_ms : int64 -> string
```

## File: lib/indago/indexer_link_resolver.ml
```
type note_candidate = {
  id : string;
  relative_path : string;
  filename : string;
  title : string;
  aliases : string list;
}

let lowercase = Unicode_string.lowercase

type index = {
  all : note_candidate list;
  sort_keys : (string, int * string) Hashtbl.t;
  by_filename : (string, note_candidate) Hashtbl.t;
  by_alias : (string, note_candidate) Hashtbl.t;
  by_title : (string, note_candidate) Hashtbl.t;
}

let path_without_extension path = Filename.remove_extension path

let starts_with ~prefix value =
  let prefix_length = String.length prefix in
  String.length value >= prefix_length
  && String.sub value 0 prefix_length = prefix

let path_prefix target =
  match List.rev (String.split_on_char '/' target) with
  | [] | [ _ ] -> None
  | _ :: reversed_prefix ->
      Some (String.concat "/" (List.rev reversed_prefix))

let candidate_path_key candidate = path_without_extension candidate.relative_path
let path_segments path = String.split_on_char '/' path

let suffixes path =
  let rec loop acc = function
    | [] -> List.rev acc
    | _ :: rest as parts -> loop (String.concat "/" parts :: acc) rest
  in
  loop [] (path_segments path)

let shortest_unique_suffix_length all candidate =
  let path = candidate_path_key candidate |> lowercase in
  let all_paths =
    List.map (fun candidate -> candidate_path_key candidate |> lowercase) all
  in
  suffixes path
  |> List.find_opt (fun suffix ->
         all_paths
         |> List.filter (fun candidate_path ->
                String.equal candidate_path suffix
                || String.ends_with ~suffix:("/" ^ suffix) candidate_path)
         |> List.length
         |> Int.equal 1)
  |> Option.value ~default:path
  |> String.length

let candidate_sort_key all candidate =
  ( shortest_unique_suffix_length all candidate,
    lowercase (candidate_path_key candidate) )

let candidate_sort sort_keys left right =
  let left_key = Hashtbl.find sort_keys left.id in
  let right_key = Hashtbl.find sort_keys right.id in
  match Int.compare (fst left_key) (fst right_key) with
  | 0 -> String.compare (snd left_key) (snd right_key)
  | value -> value

let choose_candidate index candidates =
  match List.sort (candidate_sort index.sort_keys) candidates with
  | [] -> None
  | candidate :: _ -> Some candidate.id

let under_prefix prefix candidate =
  starts_with ~prefix:(lowercase prefix ^ "/")
    (lowercase (candidate_path_key candidate))

let matches_path_suffix target candidate =
  let path = candidate_path_key candidate |> lowercase in
  let target = lowercase target in
  String.equal path target || String.ends_with ~suffix:("/" ^ target) path

let filename_stem filename =
  filename |> Filename.basename |> Filename.remove_extension

let add_candidate table key candidate =
  Hashtbl.add table (lowercase key) candidate

let build candidates =
  let size = max 16 (List.length candidates) in
  let by_filename = Hashtbl.create size in
  let by_alias = Hashtbl.create size in
  let by_title = Hashtbl.create size in
  let sort_keys = Hashtbl.create size in
  List.iter
    (fun candidate ->
      Hashtbl.replace sort_keys candidate.id (candidate_sort_key candidates candidate);
      add_candidate by_filename (filename_stem candidate.filename) candidate;
      add_candidate by_title candidate.title candidate;
      List.iter (fun alias -> add_candidate by_alias alias candidate) candidate.aliases)
    candidates;
  { all = candidates; sort_keys; by_filename; by_alias; by_title }

let resolve index target =
  let basename = Filename.basename target in
  let target_key = lowercase basename in
  let candidates table key = Hashtbl.find_all table (lowercase key) in
  let filename_matches, alias_matches, title_matches =
    match path_prefix target with
    | None ->
        ( candidates index.by_filename basename,
          candidates index.by_alias target,
          candidates index.by_title target )
    | Some prefix ->
        let scoped =
          List.filter
            (fun candidate ->
              under_prefix prefix candidate || matches_path_suffix target candidate)
            index.all
        in
        ( List.filter
            (fun candidate ->
              String.equal (lowercase (filename_stem candidate.filename)) target_key)
            scoped,
          List.filter
            (fun candidate ->
              List.exists
                (fun alias -> String.equal (lowercase alias) target_key)
                candidate.aliases)
            scoped,
          List.filter
            (fun candidate -> String.equal (lowercase candidate.title) target_key)
            scoped )
  in
  (* Path-scoped lookups filter the candidate set, but the sort key stays global
     so the same target text keeps the same deterministic winner everywhere. *)
  match choose_candidate index filename_matches with
  | Some _ as id -> id
  | None -> (
      match choose_candidate index alias_matches with
      | Some _ as id -> id
      | None -> choose_candidate index title_matches)

let resolve_candidate candidates target = resolve (build candidates) target
```

## File: lib/indago/indexer_link_resolver.mli
```
type note_candidate = {
  id : string;
  relative_path : string;
  filename : string;
  title : string;
  aliases : string list;
}

type index

val build : note_candidate list -> index
val resolve : index -> string -> string option
val resolve_candidate : note_candidate list -> string -> string option
```

## File: lib/indago/indexer_note_writer.mli
```
type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Duplicate_note_id of {
      id : string;
      existing_relative : string;
      new_relative : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

type note = {
  id : string;
  title : string;
  relative_path : string;
  filename : string;
  content_hash : string;
  mtime_ms : int64;
  aliases : string list;
  created : string option;
  frontmatter : string;
  inline_fields : string;
}

type t = {
  note : note;
  source : string;
  sections : Indexer_sections.indexed_section list;
  block_ids : (string * Position.t) list;
  inline_tags : string list;
  frontmatter_tags : string list;
  ghost_ids : string list;
  promotion_ghost_ids : string list;
  link_targets : string list;
  embed_targets : string list;
  links_with_target : (Ast.wikilink * string) list;
  embeds_with_target : (Ast.wikilink * string) list;
}

val persist : Db.Connection.t -> t -> (unit, error) result
val create_planned_note_stubs :
  Db.Connection.t -> Indexer_link_resolver.note_candidate list -> (unit, error) result
val cleanup_deleted_files : Db.Connection.t -> string list -> (bool, error) result
```

## File: lib/indago/indexer_sections.ml
```
type indexed_section = {
  section_id : string;
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  parent_id : string option;
}

type heading_seed = {
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
}

let substring source start stop = String.sub source start (max 0 (stop - start))

let unique_heading_id seen heading =
  let base =
    match Slug.heading heading with
    | "" -> "section"
    | slug -> slug
  in
  let rec loop suffix =
    let candidate =
      if suffix = 1 then base else Printf.sprintf "%s-%d" base suffix
    in
    if Hashtbl.mem seen candidate then loop (suffix + 1)
    else (
      Hashtbl.add seen candidate ();
      candidate)
  in
  loop 1

let section_seeds blocks =
  let seen = Hashtbl.create 16 in
  List.filter_map
    (fun (block : Ast.block) ->
      match block.value with
      | Heading { level; content } ->
          let heading = Indexer_ast_collect.inline_text content in
          Some
            {
              level;
              heading;
              heading_id = unique_heading_id seen heading;
              byte_start = Position.start_offset block.position;
            }
      | _ -> None)
    blocks

let build ?(body_start = 0) ~note_id ~source blocks =
  let seeds = section_seeds blocks in
  let body_start =
    match blocks with
    | [] -> body_start
    | block :: _ -> Position.start_offset block.position
  in
  let first_heading_start =
    match seeds with [] -> String.length source | seed :: _ -> seed.byte_start
  in
  let synthetic =
    {
      section_id = note_id ^ "#0";
      level = 0;
      heading = "";
      heading_id = "";
      byte_start = body_start;
      byte_end = first_heading_start;
      text = substring source body_start first_heading_start;
      parent_id = None;
    }
  in
  let rec loop index (stack : indexed_section list) acc = function
    | [] -> List.rev acc
    | seed :: rest ->
        let byte_end =
          match rest with [] -> String.length source | next :: _ -> next.byte_start
        in
        let stack =
          List.filter
            (fun (parent : indexed_section) -> parent.level < seed.level)
            stack
        in
        let parent_id =
          match stack with
          | parent :: _ -> Some parent.section_id
          | [] -> Some synthetic.section_id
        in
        let section =
          {
            section_id = note_id ^ "#" ^ string_of_int index;
            level = seed.level;
            heading = seed.heading;
            heading_id = seed.heading_id;
            byte_start = seed.byte_start;
            byte_end;
            text = substring source seed.byte_start byte_end;
            parent_id;
          }
        in
        loop (index + 1) (section :: stack) (section :: acc) rest
  in
  loop 1 [] [ synthetic ] seeds
```

## File: lib/indago/indexer_sections.mli
```
type indexed_section = {
  section_id : string;
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  parent_id : string option;
}

val build :
  ?body_start:int -> note_id:string -> source:string -> Ast.block list -> indexed_section list
```

## File: lib/indago/parse_error.ml
```
type t = { position : Position.t; message : string }

let make ~position ~message = { position; message }
let position t = t.position
let message t = t.message

let pp formatter t =
  Format.fprintf formatter "%s at bytes %d..%d" t.message
    (Position.start_offset t.position)
    (Position.end_offset t.position)
```

## File: lib/indago/parse_error.mli
```
type t = { position : Position.t; message : string }

val make : position:Position.t -> message:string -> t
val position : t -> Position.t
val message : t -> string
val pp : Format.formatter -> t -> unit
```

## File: lib/indago/parser_inline.ml
```
let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let inline position value : Ast.inline = { Ast.position; value }
let starts_with_at source index prefix =
  let prefix_len = String.length prefix in
  index + prefix_len <= String.length source
  && String.sub source index prefix_len = prefix

let find_from source start needle =
  let len = String.length source and needle_len = String.length needle in
  let rec loop index =
    if index + needle_len > len then None
    else if starts_with_at source index needle then Some index
    else loop (index + 1)
  in
  loop start

let text_inline ~base text = inline (pos base (base + String.length text)) (Ast.Text text)

let normalize_code_span contents =
  let len = String.length contents in
  if len >= 2 && contents.[0] = ' ' && contents.[len - 1] = ' ' then
    let inner = String.sub contents 1 (len - 2) in
    if String.exists (fun ch -> ch <> ' ' && ch <> '\t' && ch <> '\n' && ch <> '\r') inner
    then inner
    else contents
  else contents

let split_once text ch =
  match String.index_opt text ch with
  | None -> (text, None)
  | Some index ->
      ( String.sub text 0 index,
        Some (String.sub text (index + 1) (String.length text - index - 1)) )

let lookup_reference = Parser_reference.lookup
let parse_link_target = Parser_reference.parse_target
let strip_angle_destination = Parser_reference.strip_angle_destination

let find_closing_label text open_index =
  let len = String.length text in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
      | '[' -> loop (depth + 1) (index + 1)
      | ']' when depth = 0 -> Some index
      | ']' -> loop (depth - 1) (index + 1)
      | _ -> loop depth (index + 1)
  in
  loop 0 (open_index + 1)

let find_closing_destination text open_index =
  let len = String.length text in
  let rec loop depth index =
    if index >= len then None
    else
      match text.[index] with
      | '\\' -> loop depth (min len (index + 2))
      | '(' -> loop (depth + 1) (index + 1)
      | ')' when depth = 0 -> Some index
      | ')' -> loop (depth - 1) (index + 1)
      | _ -> loop depth (index + 1)
  in
  loop 0 (open_index + 1)

let find_code_span_close text open_index =
  let len = String.length text in
  let rec run_length index =
    if index < len && text.[index] = '`' then 1 + run_length (index + 1) else 0
  in
  let width = run_length open_index in
  let rec loop index =
    if index + width > len then None
    else if text.[index] = '`' && run_length index = width then Some (index, width)
    else loop (index + 1)
  in
  loop (open_index + width)

let syntax_skip text index =
  match text.[index] with
  | '`' -> (
      match find_code_span_close text index with
      | None -> index + 1
      | Some (close, width) -> close + width)
  | '!' when index + 2 < String.length text && starts_with_at text (index + 1) "[[" -> (
      match find_from text (index + 3) "]]" with
      | None -> index + 1
      | Some close -> close + 2)
  | '[' when index + 1 < String.length text && text.[index + 1] = '[' -> (
      match find_from text (index + 2) "]]" with
      | None -> index + 1
      | Some close -> close + 2)
  | '[' -> (
      match find_closing_label text index with
      | Some close when close + 1 < String.length text && text.[close + 1] = '(' -> (
          match find_closing_destination text (close + 1) with
          | None -> index + 1
          | Some dest_close -> dest_close + 1)
      | Some close when close + 1 < String.length text && text.[close + 1] = '[' -> (
          match String.index_from_opt text (close + 2) ']' with
          | None -> index + 1
          | Some ref_close -> ref_close + 1)
      | _ -> index + 1)
  | _ -> index + 1

let find_delimiter text start delimiter =
  let len = String.length text and delimiter_len = String.length delimiter in
  let rec loop index =
    if index + delimiter_len > len then None
    else if starts_with_at text index delimiter then Some index
    else loop (syntax_skip text index)
  in
  loop start

let escaped_at text index =
  let rec count backslashes i =
    if i >= 0 && text.[i] = '\\' then count (backslashes + 1) (i - 1)
    else backslashes
  in
  count 0 (index - 1) mod 2 = 1

let valid_math_open text index =
  index + 1 < String.length text
  && not (escaped_at text index)
  && (index = 0 || text.[index - 1] <> '$')
  && text.[index + 1] <> '$'
  && not
       (match text.[index + 1] with
       | ' ' | '\t' | '\n' | '\r' | '0' .. '9' -> true
       | _ -> false)

let valid_math_close text index =
  index > 0
  && not (escaped_at text index)
  && (index = 0 || text.[index - 1] <> '$')
  && (index + 1 >= String.length text || text.[index + 1] <> '$')
  && not (match text.[index - 1] with ' ' | '\t' | '\n' | '\r' -> true | _ -> false)

let find_math_close text start =
  let rec loop index =
    match find_delimiter text index "$" with
    | None -> None
    | Some close when valid_math_close text close -> Some close
    | Some close -> loop (close + 1)
  in
  loop start

let is_alnum = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' -> true
  | _ -> false

let intraword_underscore text index width =
  let before = index > 0 && is_alnum text.[index - 1] in
  let after = index + width < String.length text && is_alnum text.[index + width] in
  before && after

let parse_wikilink_parts body =
  let target_part, alias = split_once body '|' in
  let target, heading, block =
    match String.index_opt target_part '#' with
    | None -> (target_part, None, None)
    | Some index ->
        let target = String.sub target_part 0 index in
        let fragment =
          String.sub target_part (index + 1) (String.length target_part - index - 1)
        in
        if String.starts_with ~prefix:"^" fragment then
          (target, None, Some (String.sub fragment 1 (String.length fragment - 1)))
        else (target, Some fragment, None)
  in
  (target, heading, block, alias)

let is_tag_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '/' -> true
  | _ -> false

let is_word_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _ -> false

let is_autolink text =
  (String.starts_with ~prefix:"http://" text
  || String.starts_with ~prefix:"https://" text
  || String.starts_with ~prefix:"mailto:" text)
  && not (String.contains text ' ')

let dataview_key text =
  let key = String.trim text in
  if key = "" || String.exists (function ' ' | '\t' | '\n' -> true | _ -> false) key then
    None
  else Some key

let rec parse_inlines ?(references = []) ~base text =
  let len = String.length text in
  let parse_wikilink_node ~bang ~base body =
    let target, heading, block, alias_text = parse_wikilink_parts body in
    let alias =
      Option.map
        (fun alias ->
          let marker_len = if bang then 3 else 2 in
          parse_inlines ~references
            ~base:(base + marker_len + String.length body - String.length alias)
            alias)
        alias_text
    in
    let link = { Ast.target; heading; block; alias } in
    if bang then inline (pos base (base + String.length body + 5)) (Embed link)
    else inline (pos base (base + String.length body + 4)) (Wikilink link)
  in
  let rec emit_text from until acc =
    if until <= from then acc
    else text_inline ~base:(base + from) (String.sub text from (until - from)) :: acc
  and emit_delimited index text_start acc ~width ~delimiter ~make =
    match find_delimiter text (index + width) delimiter with
    | None -> loop (index + 1) text_start acc
    | Some close ->
        let inner = String.sub text (index + width) (close - index - width) in
        let acc = emit_text text_start index acc in
        let item =
          inline (pos (base + index) (base + close + width))
            (make ~inner ~inner_base:(base + index + width) ~close)
        in
        loop (close + width) (close + width) (item :: acc)
  and emit_single_delimited index text_start acc ~delimiter ~invalid_close ~make =
    let rec find_close i =
      match find_delimiter text i delimiter with
      | None -> None
      | Some close when invalid_close close -> find_close (close + 1)
      | Some close -> Some close
    in
    match find_close (index + 1) with
    | None -> loop (index + 1) text_start acc
    | Some close ->
        let inner = String.sub text (index + 1) (close - index - 1) in
        let acc = emit_text text_start index acc in
        let item =
          inline (pos (base + index) (base + close + 1))
            (make ~inner ~inner_base:(base + index + 1))
        in
        loop (close + 1) (close + 1) (item :: acc)
  and loop index text_start acc =
    if index >= len then List.rev (emit_text text_start len acc)
    else
      match text.[index] with
      | '!' when index + 2 < len && starts_with_at text (index + 1) "[[" -> (
          (* Obsidian wikilinks are closed by the first literal ]]. Escaped
             closers inside aliases are not part of Indago's current syntax. *)
          match find_from text (index + 3) "]]" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let body = String.sub text (index + 3) (close - index - 3) in
              let acc = emit_text text_start index acc in
              loop (close + 2) (close + 2)
                (parse_wikilink_node ~bang:true ~base:(base + index) body :: acc))
      | '!' when index + 1 < len && text.[index + 1] = '[' -> (
          match find_closing_label text (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close when close + 1 < len && text.[close + 1] = '(' -> (
              match find_closing_destination text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some dest_close ->
                  let alt_text = String.sub text (index + 2) (close - index - 2) in
                  let destination, title =
                    String.sub text (close + 2) (dest_close - close - 2)
                    |> parse_link_target
                  in
                  let destination = strip_angle_destination destination in
                  let acc = emit_text text_start index acc in
                  let alt = parse_inlines ~references ~base:(base + index + 2) alt_text in
                  let item =
                    inline (pos (base + index) (base + dest_close + 1))
                      (Ast.Image { alt; destination; title })
                  in
                  loop (dest_close + 1) (dest_close + 1) (item :: acc))
          | Some _ -> loop (index + 1) text_start acc)
      | '[' when index + 1 < len && text.[index + 1] = '[' -> (
          match find_from text (index + 2) "]]" with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let body = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              loop (close + 2) (close + 2)
                (parse_wikilink_node ~bang:false ~base:(base + index) body :: acc))
      | '[' when index + 2 < len && text.[index + 1] = '^' -> (
          match String.index_from_opt text (index + 2) ']' with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let label = String.sub text (index + 2) (close - index - 2) in
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Footnote_ref label) in
              loop (close + 1) (close + 1) (item :: acc))
      | '[' when (
          match find_closing_label text index with
          | Some close when close > index + 3 ->
              let inner = String.sub text (index + 1) (close - index - 1) in
              find_from inner 0 "::" <> None
          | _ -> false) -> (
          match find_closing_label text index with
          | Some close ->
              let inner = String.sub text (index + 1) (close - index - 1) in
              (match find_from inner 0 "::" with
              | Some sep -> (
                  match dataview_key (String.sub inner 0 sep) with
                  | None -> loop (index + 1) text_start acc
                  | Some key ->
                      let raw_value =
                        String.sub inner (sep + 2) (String.length inner - sep - 2)
                      in
                      let value_text = String.trim raw_value in
                      let leading =
                        String.length raw_value - String.length (String.trim raw_value)
                      in
                      let acc = emit_text text_start index acc in
                      let item =
                        inline (pos (base + index) (base + close + 1))
                          (Dataview_field
                             {
                               key;
                               value =
                                 parse_inlines ~references
                                   ~base:(base + index + 1 + sep + 2 + leading)
                                   value_text;
                             })
                      in
                      loop (close + 1) (close + 1) (item :: acc))
              | None -> loop (index + 1) text_start acc)
          | None -> loop (index + 1) text_start acc)
      | '[' -> (
          match find_closing_label text index with
          | None -> loop (index + 1) text_start acc
          | Some close when close + 1 < len && text.[close + 1] = '(' -> (
              match find_closing_destination text (close + 1) with
              | None -> loop (index + 1) text_start acc
              | Some dest_close ->
                  let label_text = String.sub text (index + 1) (close - index - 1) in
                  let destination, title =
                    String.sub text (close + 2) (dest_close - close - 2)
                    |> parse_link_target
                  in
                  let destination = strip_angle_destination destination in
                  let acc = emit_text text_start index acc in
                  let label = parse_inlines ~references ~base:(base + index + 1) label_text in
                  let item =
                    inline (pos (base + index) (base + dest_close + 1))
                      (Markdown_link { label; destination; title })
                  in
                  loop (dest_close + 1) (dest_close + 1) (item :: acc))
          | Some close when close + 1 < len && text.[close + 1] = '[' -> (
              match String.index_from_opt text (close + 2) ']' with
              | None -> loop (index + 1) text_start acc
              | Some ref_close -> (
                  let label_text = String.sub text (index + 1) (close - index - 1) in
                  let reference_text =
                    String.sub text (close + 2) (ref_close - close - 2)
                  in
                  let reference_label =
                    if reference_text = "" then label_text else reference_text
                  in
                  match lookup_reference references reference_label with
                  | None -> loop (index + 1) text_start acc
                  | Some (destination, title) ->
                      let acc = emit_text text_start index acc in
                      let label =
                        parse_inlines ~references ~base:(base + index + 1) label_text
                      in
                      let item =
                        inline (pos (base + index) (base + ref_close + 1))
                          (Markdown_link { label; destination; title })
                      in
                      loop (ref_close + 1) (ref_close + 1) (item :: acc)))
          | Some _ -> loop (index + 1) text_start acc)
      | '<' -> (
          match String.index_from_opt text (index + 1) '>' with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let contents = String.sub text (index + 1) (close - index - 1) in
              let acc = emit_text text_start index acc in
              let value =
                if is_autolink contents then Ast.Autolink contents
                else Ast.Html_inline (String.sub text index (close - index + 1))
              in
              let item = inline (pos (base + index) (base + close + 1)) value in
              loop (close + 1) (close + 1) (item :: acc))
      | '\n' ->
          let hard = index >= 2 && text.[index - 1] = ' ' && text.[index - 2] = ' ' in
          let acc =
            if hard then emit_text text_start (index - 2) acc
            else emit_text text_start index acc
          in
          let item =
            inline (pos (base + if hard then index - 2 else index) (base + index + 1))
              (if hard then Ast.Hard_break else Ast.Soft_break)
          in
          loop (index + 1) (index + 1) (item :: acc)
      | '\\' when index + 1 < len && text.[index + 1] = '\n' ->
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + index + 2)) Ast.Hard_break in
          loop (index + 2) (index + 2) (item :: acc)
      | '`' -> (
          match find_code_span_close text index with
          | None -> loop (index + 1) text_start acc
          | Some (close, width) ->
              let contents =
                String.sub text (index + width) (close - index - width)
                |> normalize_code_span
              in
              let acc = emit_text text_start index acc in
              let item =
                inline (pos (base + index) (base + close + width))
                  (Code_span contents)
              in
              loop (close + width) (close + width) (item :: acc))
      | '*' when index + 2 < len && text.[index + 1] = '*' && text.[index + 2] = '*' -> (
          emit_delimited index text_start acc ~width:3 ~delimiter:"***"
            ~make:(fun ~inner ~inner_base ~close ->
              Strong
                [
                  inline (pos (base + index + 2) (base + close + 1))
                    (Emphasis (parse_inlines ~references ~base:inner_base inner));
                ]))
      | '*' when index + 1 < len && text.[index + 1] = '*' -> (
          emit_delimited index text_start acc ~width:2 ~delimiter:"**"
            ~make:(fun ~inner ~inner_base ~close:_ ->
              Strong (parse_inlines ~references ~base:inner_base inner)))
      | '*' -> (
          emit_single_delimited index text_start acc ~delimiter:"*"
            ~invalid_close:(fun close ->
              (close > 0 && text.[close - 1] = '*')
              || (close + 1 < len && text.[close + 1] = '*'))
            ~make:(fun ~inner ~inner_base ->
              Emphasis (parse_inlines ~references ~base:inner_base inner)))
      | '_' when index + 2 < len && text.[index + 1] = '_' && text.[index + 2] = '_' -> (
          if intraword_underscore text index 3 then loop (index + 1) text_start acc
          else
            emit_delimited index text_start acc ~width:3 ~delimiter:"___"
              ~make:(fun ~inner ~inner_base ~close ->
                Strong
                  [
                    inline (pos (base + index + 2) (base + close + 1))
                      (Emphasis (parse_inlines ~references ~base:inner_base inner));
                  ]))
      | '_' when index + 1 < len && text.[index + 1] = '_' -> (
          if intraword_underscore text index 2 then loop (index + 1) text_start acc
          else
            emit_delimited index text_start acc ~width:2 ~delimiter:"__"
              ~make:(fun ~inner ~inner_base ~close:_ ->
                Strong (parse_inlines ~references ~base:inner_base inner)))
      | '_' -> (
          if intraword_underscore text index 1 then loop (index + 1) text_start acc
          else
            emit_single_delimited index text_start acc ~delimiter:"_"
              ~invalid_close:(fun close ->
                (close > 0 && text.[close - 1] = '_')
                || (close + 1 < len && text.[close + 1] = '_')
                || intraword_underscore text close 1)
              ~make:(fun ~inner ~inner_base ->
                Emphasis (parse_inlines ~references ~base:inner_base inner)))
      | '=' when index + 1 < len && text.[index + 1] = '=' -> (
          emit_delimited index text_start acc ~width:2 ~delimiter:"=="
            ~make:(fun ~inner ~inner_base ~close:_ ->
              Highlight (parse_inlines ~references ~base:inner_base inner)))
      | '$' when valid_math_open text index -> (
          match find_math_close text (index + 1) with
          | None -> loop (index + 1) text_start acc
          | Some close ->
              let contents = String.sub text (index + 1) (close - index - 1) in
              let acc = emit_text text_start index acc in
              let item = inline (pos (base + index) (base + close + 1)) (Math_span contents) in
              loop (close + 1) (close + 1) (item :: acc))
      | '^' when index + 1 < len && is_tag_char text.[index + 1] ->
          let rec finish i = if i < len && is_tag_char text.[i] then finish (i + 1) else i in
          let stop = finish (index + 1) in
          let ident = String.sub text (index + 1) (stop - index - 1) in
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + stop)) (Block_id ident) in
          loop stop stop (item :: acc)
      | '#' when index + 1 < len && is_tag_char text.[index + 1]
                 && (index = 0 || not (is_word_char text.[index - 1])) ->
          let rec finish i = if i < len && is_tag_char text.[i] then finish (i + 1) else i in
          let stop = finish (index + 1) in
          let tag = String.sub text (index + 1) (stop - index - 1) in
          let acc = emit_text text_start index acc in
          let item = inline (pos (base + index) (base + stop)) (Tag tag) in
          loop stop stop (item :: acc)
      | ':' when index + 1 < len && text.[index + 1] = ':' ->
          let key = String.sub text text_start (index - text_start) |> dataview_key in
          (match key with
          | Some key ->
            let raw_value = String.sub text (index + 2) (len - index - 2) in
            let value_text = String.trim raw_value in
            let leading = String.length raw_value - String.length (String.trim raw_value) in
            let item =
              inline (pos (base + text_start) (base + len))
                (Dataview_field
                   { key; value = parse_inlines ~references ~base:(base + index + 2 + leading) value_text })
            in
            List.rev (item :: acc)
          | None -> loop (index + 1) text_start acc)
      | _ -> loop (index + 1) text_start acc
  in
  loop 0 0 []

let rec extract_trailing_block_id inlines =
  let rec right_trim text =
    let rec loop index =
      if index < 0 then ""
      else
        match text.[index] with
        | ' ' | '\t' | '\r' | '\n' -> loop (index - 1)
        | _ -> String.sub text 0 (index + 1)
    in
    loop (String.length text - 1)
  in
  let rec drop_reversed_trailing_space = function
    | ({ Ast.value = Text text; _ } : Ast.inline) :: rest when String.trim text = "" ->
        drop_reversed_trailing_space rest
    | rest -> rest
  in
  let trim_reversed_trailing_space = function
    | ({ Ast.value = Text text; position } : Ast.inline) :: rest ->
        let trimmed = right_trim text in
        if trimmed = "" then rest
        else if String.length trimmed < String.length text then
          let position =
            pos (Position.start_offset position)
              (Position.start_offset position + String.length trimmed)
          in
          { Ast.position; value = Text trimmed } :: rest
        else ({ Ast.value = Text text; position } : Ast.inline) :: rest
    | rest -> rest
  in
  let trim_container position rest make children =
    match extract_trailing_block_id children with
    | children, Some id ->
        let item = { Ast.position; value = make children } in
        (List.rev (item :: rest), Some id)
    | _, None -> (inlines, None)
  in
  match List.rev inlines |> drop_reversed_trailing_space with
  | ({ Ast.value = Block_id id; _ } : Ast.inline) :: rest ->
      (List.rev (trim_reversed_trailing_space rest), Some id)
  | ({ Ast.value = Dataview_field field; position } : Ast.inline) :: rest -> (
      match extract_trailing_block_id field.value with
      | value, Some id ->
          let item = { Ast.position; value = Dataview_field { field with value } } in
          (List.rev (item :: rest), Some id)
      | _, None -> (inlines, None))
  | ({ Ast.value = Emphasis children; position } : Ast.inline) :: rest ->
      trim_container position rest (fun children -> Ast.Emphasis children) children
  | ({ Ast.value = Strong children; position } : Ast.inline) :: rest ->
      trim_container position rest (fun children -> Ast.Strong children) children
  | ({ Ast.value = Highlight children; position } : Ast.inline) :: rest ->
      trim_container position rest (fun children -> Ast.Highlight children) children
  | ({ Ast.value = Markdown_link link; position } : Ast.inline) :: rest ->
      trim_container position rest
        (fun label -> Ast.Markdown_link { link with label })
        link.label
  | ({ Ast.value = Image image; position } : Ast.inline) :: rest ->
      trim_container position rest
        (fun alt -> Ast.Image { image with alt })
        image.alt
  | ({ Ast.value = Wikilink ({ alias = Some alias; _ } as link); position } : Ast.inline)
    :: rest ->
      trim_container position rest
        (fun alias -> Ast.Wikilink { link with alias = Some alias })
        alias
  | ({ Ast.value = Embed ({ alias = Some alias; _ } as link); position } : Ast.inline)
    :: rest ->
      trim_container position rest
        (fun alias -> Ast.Embed { link with alias = Some alias })
        alias
  | _ -> (inlines, None)

let parse ?references ~base text = parse_inlines ?references ~base text
```

## File: lib/indago/parser_inline.mli
```
val parse :
  ?references:Ast.reference_definition list ->
  base:int ->
  string ->
  Ast.inline list

val extract_trailing_block_id :
  Ast.inline list -> Ast.inline list * string option
```

## File: lib/indago/parser_line.ml
```
type t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

let text_without_newline text =
  let len = String.length text in
  if len > 0 && text.[len - 1] = '\n' then
    let len = if len > 1 && text.[len - 2] = '\r' then len - 2 else len - 1 in
    String.sub text 0 len
  else text

let split source =
  let len = String.length source in
  let rec loop offset acc =
    if offset >= len then List.rev acc
    else
      let next =
        match String.index_from_opt source offset '\n' with
        | None -> len
        | Some index -> index + 1
      in
      let text = String.sub source offset (next - offset) in
      loop next ({ text; start_offset = offset; end_offset = next } :: acc)
  in
  if len = 0 then [] else loop 0 []

let is_blank line = String.trim (text_without_newline line.text) = ""
```

## File: lib/indago/parser_line.mli
```
type t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

val text_without_newline : string -> string
val split : string -> t list
val is_blank : t -> bool
```

## File: lib/indago/parser_reference.ml
```
type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

let normalize_label label = label |> String.trim |> Unicode_string.lowercase

let lookup definitions label =
  let label = normalize_label label in
  definitions
  |> List.find_map (fun (definition : Ast.reference_definition) ->
         if String.equal (normalize_label definition.label) label then
           Some (definition.destination, definition.title)
         else None)

let unquote_title text =
  let text = String.trim text in
  let len = String.length text in
  if len >= 2 then
    match (text.[0], text.[len - 1]) with
    | '"', '"' | '\'', '\'' -> Some (String.sub text 1 (len - 2))
    | '(', ')' -> Some (String.sub text 1 (len - 2))
    | _ -> None
  else None

let parse_target text =
  let text = String.trim text in
  let len = String.length text in
  let title_start =
    if len >= 2 then
      match text.[len - 1] with
      | '"' -> String.rindex_from_opt text (len - 2) '"'
      | '\'' -> String.rindex_from_opt text (len - 2) '\''
      | ')' -> String.rindex_from_opt text (len - 2) '('
      | _ -> None
    else None
  in
  match title_start with
  | Some index when index > 0 && text.[index - 1] = ' ' ->
      let destination = String.sub text 0 (index - 1) |> String.trim in
      let title = String.sub text index (len - index) in
      (destination, unquote_title title)
  | _ -> (text, None)

let strip_angle_destination destination =
  let len = String.length destination in
  if len >= 2 && destination.[0] = '<' && destination.[len - 1] = '>' then
    String.sub destination 1 (len - 2)
  else destination

let definition line =
  let text = Parser_line.text_without_newline line.text in
  if String.length text >= 4 && text.[0] = '[' && text.[1] <> '^' then
    match String.index_opt text ']' with
    | Some close when close + 1 < String.length text && text.[close + 1] = ':' ->
        let label = String.sub text 1 (close - 1) |> String.trim in
        let rest =
          String.sub text (close + 2) (String.length text - close - 2)
          |> String.trim
        in
        if label = "" || rest = "" then None
        else
          let destination, title = parse_target rest in
          Some
            {
              Ast.position =
                Position.unsafe_make ~start_offset:line.start_offset
                  ~end_offset:line.end_offset;
              label;
              destination = strip_angle_destination destination;
              title;
            }
    | _ -> None
  else None

let collect lines = List.filter_map definition lines
```

## File: lib/indago/parser_reference.mli
```
type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

val lookup : Ast.reference_definition list -> string -> (string * string option) option
val parse_target : string -> string * string option
val strip_angle_destination : string -> string
val definition : line -> Ast.reference_definition option
val collect : line list -> Ast.reference_definition list
```

## File: lib/indago/parser.mli
```
val parse : string -> (Document.t, Parse_error.t) result
```

## File: lib/indago/position.ml
```
type t = { start_offset : int; end_offset : int }

let make ~start_offset ~end_offset =
  if start_offset < 0 then Error "start offset must be non-negative"
  else if end_offset < start_offset then
    Error "end offset must be greater than or equal to start offset"
  else Ok { start_offset; end_offset }

let unsafe_make ~start_offset ~end_offset =
  match make ~start_offset ~end_offset with
  | Ok position -> position
  | Error message -> invalid_arg ("Position.unsafe_make: " ^ message)

let start_offset t = t.start_offset
let end_offset t = t.end_offset
let length t = t.end_offset - t.start_offset

let merge left right =
  {
    start_offset = min left.start_offset right.start_offset;
    end_offset = max left.end_offset right.end_offset;
  }
```

## File: lib/indago/slug.ml
```
let ascii_words text =
  let buffer = Buffer.create (String.length text) in
  let add_dash () =
    if Buffer.length buffer > 0 then
      let last = Buffer.nth buffer (Buffer.length buffer - 1) in
      if last <> '-' then Buffer.add_char buffer '-'
  in
  String.iter
    (function
      | 'A' .. 'Z' as ch -> Buffer.add_char buffer (Char.lowercase_ascii ch)
      | 'a' .. 'z' | '0' .. '9' as ch -> Buffer.add_char buffer ch
      | ch when Char.code ch >= 0x80 -> Buffer.add_char buffer ch
      | _ -> add_dash ())
    text;
  let text = Buffer.contents buffer in
  let len = String.length text in
  if len > 0 && text.[len - 1] = '-' then String.sub text 0 (len - 1)
  else text

let filename text =
  match ascii_words text with
  | "" -> "note"
  | slug -> slug

let heading text = ascii_words text
```

## File: lib/indago/slug.mli
```
val filename : string -> string
val heading : string -> string
```

## File: lib/indago/string_util.ml
```
let contains_substring ~needle text =
  let needle_len = String.length needle in
  let text_len = String.length text in
  let rec loop index =
    if index + needle_len > text_len then false
    else if String.sub text index needle_len = needle then true
    else loop (index + 1)
  in
  needle_len = 0 || loop 0
```

## File: lib/indago/string_util.mli
```
val contains_substring : needle:string -> string -> bool
```

## File: lib/indago/unicode_string.ml
```
let lowercase text =
  let buffer = Buffer.create (String.length text) in
  Uutf.String.fold_utf_8
    (fun () _ -> function
      | `Uchar uchar -> (
          match Uucp.Case.Map.to_lower uchar with
          | `Self -> Uutf.Buffer.add_utf_8 buffer uchar
          | `Uchars uchars ->
              List.iter (Uutf.Buffer.add_utf_8 buffer) uchars)
      | `Malformed bytes -> Buffer.add_string buffer bytes)
    () text;
  Buffer.contents buffer
```

## File: lib/indago/unicode_string.mli
```
val lowercase : string -> string
```

## File: lib/indago/ast.ml
```
type positioned = { position : Position.t }

type yaml =
  | Yaml_null
  | Yaml_bool of bool
  | Yaml_number of string
  | Yaml_date of string
  | Yaml_string of string
  | Yaml_list of yaml list
  | Yaml_object of (string * yaml) list

type frontmatter = {
  position : Position.t;
  raw : string;
  fields : (string * yaml) list;
}

type reference_definition = {
  position : Position.t;
  label : string;
  destination : string;
  title : string option;
}

type wikilink = {
  target : string;
  heading : string option;
  block : string option;
  alias : inline list option;
}

and inline = {
  position : Position.t;
  value : inline_value;
}

and inline_value =
  | Text of string
  | Emphasis of inline list
  | Strong of inline list
  | Code_span of string
  | Markdown_link of { label : inline list; destination : string; title : string option }
  | Image of { alt : inline list; destination : string; title : string option }
  | Autolink of string
  | Html_inline of string
  | Soft_break
  | Hard_break
  | Wikilink of wikilink
  | Embed of wikilink
  | Tag of string
  | Block_id of string
  | Dataview_field of { key : string; value : inline list }
  | Math_span of string
  | Highlight of inline list
  | Footnote_ref of string

type code_kind = Generic | Mermaid | Math | Excalidraw

type list_item = {
  position : Position.t;
  marker : string;
  checked : bool option;
  block_id : string option;
  content : inline list;
  children : list_item list;
  blocks : block list;
}

and block = {
  position : Position.t;
  block_id : string option;
  value : block_value;
}

and block_value =
  | Heading of { level : int; content : inline list }
  | Paragraph of inline list
  | Thematic_break
  | Code_block of { fence : string; info : string option; contents : string; kind : code_kind }
  | Indented_code_block of string
  | Math_block of string
  | Block_quote of block list
  | Html_block of string
  | Callout of { kind : string; title : inline list; contents : block list }
  | List of list_item list
  | Footnote_def of { label : string; content : inline list }

type document = {
  position : Position.t;
  frontmatter : frontmatter option;
  body_start : int;
  references : reference_definition list;
  blocks : block list;
}

let rec equal_list equal left right =
  match (left, right) with
  | [], [] -> true
  | left :: left_rest, right :: right_rest ->
      equal left right && equal_list equal left_rest right_rest
  | _ -> false

let equal_pair equal_value (left_key, left_value) (right_key, right_value) =
  String.equal left_key right_key && equal_value left_value right_value

let rec equal_yaml left right =
  match (left, right) with
  | Yaml_null, Yaml_null -> true
  | Yaml_bool left, Yaml_bool right -> Bool.equal left right
  | Yaml_number left, Yaml_number right -> String.equal left right
  | Yaml_date left, Yaml_date right -> String.equal left right
  | Yaml_string left, Yaml_string right -> String.equal left right
  | Yaml_list left, Yaml_list right -> equal_list equal_yaml left right
  | Yaml_object left, Yaml_object right -> equal_list (equal_pair equal_yaml) left right
  | _ -> false

let equal_frontmatter left right =
  String.equal left.raw right.raw
  && equal_list (equal_pair equal_yaml) left.fields right.fields

let equal_option equal left right =
  match (left, right) with
  | None, None -> true
  | Some left, Some right -> equal left right
  | _ -> false

let equal_reference_definition left right =
  String.equal left.label right.label
  && String.equal left.destination right.destination
  && equal_option String.equal left.title right.title

let rec equal_wikilink left right =
  String.equal left.target right.target
  && equal_option String.equal left.heading right.heading
  && equal_option String.equal left.block right.block
  && equal_option (equal_list equal_inline) left.alias right.alias

and equal_inline (left : inline) (right : inline) =
  equal_inline_value left.value right.value

and equal_inline_value (left : inline_value) (right : inline_value) =
  match (left, right) with
  | Text left, Text right -> String.equal left right
  | Emphasis left, Emphasis right -> equal_list equal_inline left right
  | Strong left, Strong right -> equal_list equal_inline left right
  | Code_span left, Code_span right -> String.equal left right
  | Markdown_link left, Markdown_link right ->
      equal_list equal_inline left.label right.label
      && String.equal left.destination right.destination
      && equal_option String.equal left.title right.title
  | Image left, Image right ->
      equal_list equal_inline left.alt right.alt
      && String.equal left.destination right.destination
      && equal_option String.equal left.title right.title
  | Autolink left, Autolink right -> String.equal left right
  | Html_inline left, Html_inline right -> String.equal left right
  | Soft_break, Soft_break | Hard_break, Hard_break -> true
  | Wikilink left, Wikilink right -> equal_wikilink left right
  | Embed left, Embed right -> equal_wikilink left right
  | Tag left, Tag right -> String.equal left right
  | Block_id left, Block_id right -> String.equal left right
  | Dataview_field left, Dataview_field right ->
      String.equal left.key right.key && equal_list equal_inline left.value right.value
  | Math_span left, Math_span right -> String.equal left right
  | Highlight left, Highlight right -> equal_list equal_inline left right
  | Footnote_ref left, Footnote_ref right -> String.equal left right
  | _ -> false

let equal_code_kind left right =
  match (left, right) with
  | Generic, Generic | Mermaid, Mermaid | Math, Math | Excalidraw, Excalidraw -> true
  | _ -> false

let rec equal_list_item left right =
  String.equal left.marker right.marker
  && equal_option Bool.equal left.checked right.checked
  && equal_option String.equal left.block_id right.block_id
  && equal_list equal_inline left.content right.content
  && equal_list equal_list_item left.children right.children
  && equal_list equal_block left.blocks right.blocks

and equal_block (left : block) (right : block) =
  equal_option String.equal left.block_id right.block_id
  && equal_block_value left.value right.value

and equal_block_value (left : block_value) (right : block_value) =
  match (left, right) with
  | Heading left, Heading right ->
      Int.equal left.level right.level && equal_list equal_inline left.content right.content
  | Paragraph left, Paragraph right -> equal_list equal_inline left right
  | Thematic_break, Thematic_break -> true
  | Code_block left, Code_block right ->
      String.equal left.fence right.fence
      && equal_option String.equal left.info right.info
      && String.equal left.contents right.contents
      && equal_code_kind left.kind right.kind
  | Indented_code_block left, Indented_code_block right -> String.equal left right
  | Math_block left, Math_block right -> String.equal left right
  | Block_quote left, Block_quote right -> equal_list equal_block left right
  | Html_block left, Html_block right -> String.equal left right
  | Callout left, Callout right ->
      String.equal left.kind right.kind
      && equal_list equal_inline left.title right.title
      && equal_list equal_block left.contents right.contents
  | List left, List right -> equal_list equal_list_item left right
  | Footnote_def left, Footnote_def right ->
      String.equal left.label right.label && equal_list equal_inline left.content right.content
  | _ -> false

let equal_document left right =
  equal_option equal_frontmatter left.frontmatter right.frontmatter
  && Int.equal left.body_start right.body_start
  && equal_list equal_reference_definition left.references right.references
  && equal_list equal_block left.blocks right.blocks
```

## File: lib/indago/ast.mli
```
type positioned = { position : Position.t }

type yaml =
  | Yaml_null
  | Yaml_bool of bool
  | Yaml_number of string
  | Yaml_date of string
  | Yaml_string of string
  | Yaml_list of yaml list
  | Yaml_object of (string * yaml) list

type frontmatter = {
  position : Position.t;
  raw : string;
  fields : (string * yaml) list;
}

type reference_definition = {
  position : Position.t;
  label : string;
  destination : string;
  title : string option;
}

type wikilink = {
  target : string;
  heading : string option;
  block : string option;
  alias : inline list option;
}

and inline = {
  position : Position.t;
  value : inline_value;
}

and inline_value =
  | Text of string
  | Emphasis of inline list
  | Strong of inline list
  | Code_span of string
  | Markdown_link of { label : inline list; destination : string; title : string option }
  | Image of { alt : inline list; destination : string; title : string option }
  | Autolink of string
  | Html_inline of string
  | Soft_break
  | Hard_break
  | Wikilink of wikilink
  | Embed of wikilink
  | Tag of string
  | Block_id of string
  | Dataview_field of { key : string; value : inline list }
  | Math_span of string
  | Highlight of inline list
  | Footnote_ref of string

type code_kind = Generic | Mermaid | Math | Excalidraw

type list_item = {
  position : Position.t;
  marker : string;
  checked : bool option;
  block_id : string option;
  content : inline list;
  children : list_item list;
  blocks : block list;
}

and block = {
  position : Position.t;
  block_id : string option;
  value : block_value;
}

and block_value =
  | Heading of { level : int; content : inline list }
  | Paragraph of inline list
  | Thematic_break
  | Code_block of { fence : string; info : string option; contents : string; kind : code_kind }
  | Indented_code_block of string
  | Math_block of string
  | Block_quote of block list
  | Html_block of string
  | Callout of { kind : string; title : inline list; contents : block list }
  | List of list_item list
  | Footnote_def of { label : string; content : inline list }

type document = {
  position : Position.t;
  frontmatter : frontmatter option;
  body_start : int;
  references : reference_definition list;
  blocks : block list;
}

val equal_yaml : yaml -> yaml -> bool
val equal_frontmatter : frontmatter -> frontmatter -> bool
val equal_inline : inline -> inline -> bool
val equal_block : block -> block -> bool
val equal_document : document -> document -> bool
```

## File: lib/indago/cypher.mli
```
type error =
  | Mutating_keyword of string
  | Missing_return
  | Empty_return_item
  | Unsupported_return of string
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val validate_read_only : string -> (unit, error) result
val return_columns : string -> (string list, error) result

val query :
  Db.Connection.t ->
  cypher:string ->
  params:Db.Param.t list ->
  (Db.Row.t list, error) result
```

## File: lib/indago/document.ml
```
type t = Ast.document = {
  position : Position.t;
  frontmatter : Ast.frontmatter option;
  body_start : int;
  references : Ast.reference_definition list;
  blocks : Ast.block list;
}

let position t = t.position
let frontmatter t = t.frontmatter
let body_start t = t.body_start
let references t = t.references
let blocks t = t.blocks
```

## File: lib/indago/document.mli
```
type t = Ast.document = {
  position : Position.t;
  frontmatter : Ast.frontmatter option;
  body_start : int;
  references : Ast.reference_definition list;
  blocks : Ast.block list;
}

val position : t -> Position.t
val frontmatter : t -> Ast.frontmatter option
val body_start : t -> int
val references : t -> Ast.reference_definition list
val blocks : t -> Ast.block list
```

## File: lib/indago/embedding_config.ml
```
type t = {
  provider : string;
  model : string;
  dimensions : int;
  document_input_type : string;
  query_input_type : string;
  payload_version : int;
  hash : string;
}

let canonical_without_hash config =
  String.concat "\n"
    [
      "provider=" ^ config.provider;
      "model=" ^ config.model;
      "dimensions=" ^ string_of_int config.dimensions;
      "document_input_type=" ^ config.document_input_type;
      "query_input_type=" ^ config.query_input_type;
      "payload_version=" ^ string_of_int config.payload_version;
    ]

let hash config =
  canonical_without_hash config |> Digest.string |> Digest.to_hex

let of_config (config : Config.t) =
  let base =
    {
      provider = config.embedding_provider;
      model = config.embedding_model;
      dimensions = config.embedding_dimensions;
      document_input_type = "search_document";
      query_input_type = "search_query";
      payload_version = 1;
      hash = "";
    }
  in
  { base with hash = hash base }

let openrouter ~model ~dimensions =
  of_config
    {
      Config.default with
      embedding_model = model;
      embedding_dimensions = dimensions;
    }

let canonical config =
  canonical_without_hash config ^ "\nhash=" ^ config.hash
```

## File: lib/indago/embedding_config.mli
```
type t = {
  provider : string;
  model : string;
  dimensions : int;
  document_input_type : string;
  query_input_type : string;
  payload_version : int;
  hash : string;
}

val of_config : Config.t -> t
val openrouter : model:string -> dimensions:int -> t
val canonical : t -> string
```

## File: lib/indago/health.ml
```
type severity = Info | Warning | Error
type status = Pass | Fail | Unknown

type check = {
  id : string;
  severity : severity;
  status : status;
  message : string;
  remediation : string option;
}

let make ?remediation ~id ~severity ~status ~message () =
  { id; severity; status; message; remediation }

let severity_to_string = function
  | Info -> "info"
  | Warning -> "warning"
  | Error -> "error"

let status_to_string = function
  | Pass -> "pass"
  | Fail -> "fail"
  | Unknown -> "unknown"

let check_to_json check =
  let fields =
    [
      ("id", Output.Json.String check.id);
      ("severity", String (severity_to_string check.severity));
      ("status", String (status_to_string check.status));
      ("message", String check.message);
    ]
  in
  let fields =
    match check.remediation with
    | None -> fields
    | Some remediation -> fields @ [ ("remediation", String remediation) ]
  in
  Output.Json.Object fields

let checks_to_json checks = Output.Json.List (List.map check_to_json checks)

let int_query_result conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(int "count") ())
  |> Result.map (function [ value ] -> Some (Int64.to_int value) | _ -> None)

let section_embedding_coverage conn (config : Embedding_config.t) =
  Db.Connection.query conn
    (Db.Query.raw
       ~cypher:"MATCH (s:Section) RETURN s.embedding_config_hash"
       ~decode:Db.Decode.(value "s.embedding_config_hash")
       ())
  |> Result.map (fun hashes ->
         let valid =
           hashes
           |> List.filter (function
                | Db.Value.String hash -> String.equal hash config.hash
                | _ -> false)
           |> List.length
         in
         (List.length hashes, valid))
```

## File: lib/indago/indexer_note_writer.ml
```
type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Duplicate_note_id of {
      id : string;
      existing_relative : string;
      new_relative : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

type note = {
  id : string;
  title : string;
  relative_path : string;
  filename : string;
  content_hash : string;
  mtime_ms : int64;
  aliases : string list;
  created : string option;
  frontmatter : string;
  inline_fields : string;
}

type t = {
  note : note;
  source : string;
  sections : Indexer_sections.indexed_section list;
  block_ids : (string * Position.t) list;
  inline_tags : string list;
  frontmatter_tags : string list;
  ghost_ids : string list;
  promotion_ghost_ids : string list;
  link_targets : string list;
  embed_targets : string list;
  links_with_target : (Ast.wikilink * string) list;
  embeds_with_target : (Ast.wikilink * string) list;
}

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let exec operation ?params conn statement =
  Db.Connection.exec ?params conn statement |> db operation

let substring source start stop = String.sub source start (max 0 (stop - start))

let uniq strings =
  List.fold_left
    (fun acc value -> if List.exists (String.equal value) acc then acc else value :: acc)
    [] strings
  |> List.rev

let timestamp_of_mtime_ms = Indexer_freshness.timestamp_of_mtime_ms

let to_ladybug_error = function
  | Db_error { operation; cause } ->
      Eta_ladybug.Invalid_value
        (Format.asprintf "%s: %a" operation Eta_ladybug.pp_error cause)
  | Duplicate_note_id { id; existing_relative; new_relative } ->
      Eta_ladybug.Invalid_value
        (Printf.sprintf
           "duplicate note id %S: already used by %S, cannot index %S; fix frontmatter id or delete/recreate the vault"
           id existing_relative new_relative)
  | Duplicate_block_id { note_id; block_id } ->
      Eta_ladybug.Invalid_value
        (Printf.sprintf
           "duplicate block id %S in note %S; make block ids unique before indexing"
           block_id note_id)

let existing_note_relative conn id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "id" id ]
      ~cypher:"MATCH (n:Note {id: $id}) RETURN n.relative_path"
      ~decode:Db.Decode.(string "n.relative_path")
      ()
  in
  Db.Connection.query conn query |> db "check duplicate Note id"

let create_note conn note ~state =
  match existing_note_relative conn note.id with
  | Error _ as error -> error
  | Ok (existing :: _) when existing <> "" && not (String.equal existing note.relative_path) ->
      Error
        (Duplicate_note_id
           { id = note.id; existing_relative = existing; new_relative = note.relative_path })
  | Ok _ ->
      let alias_params, alias_set =
        match note.aliases with
        | [] -> ([], "n.aliases = NULL")
        | aliases ->
            ( [ Db.Param.list "aliases" (List.map (fun a -> Db.Value.String a) aliases) ],
              "n.aliases = $aliases" )
      in
      exec "create Note"
        ~params:
          ([
            Db.Param.string "id" note.id;
            Db.Param.string "title" note.title;
            Db.Param.string "relative_path" note.relative_path;
            Db.Param.string "filename" note.filename;
            Db.Param.string "zk_id" note.id;
            Db.Param.string "content_hash" note.content_hash;
            Db.Param.int "mtime_ms" note.mtime_ms;
            Db.Param.string "modified" (timestamp_of_mtime_ms note.mtime_ms);
            Db.Param.string "state" state;
          ]
          @ alias_params)
        conn
        ("MERGE (n:Note {id: $id}) SET n.title = $title, n.relative_path = $relative_path, n.filename = $filename, n.zk_id = $zk_id, n.content_hash = $content_hash, n.mtime_ms = $mtime_ms, n.modified = CAST($modified, \"TIMESTAMP\"), "
        ^ alias_set ^ ", n.state = $state")

let update_note_created conn note =
  match note.created with
  | None ->
      exec "clear Note created"
        ~params:[ Db.Param.string "id" note.id ]
        conn "MATCH (n:Note {id: $id}) SET n.created = NULL"
  | Some created ->
      exec "set Note created"
        ~params:[ Db.Param.string "id" note.id; Db.Param.string "created" created ]
        conn
        "MATCH (n:Note {id: $id}) SET n.created = CAST($created, \"TIMESTAMP\")"

let update_note_json conn note =
  (* LadybugDB has no JSON Param variant, so frontmatter and inline_fields are
     serialised once with Output.Json and CAST at this Cypher boundary. *)
  exec "set Note JSON"
    ~params:
      [
        Db.Param.string "id" note.id;
        Db.Param.string "frontmatter" note.frontmatter;
        Db.Param.string "inline_fields" note.inline_fields;
      ]
    conn
    "MATCH (n:Note {id: $id}) SET n.frontmatter = CAST($frontmatter, \"JSON\"), n.inline_fields = CAST($inline_fields, \"JSON\")"

let create_sections conn ~note_id sections =
  let rows =
    List.map (fun s ->
      [
        ("id", Db.Value.String s.Indexer_sections.section_id);
        ("note_id", Db.Value.String note_id);
        ("level", Db.Value.Int (Int64.of_int s.level));
        ("heading", Db.Value.String s.heading);
        ("heading_id", Db.Value.String s.heading_id);
        ("byte_start", Db.Value.Int (Int64.of_int s.byte_start));
        ("byte_end", Db.Value.Int (Int64.of_int s.byte_end));
        ("content_hash", Db.Value.String (Digest.string s.text |> Digest.to_hex));
        ("text", Db.Value.String s.text);
      ])
      sections
  in
  exec "bulk create Section"
    ~params:[ Db.Param.rows "rows" rows ]
    conn
    "UNWIND $rows AS r MERGE (s:Section {id: r.id}) SET s.note_id = r.note_id, s.level = r.level, s.heading = r.heading, s.heading_id = r.heading_id, s.byte_start = r.byte_start, s.byte_end = r.byte_end, s.content_hash = r.content_hash, s.text = r.text"

let create_has_sections conn ~note_id sections =
  List.fold_left
    (fun result s ->
      Result.bind result (fun () ->
          exec "create HasSection"
            ~params:
              [
                Db.Param.string "note_id" note_id;
                Db.Param.string "section_id" s.Indexer_sections.section_id;
              ]
            conn
            "MATCH (n:Note {id: $note_id}), (s:Section {id: $section_id}) MERGE (n)-[:HasSection]->(s)"))
    (Ok ()) sections

let create_parent_sections conn sections =
  List.fold_left
    (fun result s ->
      Result.bind result (fun () ->
          match s.Indexer_sections.parent_id with
          | None -> Ok ()
          | Some parent_id ->
              exec "create ParentSection"
                ~params:
                  [
                    Db.Param.string "child_id" s.section_id;
                    Db.Param.string "parent_id" parent_id;
                  ]
                conn
                "MATCH (child:Section {id: $child_id}), (parent:Section {id: $parent_id}) MERGE (child)-[:ParentSection]->(parent)"))
    (Ok ()) sections

let create_blocks conn ~note_id ~source block_ids =
  let seen = Hashtbl.create (List.length block_ids) in
  match
    List.find_opt
      (fun (block_id, _) ->
        if Hashtbl.mem seen block_id then true
        else (
          Hashtbl.add seen block_id ();
          false))
      block_ids
  with
  | Some (block_id, _) -> Error (Duplicate_block_id { note_id; block_id })
  | None ->
      let rows =
        List.map (fun (block_id, position) ->
          let id = note_id ^ "^" ^ block_id in
          let byte_start = Position.start_offset position in
          let byte_end = Position.end_offset position in
          [
            ("id", Db.Value.String id);
            ("note_id", Db.Value.String note_id);
            ("block_id", Db.Value.String block_id);
            ("byte_start", Db.Value.Int (Int64.of_int byte_start));
            ("byte_end", Db.Value.Int (Int64.of_int byte_end));
            ("text", Db.Value.String (substring source byte_start byte_end));
          ])
          block_ids
      in
      if rows = [] then Ok ()
      else
        exec "bulk create Block"
          ~params:[ Db.Param.rows "rows" rows ]
          conn
          "UNWIND $rows AS r MERGE (b:Block {id: r.id}) SET b.note_id = r.note_id, b.block_id = r.block_id, b.byte_start = r.byte_start, b.byte_end = r.byte_end, b.text = r.text"

let create_has_blocks conn ~note_id block_ids =
  List.fold_left
    (fun result (block_id, _) ->
      Result.bind result (fun () ->
          exec "create HasBlock"
            ~params:
              [
                Db.Param.string "note_id" note_id;
                Db.Param.string "block_id" (note_id ^ "^" ^ block_id);
              ]
            conn
            "MATCH (n:Note {id: $note_id}), (b:Block {id: $block_id}) MERGE (n)-[:HasBlock]->(b)"))
    (Ok ()) block_ids

let tag_parent tag =
  match List.rev (String.split_on_char '/' tag) with
  | [] | [ _ ] -> None
  | _ :: parent_parts -> Some (String.concat "/" (List.rev parent_parts))

let tag_ancestors tag =
  let parts = String.split_on_char '/' tag in
  let rec loop prefix acc = function
    | [] | [ _ ] -> List.rev acc
    | part :: rest ->
        let name =
          match prefix with
          | "" -> part
          | prefix -> prefix ^ "/" ^ part
        in
        loop name (name :: acc) rest
  in
  loop "" [] parts

let create_tags conn ~note_id ~source tags =
  List.fold_left
    (fun result tag ->
      Result.bind result (fun () ->
          let ancestors = tag_ancestors tag in
          let merge_ancestors =
            List.fold_left
              (fun result ancestor ->
                Result.bind result (fun () ->
                    let parent = tag_parent ancestor in
                    let parent_params, parent_cypher =
                      match parent with
                      | None -> ([], "SET t.parent = NULL")
                      | Some parent ->
                          ( [ Db.Param.string "parent" parent ],
                            "MERGE (:Tag {name: $parent}) SET t.parent = $parent" )
                    in
                    exec "merge parent Tag"
                      ~params:(Db.Param.string "name" ancestor :: parent_params)
                      conn ("MERGE (t:Tag {name: $name}) " ^ parent_cypher)))
              (Ok ()) ancestors
          in
          Result.bind merge_ancestors (fun () ->
          let parent = tag_parent tag in
          let parent_params, parent_cypher =
            match parent with
            | None -> ([], "SET t.parent = NULL")
            | Some parent ->
                ( [ Db.Param.string "parent" parent ],
                  "MERGE (:Tag {name: $parent}) SET t.parent = $parent" )
          in
          exec "merge Tag"
            ~params:
              ([
                 Db.Param.string "name" tag;
                 Db.Param.string "note_id" note_id;
                 Db.Param.string "source" source;
               ]
              @ parent_params)
            conn
            ("MERGE (t:Tag {name: $name}) "
            ^ parent_cypher
            ^ " WITH t MATCH (n:Note {id: $note_id}) MERGE (n)-[:Tagged {source: $source}]->(t)"))))
    (Ok ()) tags

let first_section_id conn ~target_note ~heading =
  let query =
    Db.Query.raw
      ~params:
        [
          Db.Param.string "target_note" target_note;
          Db.Param.string "heading" heading;
        ]
      ~cypher:
        "MATCH (s:Section {note_id: $target_note}) WHERE lower(s.heading) = lower($heading) RETURN s.id ORDER BY s.byte_start LIMIT 1"
      ~decode:Db.Decode.(string "s.id")
      ()
  in
  Db.Connection.query conn query |> db "resolve Section target"
  |> Result.map (function [ id ] -> Some id | [] -> None | _ -> None)

let create_section_link conn ~note_id ~target_note link =
  match link.Ast.heading with
  | None -> Ok ()
  | Some heading -> (
      match first_section_id conn ~target_note ~heading with
      | Error _ as error -> error
      | Ok None -> Ok ()
      | Ok (Some section_id) ->
          exec "create LinksToSection"
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "section_id" section_id;
              ]
            conn
            "MATCH (n:Note {id: $source}), (s:Section {id: $section_id}) MERGE (n)-[:LinksToSection]->(s)")

let create_section_and_block_links conn ~note_id pairs =
  List.fold_left
    (fun result (link, target_note) ->
      Result.bind result (fun () ->
          let block_result =
            match link.Ast.block with
            | None -> Ok ()
            | Some block_id ->
                exec "create LinksToBlock"
                  ~params:
                    [
                      Db.Param.string "source" note_id;
                      Db.Param.string "target_note" target_note;
                      Db.Param.string "block_id" block_id;
                    ]
                  conn
                  "MATCH (n:Note {id: $source}), (b:Block {note_id: $target_note, block_id: $block_id}) MERGE (n)-[:LinksToBlock]->(b)"
          in
          Result.bind block_result (fun () ->
              create_section_link conn ~note_id ~target_note link)))
    (Ok ()) pairs

let create_ghost_notes conn targets =
  let rows = List.map (fun target -> [ ("id", Db.Value.String target) ]) targets in
  if rows = [] then Ok ()
  else
    exec "bulk create ghost Notes"
      ~params:[ Db.Param.rows "rows" rows ]
      conn
      "UNWIND $rows AS r MERGE (n:Note {id: r.id}) SET n.title = r.id, n.relative_path = '', n.filename = '', n.content_hash = '', n.state = 'unresolved'"

let create_planned_note_stubs conn candidates =
  candidates
  |> List.map (fun (candidate : Indexer_link_resolver.note_candidate) -> candidate.Indexer_link_resolver.id)
  |> uniq
  |> create_ghost_notes conn

let create_links conn ~note_id ~label target_ids =
  List.fold_left
    (fun result target ->
      Result.bind result (fun () ->
          exec ("create " ^ label)
            ~params:
              [
                Db.Param.string "source" note_id;
                Db.Param.string "target" target;
              ]
            conn
            ("MATCH (n:Note {id: $source}), (t:Note {id: $target}) MERGE (n)-[:"
            ^ label ^ "]->(t)")))
    (Ok ()) target_ids

let promote_ghost_notes conn ~note_id ghost_ids =
  let ghost_ids =
    ghost_ids
    |> List.filter (fun id -> id <> "" && not (String.equal id note_id))
    |> uniq
  in
  if ghost_ids = [] then Ok ()
  else
    let params =
      [
        Db.Param.string "note_id" note_id;
        Db.Param.list "ghost_ids"
          (List.map (fun id -> Db.Value.String id) ghost_ids);
      ]
    in
    let ( let* ) = Result.bind in
    let* () =
      exec "promote ghost LinksTo"
        ~params conn
        "MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:LinksTo]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[:LinksTo]->(target) DELETE r"
    in
    let* () =
      exec "promote ghost Embeds"
        ~params conn
        "MATCH (target:Note {id: $note_id}) MATCH (source:Note)-[r:Embeds]->(ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) MERGE (source)-[:Embeds]->(target) DELETE r"
    in
    exec "delete promoted ghost Notes"
      ~params conn
      "MATCH (ghost:Note {state: 'unresolved'}) WHERE list_contains($ghost_ids, ghost.id) DETACH DELETE ghost"

let cleanup_note conn ~note_id =
  let statements =
    [
      ("cleanup Note Tagged", "MATCH (n:Note {id: $note_id})-[r:Tagged]->(:Tag) DELETE r");
      ("cleanup Note LinksTo", "MATCH (n:Note {id: $note_id})-[r:LinksTo]->(:Note) DELETE r");
      ("cleanup Note Embeds", "MATCH (n:Note {id: $note_id})-[r:Embeds]->(:Note) DELETE r");
      ("cleanup Note LinksToSection", "MATCH (n:Note {id: $note_id})-[r:LinksToSection]->(:Section) DELETE r");
      ("cleanup Note LinksToBlock", "MATCH (n:Note {id: $note_id})-[r:LinksToBlock]->(:Block) DELETE r");
      ("cleanup Note HasSection", "MATCH (n:Note {id: $note_id})-[r:HasSection]->(:Section) DELETE r");
      ("cleanup Note HasBlock", "MATCH (n:Note {id: $note_id})-[r:HasBlock]->(:Block) DELETE r");
      ("cleanup Section ParentSection outgoing", "MATCH (s:Section {note_id: $note_id})-[r:ParentSection]->(:Section) DELETE r");
      ("cleanup Section ParentSection incoming", "MATCH (:Section)-[r:ParentSection]->(s:Section {note_id: $note_id}) DELETE r");
      ("cleanup Section LinksToSection incoming", "MATCH (:Note)-[r:LinksToSection]->(s:Section {note_id: $note_id}) DELETE r");
      ("cleanup Sections", "MATCH (s:Section {note_id: $note_id}) DELETE s");
      ("cleanup Block LinksToBlock incoming", "MATCH (:Note)-[r:LinksToBlock]->(b:Block {note_id: $note_id}) DELETE r");
      ("cleanup Blocks", "MATCH (b:Block {note_id: $note_id}) DELETE b");
    ]
  in
  List.fold_left
    (fun result (operation, statement) ->
      match result with
      | Error _ as error -> error
      | Ok () ->
          exec operation
            ~params:[ Db.Param.string "note_id" note_id ]
            conn statement)
    (Ok ()) statements

let delete_indexed_notes_for_relative_except conn ~relative ~note_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "relative" relative; Db.Param.string "note_id" note_id ]
      ~cypher:
        "MATCH (n:Note {relative_path: $relative, state: 'indexed'}) WHERE n.id <> $note_id RETURN n.id"
      ~decode:Db.Decode.(string "n.id")
      ()
  in
  match Db.Connection.query conn query |> db "read stale Note ids for relative path" with
  | Error _ as error -> error
  | Ok ids ->
      List.fold_left
        (fun result id ->
          Result.bind result (fun () ->
              let ( let* ) = Result.bind in
              let* () = cleanup_note conn ~note_id:id in
              exec "delete stale Note for relative path"
                ~params:[ Db.Param.string "note_id" id ]
                conn "MATCH (n:Note {id: $note_id}) DELETE n"))
        (Ok ()) ids

let delete_indexed_note conn ~note_id =
  let ( let* ) = Result.bind in
  let* () = cleanup_note conn ~note_id in
  exec "delete stale Note"
    ~params:[ Db.Param.string "note_id" note_id ]
    conn "MATCH (n:Note {id: $note_id}) DELETE n"

let indexed_note_paths conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (n:Note {state: 'indexed'}) RETURN n.id, n.relative_path"
      ~decode:Db.Decode.(tuple2 (string "n.id") (string "n.relative_path"))
      ()
  in
  Db.Connection.query conn query |> db "read indexed Note paths"

let cleanup_deleted_files conn current_relatives =
  let current = Hashtbl.create (List.length current_relatives) in
  List.iter (fun relative -> Hashtbl.replace current relative ()) current_relatives;
  match indexed_note_paths conn with
  | Error _ as error -> error
  | Ok rows ->
      List.fold_left
        (fun result (id, relative) ->
          Result.bind result (fun deleted ->
              if relative <> "" && not (Hashtbl.mem current relative) then
                delete_indexed_note conn ~note_id:id |> Result.map (fun () -> true)
              else Ok deleted))
        (Ok false) rows

let persist conn input =
  Db.Connection.transaction conn (fun conn ->
      let result =
        let ( let* ) = Result.bind in
        let note = input.note in
        let* () =
          delete_indexed_notes_for_relative_except conn
            ~relative:note.relative_path ~note_id:note.id
        in
        let* () = cleanup_note conn ~note_id:note.id in
        let* () = create_note conn note ~state:"indexed" in
        let* () =
          promote_ghost_notes conn ~note_id:note.id input.promotion_ghost_ids
        in
        let* () = update_note_created conn note in
        let* () = update_note_json conn note in
        let* () = create_sections conn ~note_id:note.id input.sections in
        let* () = create_has_sections conn ~note_id:note.id input.sections in
        let* () = create_parent_sections conn input.sections in
        let* () = create_blocks conn ~note_id:note.id ~source:input.source input.block_ids in
        let* () = create_has_blocks conn ~note_id:note.id input.block_ids in
        let* () = create_tags conn ~note_id:note.id ~source:"inline" (uniq input.inline_tags) in
        let* () =
          create_tags conn ~note_id:note.id ~source:"frontmatter"
            (uniq input.frontmatter_tags)
        in
        let* () = create_ghost_notes conn input.ghost_ids in
        let* () = create_links conn ~note_id:note.id ~label:"LinksTo" input.link_targets in
        let* () = create_links conn ~note_id:note.id ~label:"Embeds" input.embed_targets in
        let* () = create_section_and_block_links conn ~note_id:note.id input.links_with_target in
        let* () = create_section_and_block_links conn ~note_id:note.id input.embeds_with_target in
        Ok ()
      in
      Result.map_error to_ladybug_error result)
  |> db "index file transaction"
```

## File: lib/indago/json_view.ml
```
module Json = Output.Json
open Json

let position position =
  Json.Object
    [
      ("start", Json.Int (Position.start_offset position));
      ("end", Int (Position.end_offset position));
    ]

let string_option = function
  | None -> Json.Null
  | Some value -> String value

let bool_option = function
  | None -> Json.Null
  | Some value -> Bool value

let rec yaml = function
  | Ast.Yaml_null -> Json.Null
  | Yaml_bool value -> Bool value
  | Yaml_number value -> number value
  | Yaml_date value -> String value
  | Yaml_string value -> String value
  | Yaml_list values -> List (List.map yaml values)
  | Yaml_object fields -> Object (List.map (fun (key, value) -> (key, yaml value)) fields)

and number value =
  if String.contains value '.' then
    match float_of_string_opt value with
    | Some number -> Json.Float number
    | None -> invalid_arg ("invalid YAML number in AST: " ^ value)
  else
    match int_of_string_opt value with
    | Some number -> Int number
    | None -> invalid_arg ("invalid YAML number in AST: " ^ value)

let of_frontmatter (frontmatter : Ast.frontmatter) =
  Json.Object
    [
      ("position", position frontmatter.position);
      ("raw", String frontmatter.raw);
      ("fields", Object (List.map (fun (key, value) -> (key, yaml value)) frontmatter.fields));
    ]

let reference (reference : Ast.reference_definition) =
  Json.Object
    [
      ("position", position reference.position);
      ("label", String reference.label);
      ("destination", String reference.destination);
      ("title", string_option reference.title);
    ]

let rec wikilink link =
  Json.Object
    [
      ("target", String link.Ast.target);
      ("heading", string_option link.heading);
      ("block", string_option link.block);
      ( "alias",
        match link.alias with
        | None -> Null
        | Some alias -> List (List.map of_inline alias) );
    ]

and of_inline (inline : Ast.inline) =
  let fields =
    match inline.value with
    | Text text -> [ ("kind", Json.String "text"); ("text", String text) ]
    | Emphasis children ->
        [ ("kind", String "emphasis"); ("children", List (List.map of_inline children)) ]
    | Strong children ->
        [ ("kind", String "strong"); ("children", List (List.map of_inline children)) ]
    | Code_span contents -> [ ("kind", String "code_span"); ("contents", String contents) ]
    | Markdown_link { label; destination; title } ->
        [
          ("kind", String "markdown_link");
          ("label", List (List.map of_inline label));
          ("destination", String destination);
          ("title", string_option title);
        ]
    | Image { alt; destination; title } ->
        [
          ("kind", String "image");
          ("alt", List (List.map of_inline alt));
          ("destination", String destination);
          ("title", string_option title);
        ]
    | Autolink url -> [ ("kind", String "autolink"); ("url", String url) ]
    | Html_inline html -> [ ("kind", String "html_inline"); ("html", String html) ]
    | Soft_break -> [ ("kind", String "soft_break") ]
    | Hard_break -> [ ("kind", String "hard_break") ]
    | Wikilink link -> [ ("kind", String "wikilink"); ("link", wikilink link) ]
    | Embed link -> [ ("kind", String "embed"); ("link", wikilink link) ]
    | Tag tag -> [ ("kind", String "tag"); ("tag", String tag) ]
    | Block_id block_id -> [ ("kind", String "block_id"); ("block_id", String block_id) ]
    | Dataview_field { key; value } ->
        [
          ("kind", String "dataview_field");
          ("key", String key);
          ("value", List (List.map of_inline value));
        ]
    | Math_span contents -> [ ("kind", String "math_span"); ("contents", String contents) ]
    | Highlight children ->
        [ ("kind", String "highlight"); ("children", List (List.map of_inline children)) ]
    | Footnote_ref label -> [ ("kind", String "footnote_ref"); ("label", String label) ]
  in
  Object (("position", position inline.position) :: fields)

let code_kind = function
  | Ast.Generic -> "generic"
  | Mermaid -> "mermaid"
  | Math -> "math"
  | Excalidraw -> "excalidraw"

let rec list_item (item : Ast.list_item) =
  Json.Object
    [
      ("position", position item.position);
      ("marker", String item.marker);
      ("checked", bool_option item.checked);
      ("block_id", string_option item.block_id);
      ("content", List (List.map of_inline item.content));
      ("children", List (List.map list_item item.children));
      ("blocks", List (List.map of_block item.blocks));
    ]

and of_block (block : Ast.block) =
  let fields =
    match block.value with
    | Heading { level; content } ->
        [
          ("kind", Json.String "heading");
          ("level", Int level);
          ("content", List (List.map of_inline content));
        ]
    | Paragraph content ->
        [ ("kind", String "paragraph"); ("content", List (List.map of_inline content)) ]
    | Thematic_break -> [ ("kind", String "thematic_break") ]
    | Code_block { fence; info; contents; kind } ->
        [
          ("kind", String "code_fence");
          ("fence", String fence);
          ("info", string_option info);
          ("contents", String contents);
          ("code_kind", String (code_kind kind));
        ]
    | Indented_code_block contents ->
        [ ("kind", String "indented_code"); ("contents", String contents) ]
    | Math_block contents -> [ ("kind", String "math_block"); ("contents", String contents) ]
    | Block_quote contents ->
        [
          ("kind", String "blockquote");
          ("contents", Json.List (List.map of_block contents));
        ]
    | Html_block html -> [ ("kind", String "html_block"); ("html", String html) ]
    | Callout { kind; title; contents } ->
        [
          ("kind", String "callout");
          ("callout_kind", String kind);
          ("title", List (List.map of_inline title));
          ("contents", Json.List (List.map of_block contents));
        ]
    | List items -> [ ("kind", String "list"); ("items", Json.List (List.map list_item items)) ]
    | Footnote_def { label; content } ->
        [
          ("kind", String "footnote_def");
          ("label", String label);
          ("content", List (List.map of_inline content));
        ]
  in
  Object
    ([
       ("position", position block.position);
       ("block_id", string_option block.block_id);
     ]
    @ fields)

let of_document (document : Document.t) =
  Json.Object
    [
      ("position", position document.position);
      ("body_start", Int document.body_start);
      ( "frontmatter",
        match document.frontmatter with None -> Null | Some frontmatter -> of_frontmatter frontmatter
      );
      ("references", List (List.map reference document.references));
      ("blocks", List (List.map of_block document.blocks));
      ("diagnostics", List []);
    ]
```

## File: lib/indago/json_view.mli
```
val of_document : Document.t -> Output.Json.t
val yaml : Ast.yaml -> Output.Json.t
val of_frontmatter : Ast.frontmatter -> Output.Json.t
val of_block : Ast.block -> Output.Json.t
val of_inline : Ast.inline -> Output.Json.t
```

## File: lib/indago/output.mli
```
module Json : sig
  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | String of string
    | List of t list
    | Object of (string * t) list

  val to_string : ?pretty:bool -> t -> string
  val parse : string -> (t, string) result
end

module Tty : sig
  val stdout_is_tty : unit -> bool
end

module Mode : sig
  type t = Pretty | Compact

  val resolve : json:bool option -> pretty:bool option -> unit -> t
end

module Stderr : sig
  val warn : string -> unit
  val error : string -> unit
end

module Exit : sig
  type t = Ok | Usage_error | Internal_error

  val code : t -> int
  val exit_with : t -> 'a
end
```

## File: lib/indago/position.mli
```
(** Byte ranges in the original UTF-8 source. *)

type t = private { start_offset : int; end_offset : int }

val unsafe_make : start_offset:int -> end_offset:int -> t
val start_offset : t -> int
val end_offset : t -> int
val length : t -> int
val merge : t -> t -> t
```

## File: lib/indago/query_embed.mli
```
type error = Embedding_error of string

val pp_error : Format.formatter -> error -> unit

val embed :
  http:Eta_http.Client.t ->
  api_key:Eta_ai.api_key ->
  ?routing:Eta_ai_openrouter.routing ->
  Config.t ->
  string ->
  (float array, error) Eta.Effect.t
```

## File: lib/indago/schema.mli
```
type node_table = {
  name : string;
  columns : (string * string) list;
  primary_key : string option;
}

type rel_table = {
  name : string;
  from_table : string;
  to_table : string;
  properties : (string * string) list;
}

type index_def = {
  name : string;
  create_call : string;
}

val schema_version : int
val node_tables : embedding_dimensions:int -> node_table list
val rel_tables : rel_table list
val indexes : embedding_dimensions:int -> index_def list
val fts_index : index_def
val vector_index : index_def
val ddl : embedding_dimensions:int -> string list
```

## File: lib/indago/vault.mli
```
type t = {
  root : string;
  config : Config.t;
}

type selection =
  | Auto of string
  | Explicit of string
  | Global

type error =
  | Config_error of Config.error
  | No_local_vault_marker

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val global_root : unit -> string
val discover_root : cwd:string -> (string, error) result
val resolve : selection -> (t, error) result
val marker_dir : string -> string
val walk_files : t -> string list
```

## File: lib/indago/config.ml
```
type t = {
  vault_root : string option;
  note_folder : string;
  max_file_size_bytes : int;
  embedding_provider : string;
  embedding_model : string;
  embedding_dimensions : int;
  search_backlinks_cap : int;
}

type partial = {
  vault_root : string option;
  note_folder : string option;
  max_file_size_bytes : int option;
  embedding_provider : string option;
  embedding_model : string option;
  embedding_dimensions : int option;
  search_backlinks_cap : int option;
}

type error =
  | Parse_error of { source : string; line : int; column : int; message : string }
  | Type_error of { key : string; expected : string; actual : string }
  | Unknown_key of string
  | Unsupported_value of { key : string; expected : string; actual : string }
  | Invalid_value of { key : string; message : string }
  | Io_error of string

let pp_error ppf = function
  | Parse_error { source; line; column; message } ->
      Format.fprintf ppf "%s:%d:%d: %s" source line column message
  | Type_error { key; expected; actual } ->
      Format.fprintf ppf "config key %s must be %s, got %s" key expected actual
  | Unknown_key key -> Format.fprintf ppf "unknown config key: %s" key
  | Unsupported_value { key; expected; actual } ->
      Format.fprintf ppf "%s must be %s, got %S" key expected actual
  | Invalid_value { key; message } ->
      Format.fprintf ppf "%s %s" key message
  | Io_error message -> Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let default : t =
  {
    vault_root = None;
    note_folder = "";
    max_file_size_bytes = 10 * 1024 * 1024;
    embedding_provider = "openrouter";
    embedding_model = "qwen/qwen3-embedding-4b";
    embedding_dimensions = 2560;
    search_backlinks_cap = 5;
  }

let empty_partial =
  {
    vault_root = None;
    note_folder = None;
    max_file_size_bytes = None;
    embedding_provider = None;
    embedding_model = None;
    embedding_dimensions = None;
    search_backlinks_cap = None;
  }

let home () =
  match Sys.getenv_opt "HOME" with
  | Some value -> value
  | None -> "."

let xdg_config_home () =
  match Sys.getenv_opt "XDG_CONFIG_HOME" with
  | Some value when value <> "" -> value
  | _ -> Filename.concat (home ()) ".config"

let global_config_path () =
  Filename.concat (Filename.concat (xdg_config_home ()) "indago") "config.toml"

let global_template_dir () =
  Filename.concat (Filename.concat (xdg_config_home ()) "indago") "templates"

let parse_error source message location =
  Parse_error
    {
      source;
      line = location.Toml.Parser.line;
      column = location.column;
      message;
    }

let type_name = function
  | Toml.Types.TBool _ -> "bool"
  | TInt _ -> "int"
  | TFloat _ -> "float"
  | TString _ -> "string"
  | TDate _ -> "date"
  | TArray _ -> "array"
  | TTable _ -> "table"

let rec flatten_table prefix table =
  Toml.Types.Table.bindings table
  |> List.concat_map (fun (key, value) ->
         let name = Toml.Types.Table.Key.to_string key in
         let path = if prefix = "" then name else prefix ^ "." ^ name in
         match value with
         | Toml.Types.TTable table -> flatten_table path table
         | _ -> [ (path, value) ])

let expect_string path = function
  | Toml.Types.TString value -> Ok value
  | value ->
      Error (Type_error { key = path; expected = "a string"; actual = type_name value })

let expect_int path = function
  | Toml.Types.TInt value -> Ok value
  | value ->
      Error
        (Type_error { key = path; expected = "an integer"; actual = type_name value })

let set partial path value =
  match path with
  | "vault_root" ->
      expect_string path value
      |> Result.map (fun value -> { partial with vault_root = Some value })
  | "note.default_folder" | "note.folder" ->
      expect_string path value
      |> Result.map (fun value -> { partial with note_folder = Some value })
  | "files.max_file_size_bytes" | "file.max_size_bytes" ->
      expect_int path value
      |> Result.map (fun value -> { partial with max_file_size_bytes = Some value })
  | "embedding.provider" ->
      (match expect_string path value with
      | Error _ as error -> error
      | Ok ("openrouter" as value) ->
          Ok { partial with embedding_provider = Some value }
      | Ok value ->
          Error
            (Unsupported_value
               {
                 key = "embedding.provider";
                 expected = "\"openrouter\"";
                 actual = value;
               }))
  | "embedding.model" ->
      expect_string path value
      |> Result.map (fun value -> { partial with embedding_model = Some value })
  | "embedding.dimensions" ->
      expect_int path value
      |> Result.map (fun value ->
             { partial with embedding_dimensions = Some value })
  | "search.backlinks_cap" ->
      (match expect_int path value with
      | Error _ as error -> error
      | Ok value ->
          if value < 0 then
            Error
              (Invalid_value
                 {
                   key = "search.backlinks_cap";
                   message = "must be non-negative";
                 })
          else Ok { partial with search_backlinks_cap = Some value })
  | _ -> Error (Unknown_key path)

let parse ?(source = "<string>") contents =
  match Toml.Parser.from_string contents with
  | `Error (message, location) -> Error (parse_error source message location)
  | `Ok table ->
      flatten_table "" table
      |> List.fold_left
           (fun result (path, value) ->
             match result with
             | Error _ as error -> error
             | Ok partial -> set partial path value)
           (Ok empty_partial)

let exists path = Sys.file_exists path

let load_partial path =
  if not (exists path) then Ok empty_partial
  else
    try In_channel.with_open_bin path In_channel.input_all |> parse ~source:path
    with Sys_error message -> Error (Io_error message)

let load_file path =
  load_partial path
  |> Result.map (fun partial : t ->
         {
           vault_root = partial.vault_root;
           note_folder = Option.value partial.note_folder ~default:default.note_folder;
           max_file_size_bytes =
             Option.value partial.max_file_size_bytes
               ~default:default.max_file_size_bytes;
           embedding_provider =
             Option.value partial.embedding_provider
               ~default:default.embedding_provider;
           embedding_model =
             Option.value partial.embedding_model ~default:default.embedding_model;
           embedding_dimensions =
             Option.value partial.embedding_dimensions
               ~default:default.embedding_dimensions;
           search_backlinks_cap =
             Option.value partial.search_backlinks_cap
               ~default:default.search_backlinks_cap;
         })

let first_some override base =
  match override with Some _ -> override | None -> base

let merge_partial base override =
  {
    vault_root = first_some override.vault_root base.vault_root;
    note_folder = first_some override.note_folder base.note_folder;
    max_file_size_bytes =
      first_some override.max_file_size_bytes base.max_file_size_bytes;
    embedding_provider =
      first_some override.embedding_provider base.embedding_provider;
    embedding_model = first_some override.embedding_model base.embedding_model;
    embedding_dimensions =
      first_some override.embedding_dimensions base.embedding_dimensions;
    search_backlinks_cap =
      first_some override.search_backlinks_cap base.search_backlinks_cap;
  }

let apply_partial partial : t =
  {
    vault_root = partial.vault_root;
    note_folder = Option.value partial.note_folder ~default:default.note_folder;
    max_file_size_bytes =
      Option.value partial.max_file_size_bytes ~default:default.max_file_size_bytes;
    embedding_provider =
      Option.value partial.embedding_provider ~default:default.embedding_provider;
    embedding_model =
      Option.value partial.embedding_model ~default:default.embedding_model;
    embedding_dimensions =
      Option.value partial.embedding_dimensions
        ~default:default.embedding_dimensions;
    search_backlinks_cap =
      Option.value partial.search_backlinks_cap
        ~default:default.search_backlinks_cap;
  }

let load ~vault_root =
  let vault_config_path =
    Filename.concat (Filename.concat vault_root ".indago") "config.toml"
  in
  match (load_partial (global_config_path ()), load_partial vault_config_path) with
  | Error message, _ | _, Error message -> Error message
  | Ok global, Ok local -> Ok (merge_partial global local |> apply_partial)
```

## File: lib/indago/config.mli
```
type t = {
  vault_root : string option;
  note_folder : string;
  max_file_size_bytes : int;
  embedding_provider : string;
  embedding_model : string;
  embedding_dimensions : int;
  search_backlinks_cap : int;
}

val default : t

type error =
  | Parse_error of { source : string; line : int; column : int; message : string }
  | Type_error of { key : string; expected : string; actual : string }
  | Unknown_key of string
  | Unsupported_value of { key : string; expected : string; actual : string }
  | Invalid_value of { key : string; message : string }
  | Io_error of string

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

val global_config_path : unit -> string
val global_template_dir : unit -> string
val load_file : string -> (t, error) result
val load : vault_root:string -> (t, error) result
```

## File: lib/indago/dune
```
(library
 (name indago)
 (public_name indago)
(libraries unix eta eta_ai eta_ai_openrouter eta_http eta_ladybug toml uucp uutf yojson))
```

## File: lib/indago/emitter.ml
```
let rec emit_inlines inlines =
  inlines |> List.map emit_inline |> String.concat ""

and emit_inline (inline : Ast.inline) =
  match inline.Ast.value with
  | Text text -> text
  | Emphasis children -> "*" ^ emit_inlines children ^ "*"
  | Strong children -> "**" ^ emit_inlines children ^ "**"
  | Code_span contents ->
      let max_backticks =
        let rec loop index current best =
          if index >= String.length contents then max current best
          else if contents.[index] = '`' then loop (index + 1) (current + 1) best
          else loop (index + 1) 0 (max current best)
        in
        loop 0 0 0
      in
      let fence = String.make (max 1 (max_backticks + 1)) '`' in
      let needs_padding =
        String.length contents > 0
        && (contents.[0] = '`' || contents.[String.length contents - 1] = '`'
           || contents.[0] = ' '
           || contents.[String.length contents - 1] = ' ')
      in
      if needs_padding then fence ^ " " ^ contents ^ " " ^ fence
      else fence ^ contents ^ fence
  | Markdown_link { label; destination; title } ->
      let title =
        match title with
        | None -> ""
        | Some title -> " \"" ^ title ^ "\""
      in
      "[" ^ emit_inlines label ^ "](" ^ destination ^ title ^ ")"
  | Image { alt; destination; title } ->
      let title =
        match title with
        | None -> ""
        | Some title -> " \"" ^ title ^ "\""
      in
      "![" ^ emit_inlines alt ^ "](" ^ destination ^ title ^ ")"
  | Autolink link -> "<" ^ link ^ ">"
  | Html_inline html -> html
  | Soft_break -> "\n"
  | Hard_break -> "  \n"
  | Wikilink { target; heading; block; alias } ->
      let anchor =
        match (heading, block) with
        | Some heading, _ -> "#" ^ heading
        | None, Some block -> "#^" ^ block
        | None, None -> ""
      in
      let alias =
        match alias with
        | None -> ""
        | Some alias -> "|" ^ emit_inlines alias
      in
      "[[" ^ target ^ anchor ^ alias ^ "]]"
  | Embed { target; heading; block; alias } ->
      let anchor =
        match (heading, block) with
        | Some heading, _ -> "#" ^ heading
        | None, Some block -> "#^" ^ block
        | None, None -> ""
      in
      let alias =
        match alias with
        | None -> ""
        | Some alias -> "|" ^ emit_inlines alias
      in
      "![[" ^ target ^ anchor ^ alias ^ "]]"
  | Tag tag -> "#" ^ tag
  | Block_id id -> "^" ^ id
  | Dataview_field { key; value } -> key ^ ":: " ^ emit_inlines value
  | Math_span contents -> "$" ^ contents ^ "$"
  | Highlight children -> "==" ^ emit_inlines children ^ "=="
  | Footnote_ref label -> "[^" ^ label ^ "]"

let emit_code_kind = function
  | Ast.Mermaid -> Some "mermaid"
  | Math -> Some "math"
  | Excalidraw -> Some "excalidraw"
  | Generic -> None

let rec emit_block block =
  match block.Ast.value with
  | Heading { level; content } ->
      let hashes = String.make level '#' in
      if content = [] then hashes ^ "\n" else hashes ^ " " ^ emit_inlines content ^ "\n"
  | Paragraph inlines -> emit_inlines inlines ^ "\n"
  | Thematic_break -> "---\n"
  | Code_block { fence; info; contents; kind } ->
      let info =
        match info with
        | Some info -> info
        | None -> Option.value ~default:"" (emit_code_kind kind)
      in
      let contents =
        if contents = "" || contents.[String.length contents - 1] = '\n' then contents
        else contents ^ "\n"
      in
      fence ^ info ^ "\n" ^ contents ^ fence ^ "\n"
  | Indented_code_block contents ->
      contents |> String.split_on_char '\n'
      |> List.map (fun line -> if line = "" then "" else "    " ^ line)
      |> String.concat "\n"
      |> fun text -> text ^ "\n"
  | Math_block contents -> "$$\n" ^ contents ^ "$$\n"
  | Block_quote contents -> quote_text (emit_blocks contents)
  | Html_block contents -> contents ^ "\n"
  | Callout { kind; title; contents } ->
      let title = emit_inlines title in
      let first = "> [!" ^ kind ^ "]" ^ if title = "" then "" else " " ^ title in
      let body =
        match contents with
        | [] -> []
        | contents ->
            let lines = emit_blocks contents |> lines_without_final_blank in
            List.map (fun line -> "> " ^ line) lines
      in
      String.concat "\n" (first :: body) ^ "\n"
  | List items ->
      let rec emit_items indent items =
        items
        |> List.map (fun item ->
               let task =
                 match item.Ast.checked with
                 | None -> ""
                 | Some true -> "[x] "
                 | Some false -> "[ ] "
               in
               let block_id =
                 match item.block_id with
                 | None -> ""
                 | Some id -> " ^" ^ id
               in
               let line =
                 String.make indent ' ' ^ item.marker ^ " " ^ task
                 ^ emit_inlines item.content ^ block_id
               in
               let child_text =
                 match item.children with
                 | [] -> ""
                 | children -> "\n" ^ emit_items (indent + 2) children
               in
               let block_text =
                 match item.blocks with
                 | [] -> ""
                 | blocks ->
                     let block_indent = String.make (indent + 2) ' ' in
                     emit_blocks blocks
                     |> lines_without_final_blank
                     |> List.map (fun line -> block_indent ^ line)
                     |> String.concat "\n"
                     |> fun text -> "\n" ^ text
               in
               line ^ child_text ^ block_text)
        |> String.concat "\n"
      in
      emit_items 0 items ^ "\n"
  | Footnote_def { label; content } ->
      "[^" ^ label ^ "]: " ^ emit_inlines content ^ "\n"

and quote_text text =
  let lines = lines_without_final_blank text in
  lines |> List.map (fun line -> "> " ^ line) |> String.concat "\n" |> fun text -> text ^ "\n"

and lines_without_final_blank text =
  match String.split_on_char '\n' text |> List.rev with
  | "" :: rest -> List.rev rest
  | lines -> List.rev lines

and emit_blocks blocks =
  blocks |> List.map emit_block |> String.concat "\n"

let emit document =
  let frontmatter =
    match document.Document.frontmatter with
    | None -> ""
    | Some frontmatter -> "---\n" ^ frontmatter.raw ^ "---\n"
  in
  let references =
    document.references
    |> List.map (fun (definition : Ast.reference_definition) ->
           let title =
             match definition.title with
             | None -> ""
             | Some title -> " \"" ^ title ^ "\""
           in
           "[" ^ definition.label ^ "]: " ^ definition.destination ^ title ^ "\n")
    |> String.concat ""
  in
  frontmatter
  ^ (document.blocks
    |> List.map (fun block ->
           let text = emit_block block in
           match block.Ast.block_id with
           | None -> text
           | Some id ->
               let len = String.length text in
               if len > 0 && text.[len - 1] = '\n' then
                 String.sub text 0 (len - 1) ^ " ^" ^ id ^ "\n"
               else text ^ " ^" ^ id)
    |> String.concat "\n")
  ^ if references = "" then "" else "\n" ^ references
```

## File: lib/indago/graph_query.ml
```
type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Invalid_value message -> Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let pair_query conn operation cypher params =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~params
       ~decode:Db.Decode.(tuple2 (string "id") (string "edge_kind"))
       ())
  |> db operation

let concat_pair_queries conn params queries =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (operation, cypher) :: rest ->
        Result.bind (pair_query conn operation cypher params) (fun rows ->
            loop (List.rev_append rows acc) rest)
  in
  loop [] queries

let unique_pairs pairs =
  List.sort_uniq
    (fun (left_id, left_kind) (right_id, right_kind) ->
      match String.compare left_id right_id with
      | 0 -> String.compare left_kind right_kind
      | cmp -> cmp)
    pairs

let concat_id_queries conn queries =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (operation, cypher) :: rest ->
        Db.Connection.query conn
          (Db.Query.raw ~cypher ~decode:Db.Decode.(string "id") ())
        |> db operation
        |> fun result ->
        Result.bind result (fun ids -> loop (List.rev_append ids acc) rest)
  in
  loop [] queries

let links conn ~note_id =
  let params = [ Db.Param.string "note_id" note_id ] in
  let queries =
    [
      ( "read LinksTo edges",
        "MATCH (:Note {id: $note_id})-[:LinksTo]->(target:Note) RETURN target.id AS id, 'links_to' AS edge_kind" );
      ( "read Embeds edges",
        "MATCH (:Note {id: $note_id})-[:Embeds]->(target:Note) RETURN target.id AS id, 'embeds' AS edge_kind" );
      ( "read LinksToSection edges",
        "MATCH (:Note {id: $note_id})-[:LinksToSection]->(target:Section) RETURN target.note_id AS id, 'links_to_section' AS edge_kind" );
      ( "read LinksToBlock edges",
        "MATCH (:Note {id: $note_id})-[:LinksToBlock]->(target:Block) RETURN target.note_id AS id, 'links_to_block' AS edge_kind" );
    ]
  in
  concat_pair_queries conn params queries |> Result.map unique_pairs

let backlinks conn ~note_id =
  let params = [ Db.Param.string "note_id" note_id ] in
  let queries =
    [
      ( "read LinksTo backlinks",
        "MATCH (source:Note)-[:LinksTo]->(:Note {id: $note_id}) RETURN source.id AS id, 'links_to' AS edge_kind" );
      ( "read Embeds backlinks",
        "MATCH (source:Note)-[:Embeds]->(:Note {id: $note_id}) RETURN source.id AS id, 'embeds' AS edge_kind" );
      ( "read LinksToSection backlinks",
        "MATCH (source:Note)-[:LinksToSection]->(:Section {note_id: $note_id}) RETURN source.id AS id, 'links_to_section' AS edge_kind" );
      ( "read LinksToBlock backlinks",
        "MATCH (source:Note)-[:LinksToBlock]->(:Block {note_id: $note_id}) RETURN source.id AS id, 'links_to_block' AS edge_kind" );
    ]
  in
  concat_pair_queries conn params queries |> Result.map unique_pairs

let tagged conn ~tag =
  let cypher =
    "MATCH (n:Note)-[:Tagged]->(:Tag {name: $tag}) RETURN n.id AS id"
  in
  Db.Connection.query conn
    (Db.Query.raw ~cypher
       ~params:[ Db.Param.string "tag" tag ]
       ~decode:Db.Decode.(string "id")
       ())
  |> db "read tagged notes"

let note_ids conn =
  Db.Connection.query conn
    (Db.Query.raw
       ~cypher:"MATCH (n:Note) WHERE n.state = 'indexed' RETURN n.id AS id"
       ~decode:Db.Decode.(string "id") ())
  |> db "read Note ids"

let edge_note_ids conn =
  let queries =
    [
      ("read outgoing LinksTo note ids", "MATCH (n:Note)-[:LinksTo]->(:Note) RETURN n.id AS id");
      ("read incoming LinksTo note ids", "MATCH (:Note)-[:LinksTo]->(n:Note) RETURN n.id AS id");
      ("read outgoing Embeds note ids", "MATCH (n:Note)-[:Embeds]->(:Note) RETURN n.id AS id");
      ("read incoming Embeds note ids", "MATCH (:Note)-[:Embeds]->(n:Note) RETURN n.id AS id");
      ("read outgoing LinksToSection note ids", "MATCH (n:Note)-[:LinksToSection]->(:Section) RETURN n.id AS id");
      ("read incoming LinksToSection note ids", "MATCH (:Note)-[:LinksToSection]->(s:Section) RETURN s.note_id AS id");
      ("read outgoing LinksToBlock note ids", "MATCH (n:Note)-[:LinksToBlock]->(:Block) RETURN n.id AS id");
      ("read incoming LinksToBlock note ids", "MATCH (:Note)-[:LinksToBlock]->(b:Block) RETURN b.note_id AS id");
    ]
  in
  concat_id_queries conn queries

let orphans conn () =
  match (note_ids conn, edge_note_ids conn) with
  | Error _ as error, _ | _, (Error _ as error) -> error
  | Ok ids, Ok connected ->
      let connected_table = Hashtbl.create (List.length connected) in
      List.iter (fun id -> Hashtbl.replace connected_table id ()) connected;
      ids
      |> List.filter (fun id -> not (Hashtbl.mem connected_table id))
      |> List.sort String.compare
      |> Result.ok

let unique_sorted pairs =
  pairs |> List.sort_uniq (fun (left_id, _) (right_id, _) -> String.compare left_id right_id)

let neighbors conn note_id =
  match (links conn ~note_id, backlinks conn ~note_id) with
  | Ok outgoing, Ok incoming ->
      Ok
        (outgoing @ incoming
        |> List.map fst
        |> List.sort_uniq String.compare)
  | Error _ as error, _ | _, (Error _ as error) -> error

let neighborhood conn ~note_id ~depth =
  if depth < 0 then Error (Invalid_value "graph neighborhood depth must be non-negative")
  else
    let seen = Hashtbl.create 32 in
    let rec loop distance frontier acc =
      if distance > depth then Ok acc
      else
        let fresh =
          frontier
          |> List.filter (fun id ->
                 if Hashtbl.mem seen id then false
                 else (
                   Hashtbl.add seen id ();
                   true))
        in
        let acc = List.rev_append (List.rev_map (fun id -> (id, distance)) fresh) acc in
        if distance = depth then Ok acc
        else
          List.fold_left
            (fun result id ->
              match result with
              | Error _ as error -> error
              | Ok next -> neighbors conn id |> Result.map (fun ids -> List.rev_append ids next))
            (Ok []) fresh
          |> (function
          | Error _ as error -> error
          | Ok next -> loop (distance + 1) next acc)
    in
    loop 0 [ note_id ] [] |> Result.map (fun rows -> unique_sorted (List.rev rows))
```

## File: lib/indago/query_embed.ml
```
type error = Embedding_error of string

let pp_error ppf (Embedding_error message) = Format.pp_print_string ppf message

let vector_of_response (response : Eta_ai.embedding_response) =
  match response.embeddings with
  | [ embedding ] -> (
      match embedding.embedding with
      | Eta_ai.Embedding_float vector -> Ok (Array.of_list vector)
      | Embedding_base64 _ ->
          Error (Embedding_error "embedding provider returned base64 vector"))
  | [] -> Error (Embedding_error "embedding provider returned no vectors")
  | _ -> Error (Embedding_error "embedding provider returned multiple vectors")

let embed ~http ~api_key ?routing config query =
  let request =
    Embedding.request ~model:config.Config.embedding_model
      ~dimensions:config.embedding_dimensions
      ~input:(Eta_ai.Embedding_text query)
  in
  let input_type = (Embedding_config.of_config config).query_input_type in
  Eta_ai_openrouter.Embeddings.run_with_routing http ~api_key ?routing
    ~input_type request
  |> Eta.Effect.map_error (fun error ->
         Embedding_error (Embedding.error_to_string error))
  |> Eta.Effect.timeout_as (Eta.Duration.seconds 3)
       ~on_timeout:(Embedding_error "embedding provider timed out after 3 seconds")
  |> Eta.Effect.bind (fun response ->
         Eta.Effect.from_result (vector_of_response response))
```

## File: lib/indago/schema.ml
```
type node_table = {
  name : string;
  columns : (string * string) list;
  primary_key : string option;
}

type rel_table = {
  name : string;
  from_table : string;
  to_table : string;
  properties : (string * string) list;
}

type index_def = {
  name : string;
  create_call : string;
}

let schema_version = 4

let node_tables ~embedding_dimensions =
  [
    {
      name = "Note";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("title", "STRING");
          ("relative_path", "STRING");
          ("filename", "STRING");
          ("zk_id", "STRING");
          ("created", "TIMESTAMP");
          ("modified", "TIMESTAMP");
          ("mtime_ms", "INT64");
          ("content_hash", "STRING");
          ("state", "STRING");
          ("aliases", "STRING[]");
          ("frontmatter", "JSON");
          ("inline_fields", "JSON");
        ];
    };
    {
      name = "Section";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("note_id", "STRING");
          ("level", "INT8");
          ("heading", "STRING");
          ("heading_id", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("content_hash", "STRING");
          ("embedding", Printf.sprintf "FLOAT[%d]" embedding_dimensions);
          ("embedding_model_id", "STRING");
          ("embedding_config_hash", "STRING");
          ("text", "STRING");
        ];
    };
    {
      name = "Block";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("note_id", "STRING");
          ("block_id", "STRING");
          ("byte_start", "INT64");
          ("byte_end", "INT64");
          ("text", "STRING");
        ];
    };
    {
      name = "Tag";
      primary_key = Some "name";
      columns = [ ("name", "STRING"); ("parent", "STRING") ];
    };
    {
      name = "Meta";
      primary_key = Some "schema_version";
      columns =
        [
          ("schema_version", "INT64");
          ("embedding_provider", "STRING");
          ("embedding_model", "STRING");
          ("embedding_dimensions", "INT64");
          ("embedding_document_input_type", "STRING");
          ("embedding_query_input_type", "STRING");
          ("embedding_payload_version", "INT64");
          ("embedding_config_hash", "STRING");
        ];
    };
    {
      name = "EmbeddingCache";
      primary_key = Some "id";
      columns =
        [
          ("id", "STRING");
          ("content_hash", "STRING");
          ("embedding_config_hash", "STRING");
          ("embedding", "STRING");
        ];
    };
  ]

let rel_tables =
  [
    { name = "LinksTo"; from_table = "Note"; to_table = "Note"; properties = [] };
    { name = "Embeds"; from_table = "Note"; to_table = "Note"; properties = [] };
    {
      name = "LinksToSection";
      from_table = "Note";
      to_table = "Section";
      properties = [];
    };
    {
      name = "LinksToBlock";
      from_table = "Note";
      to_table = "Block";
      properties = [];
    };
    {
      name = "Tagged";
      from_table = "Note";
      to_table = "Tag";
      properties = [ ("source", "STRING") ];
    };
    {
      name = "HasSection";
      from_table = "Note";
      to_table = "Section";
      properties = [];
    };
    { name = "HasBlock"; from_table = "Note"; to_table = "Block"; properties = [] };
    {
      name = "ParentSection";
      from_table = "Section";
      to_table = "Section";
      properties = [];
    };
  ]

let column_ddl primary_key (name, kind) =
  match primary_key with
  | Some key when String.equal key name -> name ^ " " ^ kind ^ " PRIMARY KEY"
  | _ -> name ^ " " ^ kind

let node_ddl table =
  let columns = List.map (column_ddl table.primary_key) table.columns in
  "CREATE NODE TABLE " ^ table.name ^ "(" ^ String.concat ", " columns ^ ")"

let rel_ddl table =
  let properties =
    table.properties |> List.map (fun (name, kind) -> name ^ " " ^ kind)
  in
  "CREATE REL TABLE " ^ table.name ^ "(FROM " ^ table.from_table ^ " TO "
  ^ table.to_table
  ^ (match properties with [] -> "" | properties -> ", " ^ String.concat ", " properties)
  ^ ")"

let fts_index =
  {
    name = "fts_section_text";
    create_call = "CALL CREATE_FTS_INDEX('Section', 'fts_section_text', ['text'])";
  }

let vector_index =
  {
    name = "hnsw_section_embedding";
    create_call =
      "CALL CREATE_VECTOR_INDEX('Section', 'hnsw_section_embedding', 'embedding')";
  }

let indexes ~embedding_dimensions:_ = [ fts_index ]

let ddl ~embedding_dimensions =
  List.map node_ddl (node_tables ~embedding_dimensions)
  @ List.map rel_ddl rel_tables
  @ List.map (fun index -> index.create_call) (indexes ~embedding_dimensions)
```

## File: lib/indago/vault.ml
```
type t = {
  root : string;
  config : Config.t;
}

type selection =
  | Auto of string
  | Explicit of string
  | Global

type error =
  | Config_error of Config.error
  | No_local_vault_marker

let pp_error ppf = function
  | Config_error error -> Config.pp_error ppf error
  | No_local_vault_marker ->
      Format.pp_print_string ppf "no local vault marker found"

let show_error error = Format.asprintf "%a" pp_error error

let marker_dir root = Filename.concat root ".indago"

let home () =
  match Sys.getenv_opt "HOME" with
  | Some value -> value
  | None -> "."

let xdg_data_home () =
  match Sys.getenv_opt "XDG_DATA_HOME" with
  | Some value when value <> "" -> value
  | _ -> Filename.concat (home ()) ".local/share"

let global_root () = Filename.concat (xdg_data_home ()) "indago"

let is_dir path =
  try (Unix.stat path).st_kind = Unix.S_DIR with Unix.Unix_error _ -> false

let parent path =
  let parent = Filename.dirname path in
  if parent = path then None else Some parent

let normalize path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

let config_vault_root root =
  let path = Filename.concat (marker_dir root) "config.toml" in
  match Config.load_file path with
  | Error error -> Error (Config_error error)
  | Ok config -> (
      match config.vault_root with
      | None -> Ok root
      | Some relative when Filename.is_relative relative ->
          Ok (Filename.concat root relative)
      | Some absolute -> Ok absolute)

let rec walk_up dir =
  if is_dir (marker_dir dir) then config_vault_root dir
  else match parent dir with None -> Error No_local_vault_marker | Some dir -> walk_up dir

let discover_root ~cwd =
  match walk_up (normalize cwd) with
  | Ok root -> Ok root
  | Error _ -> Ok (global_root ())

let resolve_root = function
  | Auto cwd -> discover_root ~cwd
  | Explicit path -> Ok (normalize path)
  | Global -> Ok (global_root ())

let resolve selection =
  match resolve_root selection with
  | Error _ as error -> error
  | Ok root -> (
      match Config.load ~vault_root:root with
      | Error error -> Error (Config_error error)
      | Ok config -> Ok { root; config })

let excluded_dir name =
  name = "node_modules"
  || (String.length name > 0 && name.[0] = '.')

let markdown_file name =
  Filename.check_suffix name ".md" || Filename.check_suffix name ".markdown"

let validate_utf8 text =
  let len = String.length text in
  let byte index = Char.code text.[index] in
  let continuation index = index < len && byte index land 0xC0 = 0x80 in
  let rec loop index =
    if index = len then true
    else
      let first = byte index in
      if first land 0x80 = 0 then loop (index + 1)
      else if first land 0xE0 = 0xC0 then
        first >= 0xC2 && continuation (index + 1) && loop (index + 2)
      else if first land 0xF0 = 0xE0 then
        index + 2 < len
        && continuation (index + 1)
        && continuation (index + 2)
        && (first <> 0xE0 || byte (index + 1) >= 0xA0)
        && (first <> 0xED || byte (index + 1) < 0xA0)
        && loop (index + 3)
      else if first land 0xF8 = 0xF0 then
        index + 3 < len
        && first <= 0xF4
        && continuation (index + 1)
        && continuation (index + 2)
        && continuation (index + 3)
        && (first <> 0xF0 || byte (index + 1) >= 0x90)
        && (first <> 0xF4 || byte (index + 1) < 0x90)
        && loop (index + 4)
      else false
  in
  loop 0

let stat_kind path =
  try Some (Unix.lstat path).st_kind with Unix.Unix_error _ -> None

let file_size path =
  try Some (Unix.stat path).st_size with Unix.Unix_error _ -> None

let read_valid_utf8 path =
  try
    let contents = In_channel.with_open_bin path In_channel.input_all in
    if validate_utf8 contents then true
    else (
      Output.Stderr.warn ("skipping non-UTF-8 markdown file: " ^ path);
      false)
  with Sys_error message ->
    Output.Stderr.warn ("skipping unreadable markdown file: " ^ message);
    false

let walk_files vault =
  let rec loop dir acc =
    match Sys.readdir dir with
    | exception Sys_error message ->
        Output.Stderr.warn ("skipping unreadable directory: " ^ message);
        acc
    | entries ->
        Array.to_list entries
        |> List.sort String.compare
        |> List.fold_left
             (fun acc name ->
               let path = Filename.concat dir name in
               match stat_kind path with
               | Some Unix.S_LNK ->
                   Output.Stderr.warn ("skipping symlink in vault walk: " ^ path);
                   acc
               | Some Unix.S_DIR when excluded_dir name -> acc
               | Some Unix.S_DIR -> loop path acc
               | Some Unix.S_REG when markdown_file name -> (
                   match file_size path with
                   | Some size when size > vault.config.max_file_size_bytes ->
                       Output.Stderr.warn
                         (Printf.sprintf
                            "skipping markdown file larger than %d bytes: %s (%d bytes)"
                            vault.config.max_file_size_bytes path size);
                       acc
                   | _ when read_valid_utf8 path -> path :: acc
                   | _ -> acc)
               | _ -> acc)
             acc
  in
  loop vault.root [] |> List.rev
```

## File: dune-project
```
(lang dune 3.21)

(generate_opam_files true)

(name indago)

(package
 (name indago)
 (synopsis "Markdown parser and query engine for linked notes")
 (description
  "Indago parses Obsidian-style markdown (wikilinks, frontmatter, tags, block references) and provides search and traversal over the resulting knowledge graph. Latin for investigation, inquiry, tracking down.")
 (depends
  (ocaml (>= 5.1))
  (dune (>= 3.0))
  cmdliner
  eta
  eta_ai
  eta_ai_openrouter
  eta_http
  eta_ladybug
  toml
  uucp
  uutf
  yojson
  (alcotest :with-test)))
```

## File: indago.opam
```
# This file is generated by dune, edit dune-project instead
opam-version: "2.0"
synopsis: "Markdown parser and query engine for linked notes"
description:
  "Indago parses Obsidian-style markdown (wikilinks, frontmatter, tags, block references) and provides search and traversal over the resulting knowledge graph. Latin for investigation, inquiry, tracking down."
depends: [
  "ocaml" {>= "5.1"}
  "dune" {>= "3.21" & >= "3.0"}
  "cmdliner"
  "eta"
  "eta_ai"
  "eta_ai_openrouter"
  "eta_http"
  "eta_ladybug"
  "toml"
  "uucp"
  "uutf"
  "yojson"
  "alcotest" {with-test}
  "odoc" {with-doc}
]
build: [
  ["dune" "subst"] {dev}
  [
    "dune"
    "build"
    "-p"
    name
    "-j"
    jobs
    "@install"
    "@runtest" {with-test}
    "@doc" {with-doc}
  ]
]
x-maintenance-intent: ["(latest)"]
```

## File: lib/indago/db.mli
```
(** Indago's LadybugDB boundary.

    Product code imports this module instead of [Eta_ladybug] directly. *)

module Value = Eta_ladybug.Value
module Row = Eta_ladybug.Row
module Param = Eta_ladybug.Param
module Decode = Eta_ladybug.Decode
module Expr = Eta_ladybug.Expr
module Pattern = Eta_ladybug.Pattern
module Query = Eta_ladybug.Query
module Extension = Eta_ladybug.Extension
module Database = Eta_ladybug.Database
module Connection = Eta_ladybug.Connection
module Pool = Eta_ladybug.Pool

type error =
  | Ladybug of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Schema_mismatch of string
  | Bootstrap_failed of {
      statement : string;
      cause : Eta_ladybug.error;
    }

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val ensure_extensions : Connection.t -> Extension.official list -> (unit, error) result
val open_fresh :
  path:string -> embedding_config:Embedding_config.t -> (Connection.t, error) result

val value_to_json : Value.t -> Output.Json.t

val quote_float : float -> (string, string) result
val vector_literal : float list -> (string, string) result

val open_vault :
  path:string -> embedding_config:Embedding_config.t -> (Connection.t, error) result
```

## File: lib/indago/frontmatter.ml
```
let position ~start_offset raw =
  Position.unsafe_make ~start_offset ~end_offset:(start_offset + String.length raw)

let error ~start_offset raw message =
  Error (Parse_error.make ~position:(position ~start_offset raw) ~message)

let error_at ~start_offset ~line_start ~line_length message =
  let position =
    Position.unsafe_make
      ~start_offset:(start_offset + line_start)
      ~end_offset:(start_offset + line_start + line_length)
  in
  Error (Parse_error.make ~position ~message)

let trim = String.trim

let is_number text =
  let len = String.length text in
  len > 0
  &&
  let rec loop i seen_digit seen_dot =
    if i = len then seen_digit
    else
      match text.[i] with
      | '0' .. '9' -> loop (i + 1) true seen_dot
      | '-' | '+' when i = 0 -> loop (i + 1) seen_digit seen_dot
      | '.' when seen_digit && not seen_dot -> loop (i + 1) seen_digit true
      | _ -> false
  in
  loop 0 false false

let is_iso_date text =
  String.length text = 10
  && (match (text.[4], text.[7]) with '-', '-' -> true | _ -> false)
  &&
  let is_digit = function '0' .. '9' -> true | _ -> false in
  is_digit text.[0] && is_digit text.[1] && is_digit text.[2]
  && is_digit text.[3] && is_digit text.[5] && is_digit text.[6]
  && is_digit text.[8] && is_digit text.[9]

let looks_like_number text =
  let len = String.length text in
  let start =
    if len > 0 && (text.[0] = '-' || text.[0] = '+') then 1 else 0
  in
  start < len
  && String.for_all
       (function '0' .. '9' | '.' -> true | _ -> false)
       (String.sub text start (len - start))
  && String.exists (function '0' .. '9' -> true | _ -> false) text

let unquote text =
  let len = String.length text in
  if len >= 2 then
    match (text.[0], text.[len - 1]) with
    | '\'', '\'' -> String.sub text 1 (len - 2)
    | '"', '"' ->
        let buffer = Buffer.create (len - 2) in
        let rec loop index =
          if index >= len - 1 then Buffer.contents buffer
          else if text.[index] = '\\' && index + 1 < len - 1 then (
            let ch =
              match text.[index + 1] with
              | '"' -> '"'
              | '\\' -> '\\'
              | 'n' -> '\n'
              | 'r' -> '\r'
              | 't' -> '\t'
              | other -> other
            in
            Buffer.add_char buffer ch;
            loop (index + 2))
          else (
            Buffer.add_char buffer text.[index];
            loop (index + 1))
        in
        loop 1
    | _ -> text
  else text

let reject_yaml_feature ~start_offset raw text =
  let text = trim text in
  let rec loop index quote =
    if index >= String.length text then Ok ()
    else
      match quote with
      | Some q when Char.equal text.[index] q -> loop (index + 1) None
      | Some _ when text.[index] = '\\' && index + 1 < String.length text ->
          loop (index + 2) quote
      | Some _ -> loop (index + 1) quote
      | None when text.[index] = '\'' || text.[index] = '"' ->
          loop (index + 1) (Some text.[index])
      | None -> (
          match text.[index] with
          | '&' -> error ~start_offset raw "frontmatter anchors are not supported"
          | '*' -> error ~start_offset raw "frontmatter aliases are not supported"
          | '!' -> error ~start_offset raw "frontmatter tags are not supported"
          | '|' | '>' when index = 0 ->
              error ~start_offset raw "frontmatter block scalars are not supported"
          | _ -> loop (index + 1) None)
  in
  loop 0 None

let split_top_level_commas text =
  let len = String.length text in
  let buffer = Buffer.create len in
  let push acc =
    let value = Buffer.contents buffer |> trim in
    Buffer.clear buffer;
    value :: acc
  in
  let rec loop acc depth quote index =
    if index >= len then List.rev (push acc)
    else
      let ch = text.[index] in
      match quote with
      | Some quote ->
          Buffer.add_char buffer ch;
          if ch = '\\' && index + 1 < len then (
            Buffer.add_char buffer text.[index + 1];
            loop acc depth (Some quote) (index + 2))
          else if ch = quote then loop acc depth None (index + 1)
          else loop acc depth (Some quote) (index + 1)
      | None -> (
          match ch with
          | '\'' | '"' ->
              Buffer.add_char buffer ch;
              loop acc depth (Some ch) (index + 1)
          | '[' | '{' ->
              Buffer.add_char buffer ch;
              loop acc (depth + 1) None (index + 1)
          | ']' | '}' ->
              Buffer.add_char buffer ch;
              loop acc (max 0 (depth - 1)) None (index + 1)
          | ',' when depth = 0 -> loop (push acc) depth None (index + 1)
          | _ ->
              Buffer.add_char buffer ch;
              loop acc depth None (index + 1))
  in
  loop [] 0 None 0

let find_top_level_colon text =
  let len = String.length text in
  let rec loop depth quote index =
    if index >= len then None
    else
      let ch = text.[index] in
      match quote with
      | Some quote ->
          if ch = '\\' && index + 1 < len then loop depth (Some quote) (index + 2)
          else if ch = quote then loop depth None (index + 1)
          else loop depth (Some quote) (index + 1)
      | None -> (
          match ch with
          | '\'' | '"' -> loop depth (Some ch) (index + 1)
          | '[' | '{' -> loop (depth + 1) None (index + 1)
          | ']' | '}' -> loop (max 0 (depth - 1)) None (index + 1)
          | ':' when depth = 0 -> Some index
          | _ -> loop depth None (index + 1))
  in
  loop 0 None 0

let rec parse_scalar ~start_offset raw text =
  let text = trim text in
  match reject_yaml_feature ~start_offset raw text with
  | Error _ as error -> error
  | Ok () -> (
  match String.lowercase_ascii text with
  | "" | "null" | "~" -> Ok Ast.Yaml_null
  | "true" -> Ok (Yaml_bool true)
  | "false" -> Ok (Yaml_bool false)
  | _ when String.length text >= 2 && text.[0] = '[' && text.[String.length text - 1] = ']' ->
      let inner = String.sub text 1 (String.length text - 2) in
      let items =
        if trim inner = "" then [] else split_top_level_commas inner
      in
      parse_list_items ~start_offset raw items
      |> Result.map (fun values -> Ast.Yaml_list values)
  | _ when is_number text -> Ok (Yaml_number text)
  | _ when looks_like_number text ->
      error ~start_offset raw "frontmatter number is malformed"
  | _ when is_iso_date text -> Ok (Yaml_date text)
  | _ -> Ok (Yaml_string (unquote text)))

and parse_list_items ~start_offset raw = function
  | [] -> Ok []
  | item :: _ when trim item = "" ->
      error ~start_offset raw "frontmatter flow list contains an empty item"
  | item :: rest -> (
        match parse_value ~start_offset raw item with
      | Error _ as error -> error
      | Ok value ->
          parse_list_items ~start_offset raw rest
          |> Result.map (fun values -> value :: values))

and parse_flow_object ~start_offset raw text =
  let inner = String.sub text 1 (String.length text - 2) in
  let fields = if trim inner = "" then [] else split_top_level_commas inner in
  let rec loop acc = function
    | [] -> Ok (Ast.Yaml_object (List.rev acc))
    | field :: rest -> (
        match find_top_level_colon field with
        | None -> error ~start_offset raw "frontmatter flow object field must contain ':'"
        | Some index -> (
            let key_text = String.sub field 0 index |> trim in
            match reject_yaml_feature ~start_offset raw key_text with
            | Error _ as error -> error
            | Ok () ->
            let key = unquote key_text in
            let value_text =
              String.sub field (index + 1) (String.length field - index - 1)
            in
            match parse_value ~start_offset raw value_text with
            | Error _ as error -> error
            | Ok value -> loop ((key, value) :: acc) rest))
  in
  loop [] fields

and parse_value ~start_offset raw text =
  let text = trim text in
  if String.length text >= 2 && text.[0] = '{'
     && text.[String.length text - 1] = '}'
  then parse_flow_object ~start_offset raw text
  else parse_scalar ~start_offset raw text

type row = {
  indent : int;
  content : string;
  line_start : int;
  line_length : int;
}

let row_of_line ~line_start line =
  let rec count index =
    if index < String.length line && line.[index] = ' ' then count (index + 1)
    else index
  in
  let indent = count 0 in
  let content = String.sub line indent (String.length line - indent) |> trim in
  if content = "" || String.starts_with ~prefix:"#" content then None
  else Some { indent; content; line_start; line_length = String.length line }

let error_row ~start_offset row message =
  error_at ~start_offset ~line_start:row.line_start ~line_length:row.line_length
    message

let rows_of_raw raw =
  let rec loop offset acc =
    if offset >= String.length raw then List.rev acc
    else
      let next =
        match String.index_from_opt raw offset '\n' with
        | None -> String.length raw
        | Some index -> index + 1
      in
      let line_end = if next > offset && raw.[next - 1] = '\n' then next - 1 else next in
      let line = String.sub raw offset (line_end - offset) in
      let acc =
        match row_of_line ~line_start:offset line with
        | None -> acc
        | Some row -> row :: acc
      in
      loop next acc
  in
  loop 0 []

let rec parse_object ~start_offset raw indent rows =
  match rows with
  | row :: _ when row.indent < indent -> Ok ([], rows)
  | row :: _ when row.indent > indent ->
      error_row ~start_offset row "frontmatter indentation is malformed"
  | row :: rest when String.starts_with ~prefix:"-" row.content ->
      Ok ([], rows)
  | row :: rest -> (
      match String.index_opt row.content ':' with
      | None -> error_row ~start_offset row "frontmatter line must contain ':'"
      | Some 0 -> error_row ~start_offset row "frontmatter key must not be empty"
      | Some index ->
          let key = String.sub row.content 0 index |> trim in
          let value_text =
            String.sub row.content (index + 1) (String.length row.content - index - 1)
            |> trim
          in
          if key = "" then error_row ~start_offset row "frontmatter key must not be empty"
          else
            match reject_yaml_feature ~start_offset raw key with
            | Error _ as error -> error
            | Ok () ->
            match reject_yaml_feature ~start_offset raw value_text with
            | Error _ as error -> error
            | Ok () ->
                let parse_nested rest =
                  match rest with
                  | next :: _ when next.indent > indent ->
                      if String.starts_with ~prefix:"-" next.content then
                        parse_list ~start_offset raw next.indent rest
                      else
                        parse_object ~start_offset raw next.indent rest
                        |> Result.map (fun (fields, rest) -> (Ast.Yaml_object fields, rest))
                  | _ -> Ok (Ast.Yaml_null, rest)
                in
                let value_result =
                  if value_text = "" then parse_nested rest
                  else
                    parse_value ~start_offset raw value_text
                    |> Result.map (fun value -> (value, rest))
                in
                (match value_result with
                | Error _ as error -> error
                | Ok (value, rest) ->
                    parse_object ~start_offset raw indent rest
                    |> Result.map (fun (fields, rest) -> ((key, value) :: fields, rest))))
  | [] -> Ok ([], [])

and parse_list ~start_offset raw indent rows =
  match rows with
  | row :: _ when row.indent < indent -> Ok (Ast.Yaml_list [], rows)
  | row :: _ when row.indent > indent ->
      error_row ~start_offset row "frontmatter indentation is malformed"
  | row :: rest when String.starts_with ~prefix:"-" row.content ->
      let item_text =
        String.sub row.content 1 (String.length row.content - 1) |> trim
      in
      let item_result =
        match reject_yaml_feature ~start_offset raw item_text with
        | Error _ as error -> error
        | Ok () ->
            if item_text = "" then
              match rest with
              | next :: _ when next.indent > indent ->
                  if String.starts_with ~prefix:"-" next.content then
                    parse_list ~start_offset raw next.indent rest
                  else
                    parse_object ~start_offset raw next.indent rest
                    |> Result.map (fun (fields, rest) -> (Ast.Yaml_object fields, rest))
              | _ -> Ok (Ast.Yaml_null, rest)
            else
              match String.index_opt item_text ':' with
              | Some index when index > 0 ->
                  let key_text = String.sub item_text 0 index |> trim in
                  let key = unquote key_text in
                  let value_text =
                    String.sub item_text (index + 1) (String.length item_text - index - 1)
                    |> trim
                  in
                  Result.bind (reject_yaml_feature ~start_offset raw key_text) (fun () ->
                  Result.bind (parse_value ~start_offset raw value_text) (fun value ->
                         match rest with
                         | next :: _ when next.indent > indent ->
                             parse_object ~start_offset raw next.indent rest
                             |> Result.map (fun (fields, rest) ->
                                    (Ast.Yaml_object ((key, value) :: fields), rest))
                         | _ -> Ok (Ast.Yaml_object [ (key, value) ], rest)))
              | _ ->
                  parse_value ~start_offset raw item_text
                  |> Result.map (fun value -> (value, rest))
      in
      (match item_result with
      | Error _ as error -> error
      | Ok (item, rest) -> (
          match parse_list ~start_offset raw indent rest with
          | Error _ as error -> error
          | Ok (Ast.Yaml_list items, rest) -> Ok (Ast.Yaml_list (item :: items), rest)
          | Ok (_, rest) -> Ok (Ast.Yaml_list [ item ], rest)))
  | _ -> Ok (Ast.Yaml_list [], rows)

let parse_lines ~start_offset raw =
  let rows = rows_of_raw raw in
  match parse_object ~start_offset raw 0 rows with
  | Error _ as error -> error
  | Ok (fields, []) -> Ok fields
  | Ok (_fields, row :: _) ->
      error_row ~start_offset row "frontmatter indentation is malformed"

let parse ~source:_ ~start_offset ~raw =
  match parse_lines ~start_offset raw with
  | Error _ as error -> error
  | Ok fields -> Ok { Ast.position = position ~start_offset raw; raw; fields }
```

## File: lib/indago/note.mli
```
val slug : string -> string

type error =
  | Invalid_value of string
  | Json_error of string
  | Io_error of string
  | Parse_error of Parse_error.t
  | Vault_marker_missing of string
  | Note_ref_not_found of string
  | Ambiguous_note_ref of string
  | Editor_failed of int

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

type frontmatter_value =
  | Null
  | Bool of bool
  | Number of string
  | Bare of string
  | String of string
  | List of frontmatter_value list
  | Object of (string * frontmatter_value) list

type show = {
  path : string;
  frontmatter : (string * frontmatter_value) list;
  body : string;
}

val parse_frontmatter_flag : string -> (string * frontmatter_value, error) result
val parse_new_json : string -> (string * (string * frontmatter_value) list * string option, error) result
val parse_update_json : string -> ((string * frontmatter_value) list * string option, error) result

val create :
  ?now:float ->
  ?uuid:string ->
  ?editor:string ->
  ?frontmatter:(string * frontmatter_value) list ->
  ?body:string ->
  vault:Vault.t ->
  title:string ->
  template:string option ->
  edit:bool ->
  unit ->
  (string, error) Eta.Effect.t

val resolve_ref : vault:Vault.t -> ref:string -> (string, error) result

val update :
  vault:Vault.t ->
  ref:string ->
  frontmatter:(string * frontmatter_value) list ->
  body:string option ->
  (string, error) result

val to_json : frontmatter_value -> Output.Json.t
val to_db_value : frontmatter_value -> Db.Value.t
val record_to_json : show -> Output.Json.t
val record_to_pretty : show -> string

val show : vault:Vault.t -> ref:string -> (show, error) result
```

## File: lib/indago/search.mli
```
type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Schema_error of string

type hit = {
  section_id : string;
  note_id : string;
  note_title : string;
  note_path : string;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  backlinks : (string * string) list;
}

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string
val bm25_query_text : string -> (string option, error) result
val bm25 : Db.Connection.t -> query:string -> top_k:int -> ((string * float) list, error) result
val check_embedding_config :
  Db.Connection.t -> embedding_config:Embedding_config.t -> (unit, error) result

val vector :
  Db.Connection.t ->
  embedding_config:Embedding_config.t ->
  query_vec:float array ->
  top_k:int ->
  ((string * float) list, error) result
val rrf :
  bm25:(string * float) list ->
  vector:(string * float) list ->
  top_k:int ->
  ?k:int ->
  unit ->
  (string * float) list
val heading_breadcrumb : string list -> string -> string
val hydrate_hit :
  Db.Connection.t ->
  backlinks_cap:int ->
  section_id:string ->
  (hit option, error) result
```

## File: .spec/invariants.md
```markdown
# Indago invariants

This file records the current design invariants for Indago, a personal
knowledge management CLI built around Obsidian-compatible markdown vaults,
LadybugDB-backed graph + FTS + vector search, and the Eta framework.

Each invariant has a stable short ID. References from code, ADRs, and
review threads cite invariants by ID, never by line number.

## Central invariant

inv-fs9k — Markdown files on disk are the source of truth for vault content.
inv-q3xt — LadybugDB is a derived index; it can be discarded and rebuilt from files without data loss.
inv-7m2p — Indexing is explicit. Read-only `indago` CLI invocations such as
`search`, `vsearch`, `query`, and `graph` serve the current derived index
without refreshing file mtimes or mutating vault state.
inv-d8wn — Indago is a parser, indexer, and query tool. It writes to user files only via explicit user-invoked commands (`note new`, future refactor verbs); `index`, `search`, and `graph` never modify files in the vault. Indago owns no state outside its derived index and ephemeral CLI output.

## Vault location and discovery

inv-v4bz — A vault is a directory containing `.indago/` at its root.
inv-vk7r — `.indago/` holds the LadybugDB database and indago-owned local state.
inv-vp2m — Vault discovery walks up from cwd; the first ancestor containing
`.indago/` is the active local vault.
inv-vg9c — When walk-up finds no marker, commands fall back to the global vault.
inv-vh4s — `--vault PATH` overrides discovery and selects an explicit vault root.
inv-vj1t — `--global` ignores discovery and selects the global vault.
inv-vn5d — The global vault lives at `$XDG_DATA_HOME/indago/`
(fallback `~/.local/share/indago/`).
inv-vc8e — Per-vault configuration lives at `<vault>/.indago/config.toml`.
inv-vu6f — Global configuration lives at `$XDG_CONFIG_HOME/indago/config.toml`
(fallback `~/.config/indago/config.toml`).
inv-vw3g — A repo-root `.indago/config.toml` may declare `vault_root = "<subdir>"`,
in which case the actual vault root is `<repo>/<subdir>` and walking up from
inside `<subdir>` resolves to the same vault.

inv-vx4h — Effective configuration is the per-vault config layered over the
global config, key by key. Any key set in `<vault>/.indago/config.toml`
overrides the same key in `$XDG_CONFIG_HOME/indago/config.toml`. Unset keys
fall through to the global value, then to Indago's compiled-in defaults.

## File scope

inv-f1as — Vault scope is files matching `*.md` or `*.markdown` recursively
under the vault root.

inv-f2bt — The following paths are excluded from indexing: `.indago/`,
`.git/`, `.obsidian/`, `node_modules/`, and any directory whose name starts
with `.`.

inv-f3cu — Symlinks within the vault are not followed during walk; they are
logged once to stderr and skipped.

inv-f4dv — Files are decoded as UTF-8. Non-UTF-8 files are skipped with a
structured stderr warning naming the path; indexing continues.

inv-f5ew — Files larger than 10 MB are skipped with a structured stderr
warning naming the path and size; indexing continues.

inv-f6fx — Indago reads only files under the active vault root. Wikilinks
that resolve outside the vault (via `..` segments or absolute paths) are
rejected at resolution time and produce a structured stderr warning.

## Parser

inv-p1ay — `Parser.parse : string -> (Document.t, Parse_error.t) result` is pure.
inv-p2bh — The parser produces a full inline AST faithful enough that
parse → emit → parse is stable on its own output.
inv-p3ck — The parser is single-pass: tokenization, block parsing, and inline
parsing are integrated, not separately materialized.
inv-p4dl — Parser scope is CommonMark inline + Obsidian core (wikilinks,
frontmatter, tags, block IDs, callouts, embeds) + Dataview inline fields +
Mermaid + math + footnotes + Excalidraw detection.
inv-p5em — Math, Mermaid, and Excalidraw contents are stored as opaque strings
on their containing block; the parser does not interpret them.
inv-p6fn — Frontmatter is a supported YAML subset that round-trips through
JSON: scalars, ISO dates, lists, and nested objects. Unsupported YAML features
such as anchors, aliases, tags, and block scalars are rejected with a parse
error pointing at the line.
inv-p7go — Every AST node carries a byte-range `Position.t` referring to the
original source. Positions are byte offsets in the UTF-8 source, not
character counts.

## Graph schema

inv-g0aa — LadybugDB is schema-first; all node and relationship tables are
declared via `CREATE NODE TABLE` / `CREATE REL TABLE` at vault initialization.
Indago does not treat the database as schemaless.

inv-g0ab — Required LadybugDB extensions are loaded on every connection open:
`json`, `fts`, `vector`. Missing extensions are a startup error, not a runtime
fallback.

inv-g0ac — The `Note` table has columns: `id STRING PRIMARY KEY`,
`title STRING`, `relative_path STRING`, `filename STRING`, `zk_id STRING`,
`created TIMESTAMP`, `modified TIMESTAMP`, `mtime_ms INT64`, `content_hash STRING`,
`state STRING`, `aliases STRING[]`, `frontmatter JSON`, `inline_fields JSON`.
`Note.relative_path` uses forward slashes and is taken from the vault root
without a leading separator. Absolute paths are computed at runtime as
`vault_root / relative_path`.

inv-g0ad — `Note.id` is the value of `frontmatter.id` if present, else the
vault-relative path without the `.md` extension. Re-keying a note's `id`
requires a re-index of every edge that references it.

inv-g0ae — The `Section` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `level INT8`, `heading STRING`, `heading_id STRING`,
`byte_start INT64`, `byte_end INT64`, `content_hash STRING`,
`embedding FLOAT[<EMBEDDING_DIM>]`, `embedding_model_id STRING`,
`embedding_config_hash STRING`, `text STRING`.

inv-g0af — `Section.embedding` has a fixed dimensionality set at schema
creation. If `embedding.dimensions` is later changed, Indago refuses to open
the database and instructs the operator to delete `.indago/` and re-init.
Indago does not migrate.

inv-g0ag — The `Block` table has columns: `id STRING PRIMARY KEY`,
`note_id STRING`, `block_id STRING`, `byte_start INT64`, `byte_end INT64`,
`text STRING`.

inv-g0ah — The `Tag` table has columns: `name STRING PRIMARY KEY`,
`parent STRING`. Nested tags (`project/work`) populate `parent` with the
immediate ancestor.

inv-g0ai — Relationship tables and their endpoints are: `LinksTo` (Note→Note),
`Embeds` (Note→Note), `LinksToSection` (Note→Section),
`LinksToBlock` (Note→Block), `Tagged` (Note→Tag, with `source STRING`
distinguishing 'frontmatter' / 'inline'), `HasSection` (Note→Section),
`HasBlock` (Note→Block), `ParentSection` (Section→Section).

inv-g0aj — Frontmatter and Dataview inline fields are persisted as the JSON
columns `Note.frontmatter` and `Note.inline_fields` respectively. The
distinction is preserved so query intent ('declared metadata' vs 'inline
annotation') remains expressible.

inv-g0ak — Universal frontmatter keys (`id`, `title`, `created`, `aliases`)
are extracted at index time into their typed `Note` columns. The full
original frontmatter remains in `Note.frontmatter` unchanged.

inv-g0al — A `Meta` node table holds a single row with `schema_version INT64`,
the indexed embedding config fields, and `embedding_config_hash STRING`. On
connection open, Indago compares stored schema and embedding dimensions to its
compiled and configured values. Any mismatch fails loudly and instructs the
operator to run `indago rebuild`. Indago does not migrate in place.

inv-g0am — Every note has at least one Section row. A note's pre-heading
body and headingless notes occupy a synthetic Section with `level = 0`,
`heading = ""`, `heading_id = ""`.

inv-g1hp — Node tables are `Note`, `Tag`, `Section`, and `Block`.
inv-g2iq — A `Note` row exists for every parsed markdown file in the vault,
plus ghost rows for unresolved wikilink targets.
inv-g3jr — A `Section` row exists for every heading-section in a `Note`.
inv-g4ks — A `Block` row exists for every block carrying an explicit `^id`.
inv-g5lt — A `Tag` row exists for every unique tag string used in the vault.
inv-g6mu — The relationship tables enumerated in `inv-g0ai` are the complete
set of edge types. Indago does not introduce ad-hoc edges outside that
list.
inv-g7nv — Sections form a tree per `Note` via `parent_heading`; the tree's
shape mirrors the heading levels in the source.
inv-g8ow — `links_to` and `embeds` always have a defined target node, including
ghost `Note` nodes for unresolved targets.
inv-g9px — A ghost `Note` carries `state = unresolved`; on file appearance the
same row is promoted in place to `state = indexed` and gains content fields.

## Link resolution

inv-l1qy — Wikilink targets match against filename (without `.md`), frontmatter
`aliases`, or H1 text, case-insensitively, in that priority order.
inv-l2rz — On multiple candidate matches, the shortest-unique-path candidate
wins; alphabetical order breaks remaining ties.
inv-l3sa — `[[note#Heading]]` resolves to the first `Section` node in document
order whose heading text matches case-insensitively within the resolved
`Note`.
inv-l4tb — `[[note#^id]]` resolves to a `Block` node by `^id` match within the
resolved `Note`.
inv-l5uc — `[[folder/note]]` restricts candidate matches to those under the
named path before applying the rules above.

## Embedding configuration

inv-c1mz — The default embedding model is `qwen/qwen3-embedding-4b` served
through OpenRouter.

inv-c2na — The default embedding dimensionality is 2560 (the native
dimensionality of `qwen/qwen3-embedding-4b`).

inv-c3ob — `embedding.model` and `embedding.dimensions` are configurable per
vault in `<vault>/.indago/config.toml`; both fall through to
`$XDG_CONFIG_HOME/indago/config.toml`, then to the compiled-in defaults
(`inv-c1mz`, `inv-c2na`).

inv-c4pc — The configured `embedding.dimensions` is baked into the
`Section.embedding` column type at vault initialization (`inv-g0af`).
If `embedding.dimensions` changes after init, Indago refuses normal database
operation and instructs the operator to run `indago rebuild`. Indago does not
migrate in place.

inv-c5qd — v1 supports a single embedding backend: `openrouter`. Provider
selection exists in the config schema but accepts only `"openrouter"`.

inv-c5qe — The live effective vault config is the desired embedding config.
The indexed embedding config stored in `Meta` records which config produced
the current vectors. Different vaults may use different live and indexed
embedding configs.

inv-c6re — The OpenRouter API key is read exclusively from the
`OPENROUTER_API_KEY` environment variable. Indago never reads it from a
config file. Missing key at any operation that requires it is a clear
startup error naming the variable.

inv-c7sf — At indexing time, sections are embedded with
`input_type: search_document`. At query time, queries are embedded with
`input_type: search_query`. This asymmetric retrieval pattern is the
default.

inv-c8tg — Search commands do not expose an input-type override. Document and
query embedding input policy is part of the embedding config and vector
meaning.

inv-c9uh — The per-section embedding payload is
`<note title>\n<heading breadcrumb>\n\n<section body>`, where breadcrumb is
the ancestor headings joined by ` > ` (e.g. `H1 > H2 > H3`). For synthetic
level-0 sections the breadcrumb is empty and the payload is
`<note title>\n\n<section body>`.

inv-cavi — Sections whose payload exceeds Indago's configured embedding payload
byte limit are truncated at a byte boundary; truncation emits a structured
stderr warning naming the section ID and the truncated byte count.

inv-cbvh — `embedding_config_hash` is the canonical compatibility key for
vectors. It includes provider, model, dimensions, document/query input policy,
and payload format version.

## Indexing

inv-i1vd — Indexing has two phases: structural (synchronous, cheap) and
embedding (queued, expensive).
inv-i2we — The structural phase populates `Note`, `Tag`, `Section`, `Block`,
all edges, and FTS columns; it does not call any embedding provider.
inv-i3xf — The embedding phase computes a vector for every `Section` whose
`(content_hash, embedding_config_hash)` pair is not already present in the
cache.
inv-i4yg — `(content_hash, embedding_config_hash)` is the embedding cache key;
changing the configured model or other vector-meaning config invalidates
vectors transparently and makes vector/hybrid search unhealthy until rebuild.
inv-i5zh — Embedding work is resumable: an interrupted run leaves the queue
in a state where the next run completes the remaining sections.
inv-i6ai — A file is fresh when its mtime is older than the indexed mtime and
its content_hash matches the indexed `Note` value; otherwise the file is
re-parsed and its sections are re-queued for embedding as needed.

inv-i7bj — Derived LadybugDB indexes are created after their source rows are
current: the structural phase creates/rebuilds the FTS BM25 index on
`Section.text`, and the embedding phase creates/rebuilds the HNSW vector index
on `Section.embedding`.

inv-i8ck — FTS and vector indexes are kept in sync with their underlying
columns; query operators never see a stale index. Whether this happens via
incremental insertion or full rebuild is an implementation choice driven by
LadybugDB capabilities, not a contract Indago exposes.

inv-i9dl — Per-file indexing is one DB transaction: structural writes for
the `Note` row, its Sections, Blocks, Tag edges, and link edges commit
together or roll back together.

inv-iaem — Indexing acquires an exclusive `flock` on `<vault>/.indago/lock`
for the duration of structural and embedding write phases. A second
concurrent `indago index` aborts with a structured stderr error naming the
holding PID; it does not queue.

inv-ibfn — Read-only commands (`search`, `vsearch`, `query`, `graph`,
`cypher`, `note show`) do not acquire any lock and tolerate concurrent
indexing or note edits.

inv-ibga — `indago note new` does not acquire any lock. It creates files
atomically with `O_CREAT | O_EXCL` and on `EEXIST` increments the `-N`
suffix per `inv-n1go` and retries. Two concurrent `note new` invocations
can never produce two files at the same path.

inv-ibhb — `indago note update <ref>` acquires an exclusive `flock` on
`<vault>/.indago/notes-lock` for the read-modify-write window. The lock is
separate from `<vault>/.indago/lock` (which is held by `init` and `index`)
so note edits do not block on indexing. The rewrite is atomic via
`<path>.tmp` + `Unix.rename`. A second concurrent `note update` waits on
the lock; it does not abort.

inv-ibic — `note new` and `note update` do not coordinate with `index`
through locking. They coexist via filesystem atomicity: `index` reading a
file mid-write either sees the pre-rename inode (old content) or the
post-rename inode (new content), never partial bytes. Stale content is
recaptured on the next index pass via mtime comparison (`inv-i6ai`).

inv-icgp — Per-file parse errors are logged to stderr as structured records
and indexing continues for remaining files. The whole batch never aborts on
a single bad file.

inv-irdb — `indago rebuild` is the normal operator-facing recovery path for
schema, embedding dimension, model, or embedding config changes. It recreates
Indago-owned derived database/index state from markdown files and never edits
user notes.

## Search pipeline

inv-s1bj — `indago search QUERY` returns BM25-ranked `Section` hits,
`indago vsearch QUERY` returns vector-ranked `Section` hits, and
`indago query QUERY` returns Reciprocal Rank Fusion of BM25 and vector
retrieval. All hits are paired with their parent `Note`.
inv-s2ck — Indago never makes LLM calls. Synthesis, summarization, and answer
generation are the caller's responsibility; Indago returns retrieval results
and graph data, nothing more.
inv-s4em — `indago graph` exposes pure graph queries (links, backlinks, tagged,
orphans, neighborhood); it does not call any embedding provider.
inv-s5fn — Search results are deterministic given identical vault state,
identical configuration, and deterministic ordered results from LadybugDB for
the underlying BM25/vector operators.
inv-s6gh — `indago vsearch` and `indago query` fail with a rebuild instruction
when the live embedding config hash differs from the indexed hash in `Meta`.
`indago search` and `indago graph` remain available when only vector
compatibility is unhealthy.

inv-s7hq — `indago cypher QUERY [--param NAME=VALUE]…` runs an arbitrary
read-only Cypher query against the active vault DB. Mutating keywords
(CREATE, MERGE, DELETE, SET, REMOVE, DROP, COPY) and mutating procedure
calls (CALL followed by a procedure name starting with DROP_, CREATE_,
ALTER_, TRUNCATE_, or DELETE_) are rejected at parse time with a usage
error before any DB access; read-only procedures such as
CALL QUERY_FTS_INDEX or CALL QUERY_VECTOR_INDEX are accepted.
Mutations exist only through markdown files on disk (`inv-fs9k`).

inv-s8ir — `indago cypher` does not acquire the vault lock (`inv-ibfn`) and
is safe to run alongside `indago index`. The schema it queries is the
versioned contract pinned by `inv-g0ac`, `inv-g0ae`, `inv-g0ag`, `inv-g0ah`,
`inv-g0ai`, `inv-g0al`; agents detect drift via `Meta.schema_version`.

inv-s9js — Each row returned by `indago cypher` is one JSONL record
(`inv-o4sa`); RETURN-clause column names become JSON object keys.

inv-sakt — Search hits emitted by `search`, `vsearch`, and `query` carry a
`backlinks` field — a list of `{note_id, note_title}` records representing
the hit's parent Note's incoming `LinksTo` and `Embeds` edges. The list is
capped at `search.backlinks_cap` (default 5, configurable per vault per
`inv-vx4h`) and ordered ascending by `note_title` for determinism
(`inv-s5fn`). A note with no incoming edges emits an empty list, not a
missing field.

## Health

inv-h1dc — `indago doctor` is read-only. It never creates, deletes, indexes,
embeds, rebuilds, or mutates vault state.
inv-h2dc — `indago doctor` reports vault discovery, config layering, database
presence, schema compatibility, embedding config compatibility, embedding
coverage, FTS/vector index presence, and `OPENROUTER_API_KEY` presence.
inv-h3dc — `indago doctor --json` emits machine-readable check records with
stable check IDs, status, severity, message, and remediation.
inv-h4dc — `indago doctor` exits 0 when diagnosis completed by default, even
if checks are unhealthy. `--strict` exits nonzero when critical checks are
unhealthy.

## Note creation

inv-n1go — New note filenames follow the Zettelkasten pattern
`YYYYMMDDHHMM-<slug>.md`, where the timestamp is the creation moment in local
time and `<slug>` is a kebab-cased title. When the natural name already
exists, `indago note new` appends the smallest positive integer `n ≥ 2` as
`YYYYMMDDHHMM-<slug>-<n>.md` until the path is free. Generated filenames
(stems) are therefore unique within the vault by construction.

inv-n7tu — Note CLI verbs that operate on an existing note (`note show`,
`note update`) accept a `<ref>` argument that resolves in priority order:
(1) an existing filesystem path (absolute or relative to cwd); (2) a
filename stem matched against `.md` files under the active vault root.
Stem resolution is unambiguous by `inv-n1go`. A `<ref>` that resolves to
zero or more than one file is a usage error.
inv-n2hp — Every new note carries frontmatter `id` (the timestamp), `created`
(ISO 8601), and `aliases: [<original title>]`.
inv-n3iq — Every new note begins with an H1 line matching the original title.
inv-n4jr — Templates are plain markdown files in
`<vault>/.indago/templates/<name>.md` or `$XDG_CONFIG_HOME/indago/templates/<name>.md`.
inv-n5ks — Template substitution is restricted to `{{title}}`, `{{date:FMT}}`,
`{{time:FMT}}`, and `{{uuid}}`; no control flow or expressions are interpreted.
inv-n6lt — `indago note new` prints the new note's absolute path to stdout and
exits 0; `--edit` additionally opens `$EDITOR` on the file.

inv-n8vw — `indago note new` accepts two mutually exclusive input modes per
invocation: a flag mode (positional `TITLE` plus repeatable
`--frontmatter KEY=VALUE`) and a JSON mode (`--json <JSON>` or `--json -`
for stdin). The JSON object has shape `{title, frontmatter, body}` where
`title` is required, `frontmatter` is optional and merged with
auto-generated id/created/aliases, and `body` is optional and replaces the
default H1+template body when present.

inv-n9wx — `indago note update <ref>` accepts two mutually exclusive input
modes per invocation: flag mode (repeatable `--frontmatter KEY=VALUE`) and
JSON mode (`--json <JSON>` or `--json -`). The update JSON shape is
`{frontmatter, body}` (no `title` — retitling would change filename and is
out of scope for v1). `frontmatter` merges into existing fields key by key;
`body` when present replaces the post-frontmatter content entirely. At
least one of `--frontmatter` or `--json` is required.

inv-naxy — `indago note show <ref>` emits one record per note. JSON output
(piped or `--json`) is `{path, frontmatter, body}` where `body` is the raw
markdown bytes after the frontmatter close marker (or all bytes when no
frontmatter is present). The shape is the read-side counterpart of
`inv-n8vw`'s create shape minus `title` plus `path`.

## Effect placement

inv-e1mu — `Effect.t` is reserved for I/O, embedding calls, time, randomness,
and DB access at runtime boundaries. Low-level DB helpers may return plain
`result` when the caller already owns the effectful boundary.
inv-e2nv — Pure functions (parsing, AST transformations, ranking math)
return plain values or `result` and never `Effect.t`.
inv-e3ow — The I/O boundary is the only place that lifts pure results into
`Effect.t`.

## Output

inv-o1px — Stdout emits JSONL (one record per line) when not a TTY, and
pretty colored output when a TTY.
inv-o2qy — `--json` forces JSONL; `--pretty` forces pretty regardless of TTY.
inv-o3rz — Errors are written to stderr regardless of stdout format and
regardless of `--json` / `--pretty`.
inv-o4sa — Each JSONL record is exactly one logical unit (one search hit,
one graph row, one note); records do not span lines.

inv-o5tb — Logs, warnings, and progress reporting go to stderr. Stdout is
reserved for results.

inv-o6uc — Exit codes: `0` success, `64` user error (`EX_USAGE`), `70`
internal error (`EX_SOFTWARE`). Other exit codes are reserved.

inv-o7vd — Each CLI invocation is short-lived. Indago has no daemon,
watcher, or persistent process.

## External dependencies

inv-x1tb — The LadybugDB binding lives in Eta; Indago consumes it as a library
and never links the database driver directly. The binding is responsible for
opening the database, loading the `json`, `fts`, and `vector` extensions, and
failing fast if any extension is unavailable.
inv-x2uc — The embedding provider lives in Eta; Indago consumes it through
a single provider-agnostic interface. v1 supports only the `openrouter`
backend (`inv-c5qd`).
inv-x4we — Indago does not bundle model weights, HTTP clients, or database
drivers of its own. Indago may depend directly on Eta-provided HTTP,
embedding, and database libraries (`eta_http`, `eta_ai_*`, `eta_ladybug`) for
runtime construction and integration.
```

## File: lib/indago/cypher.ml
```
type error =
  | Mutating_keyword of string
  | Missing_return
  | Empty_return_item
  | Unsupported_return of string
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }

let pp_error ppf = function
  | Mutating_keyword keyword ->
      Format.fprintf ppf "mutating Cypher keyword is not allowed: %s" keyword
  | Missing_return ->
      Format.pp_print_string ppf "cypher query must contain a RETURN clause"
  | Empty_return_item ->
      Format.pp_print_string ppf "cypher RETURN clause contains an empty item"
  | Unsupported_return reason ->
      Format.fprintf ppf "unsupported cypher RETURN clause: %s" reason
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause

let show_error error = Format.asprintf "%a" pp_error error

let is_word = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _ -> false

let keyword_at text index keyword =
  let len = String.length keyword in
  index + len <= String.length text
  && String.equal
       (String.sub text index len |> String.uppercase_ascii)
       keyword
  && (index = 0 || (not (is_word text.[index - 1])) && text.[index - 1] <> '.')
  && (index + len = String.length text || not (is_word text.[index + len]))

let find_keyword ?(start = 0) text keyword =
  let rec loop index =
    if index >= String.length text then None
    else
      if keyword_at text index keyword then Some index
      else loop (index + 1)
  in
  loop start

let find_substring text start needle =
  let len = String.length text and needle_len = String.length needle in
  let rec loop index =
    if index + needle_len > len then None
    else if String.sub text index needle_len = needle then Some index
    else loop (index + 1)
  in
  loop start

let find_keyword_outside_literals ?(start = 0) text keyword =
  let rec loop index quote =
    if index >= String.length text then None
    else
      match quote with
      | Some q when Char.equal text.[index] q -> loop (index + 1) None
      | Some _ when text.[index] = '\\' && index + 1 < String.length text ->
          loop (index + 2) quote
      | Some _ -> loop (index + 1) quote
      | None when text.[index] = '\'' || text.[index] = '"' ->
          loop (index + 1) (Some text.[index])
      | None when index + 1 < String.length text && text.[index] = '/' && text.[index + 1] = '/' -> (
          match String.index_from_opt text (index + 2) '\n' with
          | None -> None
          | Some next -> loop (next + 1) None)
      | None when index + 1 < String.length text && text.[index] = '/' && text.[index + 1] = '*' -> (
          match find_substring text (index + 2) "*/" with
          | None -> None
          | Some next -> loop (next + 2) None)
      | None ->
          if keyword_at text index keyword then Some index
          else loop (index + 1) None
  in
  loop start None

let mutating_call_prefixes = [ "DROP_"; "CREATE_"; "ALTER_"; "TRUNCATE_"; "DELETE_" ]

let mutating_call_name proc_name =
  String.split_on_char '.' proc_name
  |> List.exists (fun segment ->
         List.exists
           (fun prefix -> String.starts_with ~prefix segment)
           mutating_call_prefixes)

let find_mutating_call text =
  let rec skip_ws index =
    if
      index < String.length text
      && (text.[index] = ' ' || text.[index] = '\t' || text.[index] = '\n'
         || text.[index] = '\r')
    then skip_ws (index + 1)
    else index
  in
  let rec read_name index =
    if index < String.length text && (is_word text.[index] || text.[index] = '.') then
      read_name (index + 1)
    else index
  in
  let rec loop index =
    match find_keyword_outside_literals ~start:index text "CALL" with
    | None -> None
    | Some call_index ->
        let after = call_index + 4 in
        let proc_start = skip_ws after in
        let proc_end = read_name proc_start in
        if proc_end > proc_start then
          let proc_name =
            String.sub text proc_start (proc_end - proc_start)
            |> String.uppercase_ascii
          in
          if mutating_call_name proc_name then Some proc_name
          else loop proc_end
        else loop proc_end
  in
  loop 0

let validate_read_only cypher =
  let keywords = [ "CREATE"; "MERGE"; "DELETE"; "SET"; "REMOVE"; "DROP"; "COPY" ] in
  match
    List.find_opt
      (fun keyword -> find_keyword_outside_literals cypher keyword <> None)
      keywords
  with
  | Some keyword -> Error (Mutating_keyword keyword)
  | None -> (
      match find_mutating_call cypher with
      | Some proc -> Error (Mutating_keyword ("CALL " ^ proc))
      | None -> Ok ())

let split_top_level_commas text =
  let len = String.length text in
  let rec loop index depth quote start acc =
    if index >= len then
      String.sub text start (len - start) :: acc |> List.rev
    else
      match (quote, text.[index]) with
      | Some q, ch when Char.equal q ch -> loop (index + 1) depth None start acc
      | Some _, '\\' when index + 1 < len ->
          loop (index + 2) depth quote start acc
      | Some _, _ -> loop (index + 1) depth quote start acc
      | None, (('\'' | '"') as q) -> loop (index + 1) depth (Some q) start acc
      | None, ('(' | '[' | '{') -> loop (index + 1) (depth + 1) None start acc
      | None, (')' | ']' | '}') ->
          loop (index + 1) (max 0 (depth - 1)) None start acc
      | None, ',' when depth = 0 ->
          let item = String.sub text start (index - start) in
          loop (index + 1) depth None (index + 1) (item :: acc)
      | None, _ -> loop (index + 1) depth None start acc
  in
  loop 0 0 None 0 []

let top_level_keyword_after text start keywords =
  let len = String.length text in
  let rec loop index depth quote =
    if index >= len then None
    else
      match (quote, text.[index]) with
      | Some q, ch when Char.equal q ch -> loop (index + 1) depth None
      | Some _, '\\' when index + 1 < len -> loop (index + 2) depth quote
      | Some _, _ -> loop (index + 1) depth quote
      | None, (('\'' | '"') as q) -> loop (index + 1) depth (Some q)
      | None, ('(' | '[' | '{') -> loop (index + 1) (depth + 1) None
      | None, (')' | ']' | '}') -> loop (index + 1) (max 0 (depth - 1)) None
      | None, _ when depth = 0 -> (
          match List.find_opt (keyword_at text index) keywords with
          | Some _ -> Some index
          | None -> loop (index + 1) depth None)
      | None, _ -> loop (index + 1) depth None
  in
  loop start 0 None

let top_level_keyword text keyword = top_level_keyword_after text 0 [ keyword ]

let simple_identifier text =
  let len = String.length text in
  len > 0
  &&
  match text.[0] with
  | 'A' .. 'Z' | 'a' .. 'z' | '_' ->
      let rec loop index =
        if index = len then true
        else if is_word text.[index] then loop (index + 1)
        else false
      in
      loop 1
  | _ -> false

let strip_comments text =
  let len = String.length text in
  let buf = Buffer.create len in
  let rec loop index quote =
    if index >= len then ()
    else
      match quote with
      | Some q when Char.equal text.[index] q ->
          Buffer.add_char buf text.[index];
          loop (index + 1) None
      | Some _ when text.[index] = '\\' && index + 1 < len ->
          Buffer.add_char buf text.[index];
          Buffer.add_char buf text.[index + 1];
          loop (index + 2) quote
      | Some _ ->
          Buffer.add_char buf text.[index];
          loop (index + 1) quote
      | None when text.[index] = '\'' || text.[index] = '"' ->
          Buffer.add_char buf text.[index];
          loop (index + 1) (Some text.[index])
      | None
        when index + 1 < len && text.[index] = '/' && text.[index + 1] = '/' ->
          ()
      | None
        when index + 1 < len && text.[index] = '/' && text.[index + 1] = '*' -> (
          match find_substring text (index + 2) "*/" with
          | None -> ()
          | Some next -> loop (next + 2) None)
      | None ->
          Buffer.add_char buf text.[index];
          loop (index + 1) None
  in
  loop 0 None;
  Buffer.contents buf

let strip_alias item =
  let upper = String.uppercase_ascii item in
  let item =
    if String.starts_with ~prefix:"DISTINCT " upper then
      String.sub item 9 (String.length item - 9) |> String.trim
    else String.trim item
  in
  let item = strip_comments item |> String.trim in
  if String.equal item "*" then Error (Unsupported_return "RETURN * is not supported")
  else
    match find_keyword_outside_literals item "AS" with
    | Some index ->
        let alias =
          String.sub item (index + 2) (String.length item - index - 2)
          |> String.trim
        in
        if String.equal alias "" then Error Empty_return_item
        else if simple_identifier alias then Ok alias
        else Error (Unsupported_return ("invalid return alias: " ^ alias))
    | None ->
        if simple_identifier item then Ok item
        else Error (Unsupported_return ("return expression must use AS alias: " ^ item))

let return_columns cypher =
  if top_level_keyword cypher "UNION" <> None then
    Error (Unsupported_return "UNION queries are not supported")
  else match top_level_keyword cypher "RETURN" with
  | None -> Error Missing_return
  | Some index ->
      let start = index + String.length "RETURN" in
      let stop =
        match top_level_keyword_after cypher start [ "ORDER"; "LIMIT"; "SKIP" ] with
        | None -> String.length cypher
        | Some stop -> stop
      in
      let body = String.sub cypher start (stop - start) in
      let columns =
        split_top_level_commas body
      in
      let rec collect acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest -> (
            match strip_alias item with
            | Ok column -> collect (column :: acc) rest
            | Error _ as error -> error)
      in
      collect [] columns

let rec row_decoder = function
  | [] -> Error Empty_return_item
  | [ field ] ->
      Ok (Db.Decode.map (fun value -> [ (field, value) ]) (Db.Decode.value field))
  | field :: rest ->
      row_decoder rest
      |> Result.map (fun rest_decoder ->
             Db.Decode.map
               (fun (value, rest) -> (field, value) :: rest)
               (Db.Decode.tuple2 (Db.Decode.value field) rest_decoder))

let query conn ~cypher ~params =
  match (validate_read_only cypher, return_columns cypher) with
  | Error _ as error, _ | _, (Error _ as error) -> error
  | Ok (), Ok columns -> (
      match row_decoder columns with
      | Error _ as error -> error
      | Ok decode ->
      Db.Connection.query conn
        (Db.Query.raw ~cypher ~params ~decode ())
      |> Result.map_error (fun cause -> Db_error { operation = "cypher query"; cause }))
```

## File: lib/indago/db.ml
```
module Value = Eta_ladybug.Value
module Row = Eta_ladybug.Row
module Param = Eta_ladybug.Param
module Decode = Eta_ladybug.Decode
module Expr = Eta_ladybug.Expr
module Pattern = Eta_ladybug.Pattern
module Query = Eta_ladybug.Query
module Extension = Eta_ladybug.Extension
module Database = Eta_ladybug.Database
module Connection = Eta_ladybug.Connection
module Pool = Eta_ladybug.Pool

type error =
  | Ladybug of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Schema_mismatch of string
  | Bootstrap_failed of {
      statement : string;
      cause : Eta_ladybug.error;
    }

let pp_error ppf = function
  | Ladybug { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Schema_mismatch message -> Format.pp_print_string ppf message
  | Bootstrap_failed { statement; cause } ->
      Format.fprintf ppf "bootstrap failed while running %S: %a" statement
        Eta_ladybug.pp_error cause

let show_error error = Format.asprintf "%a" pp_error error

let wrap operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Ladybug { operation; cause })

let loaded_names conn =
  Connection.loaded_extensions conn
  |> wrap "list loaded LadybugDB extensions"
  |> Result.map
       (List.map (fun (extension : Extension.loaded) ->
            String.lowercase_ascii extension.name))

let ensure_one conn loaded extension =
  let name = Extension.name extension |> String.lowercase_ascii in
  if List.exists (String.equal name) loaded then Ok ()
  else
    match Connection.install_extension conn extension with
    | Error cause ->
        Error (Ladybug { operation = "install LadybugDB extension " ^ name; cause })
    | Ok () -> (
        match Connection.load_extension conn extension with
        | Error cause ->
            Error (Ladybug { operation = "load LadybugDB extension " ^ name; cause })
        | Ok () -> Ok ())

let ensure_extensions conn extensions =
  match loaded_names conn with
  | Error _ as error -> error
  | Ok loaded ->
      List.fold_left
        (fun result extension ->
          match result with
          | Error _ as error -> error
          | Ok loaded ->
              let name = Extension.name extension |> String.lowercase_ascii in
              ensure_one conn loaded extension
              |> Result.map (fun () ->
                     if List.exists (String.equal name) loaded then loaded
                     else name :: loaded))
        (Ok loaded) extensions
      |> Result.map (fun _ -> ())

let connect_database operation path =
  match Database.open_ ~path with
  | Error cause -> Error (Ladybug { operation = operation ^ " database"; cause })
  | Ok database -> (
      match Connection.connect database with
      | Error cause -> Error (Ladybug { operation = operation ^ " connection"; cause })
      | Ok conn -> Ok conn)

let ensure_schema_extensions conn =
  ensure_extensions conn [ Extension.json; Extension.fts; Extension.vector ]

let schema_mismatch path message =
  Schema_mismatch
    (Printf.sprintf
       "schema mismatch at %s: %s; run indago rebuild to recreate derived state"
       path message)

let exec_bootstrap conn statement =
  match Connection.exec conn statement with
  | Ok () -> Ok ()
  | Error cause -> Error (Bootstrap_failed { statement; cause })

let insert_meta conn ~(embedding_config : Embedding_config.t) =
  let statement =
    "CREATE (:Meta {schema_version: $schema_version, embedding_provider: $embedding_provider, embedding_model: $embedding_model, embedding_dimensions: $embedding_dimensions, embedding_document_input_type: $embedding_document_input_type, embedding_query_input_type: $embedding_query_input_type, embedding_payload_version: $embedding_payload_version, embedding_config_hash: $embedding_config_hash})"
  in
  match
    Connection.exec
      ~params:
        [
          Param.int "schema_version" (Int64.of_int Schema.schema_version);
          Param.string "embedding_provider" embedding_config.provider;
          Param.string "embedding_model" embedding_config.model;
          Param.int "embedding_dimensions"
            (Int64.of_int embedding_config.dimensions);
          Param.string "embedding_document_input_type"
            embedding_config.document_input_type;
          Param.string "embedding_query_input_type"
            embedding_config.query_input_type;
          Param.int "embedding_payload_version"
            (Int64.of_int embedding_config.payload_version);
          Param.string "embedding_config_hash" embedding_config.hash;
        ]
      conn statement
  with
  | Ok () -> Ok ()
  | Error cause -> Error (Bootstrap_failed { statement; cause })

let bootstrap conn ~embedding_config =
  let rec run = function
    | [] -> insert_meta conn ~embedding_config
    | statement :: rest -> (
        match exec_bootstrap conn statement with
        | Ok () -> run rest
        | Error _ as error -> error)
  in
  run (Schema.ddl ~embedding_dimensions:embedding_config.dimensions)

let open_fresh ~path ~embedding_config =
  match connect_database "open fresh vault" path with
  | Error _ as error -> error
  | Ok conn -> (
      match ensure_schema_extensions conn with
      | Error _ as error -> error
      | Ok () -> bootstrap conn ~embedding_config)
      |> Result.map (fun () -> conn)

let read_meta conn =
  let query =
    Query.raw
      ~cypher:
        "MATCH (m:Meta) RETURN m.schema_version, m.embedding_provider, m.embedding_model, m.embedding_dimensions, m.embedding_document_input_type, m.embedding_query_input_type, m.embedding_payload_version, m.embedding_config_hash"
      ~decode:
        Decode.(
          tuple3
            (tuple3 (int "m.schema_version") (string "m.embedding_provider")
               (string "m.embedding_model"))
            (tuple3 (int "m.embedding_dimensions")
               (string "m.embedding_document_input_type")
               (string "m.embedding_query_input_type"))
            (tuple2 (int "m.embedding_payload_version")
               (string "m.embedding_config_hash")))
      ()
  in
  Connection.query conn query

let check_meta path ~(embedding_config : Embedding_config.t) rows =
  match rows with
  | [
   ( (schema_version, stored_provider, stored_model),
     (stored_dimensions, stored_document_input_type, stored_query_input_type),
     (stored_payload_version, stored_hash) );
  ] ->
      let expected_schema_version = Int64.of_int Schema.schema_version in
      let expected_dimensions = Int64.of_int embedding_config.dimensions in
      let expected_payload_version =
        Int64.of_int embedding_config.payload_version
      in
      if schema_version <> expected_schema_version then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored schema_version %Ld, expected %Ld"
                schema_version expected_schema_version))
      else if stored_dimensions <> expected_dimensions then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_dimensions %Ld, expected %Ld"
                stored_dimensions expected_dimensions))
      else if not (String.equal stored_provider embedding_config.provider) then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_provider %S, expected %S"
                stored_provider embedding_config.provider))
      else if not (String.equal stored_model embedding_config.model) then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_model %S, expected %S"
                stored_model embedding_config.model))
      else if
        not
          (String.equal stored_document_input_type
             embedding_config.document_input_type)
      then
        Error
          (schema_mismatch path
             (Printf.sprintf
                "stored embedding_document_input_type %S, expected %S"
                stored_document_input_type
                embedding_config.document_input_type))
      else if
        not
          (String.equal stored_query_input_type
             embedding_config.query_input_type)
      then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_query_input_type %S, expected %S"
                stored_query_input_type embedding_config.query_input_type))
      else if stored_payload_version <> expected_payload_version then
        Error
          (schema_mismatch path
             (Printf.sprintf "stored embedding_payload_version %Ld, expected %Ld"
                stored_payload_version expected_payload_version))
      else if not (String.equal stored_hash embedding_config.hash) then
        Error
          (schema_mismatch path
             "stored embedding_config_hash differs from current embedding config")
      else Ok ()
  | [] -> Error (schema_mismatch path "missing Meta row")
  | _ -> Error (schema_mismatch path "multiple Meta rows")

let json_int64 value =
  let min_int64 = Int64.of_int min_int in
  let max_int64 = Int64.of_int max_int in
  if Int64.compare value min_int64 >= 0 && Int64.compare value max_int64 <= 0
  then Output.Json.Int (Int64.to_int value)
  else Output.Json.String (Int64.to_string value)

let rec value_to_json = function
  | Value.Null -> Output.Json.Null
  | Value.Bool value -> Output.Json.Bool value
  | Value.Int value -> json_int64 value
  | Value.Float value -> Output.Json.Float value
  | Value.String value -> Output.Json.String value
  | Value.List values -> Output.Json.List (List.map value_to_json values)
  | Value.Map fields | Value.Struct fields ->
      Output.Json.Object (List.map (fun (key, value) -> (key, value_to_json value)) fields)
  | Value.Node node ->
      Output.Json.Object
        [
          ("id", (match node.Value.id with None -> Output.Json.Null | Some id -> json_int64 id));
          ("labels", Output.Json.List (List.map (fun label -> Output.Json.String label) node.Value.labels));
          ("properties", Output.Json.Object (List.map (fun (key, value) -> (key, value_to_json value)) node.Value.properties));
        ]
  | Value.Rel rel ->
      Output.Json.Object
        [
          ("id", (match rel.Value.id with None -> Output.Json.Null | Some id -> json_int64 id));
          ("src", (match rel.Value.src with None -> Output.Json.Null | Some id -> json_int64 id));
          ("dst", (match rel.Value.dst with None -> Output.Json.Null | Some id -> json_int64 id));
          ("label", (match rel.Value.label with None -> Output.Json.Null | Some label -> Output.Json.String label));
          ("properties", Output.Json.Object (List.map (fun (key, value) -> (key, value_to_json value)) rel.Value.properties));
        ]
  | Value.Path path ->
      Output.Json.Object
        [
          ("nodes", Output.Json.List (List.map (fun node -> value_to_json (Value.Node node)) path.Value.nodes));
          ("rels", Output.Json.List (List.map (fun rel -> value_to_json (Value.Rel rel)) path.Value.rels));
        ]

let quote_float value =
  if Float.is_finite value then
    let text = Printf.sprintf "%.17g" value in
    if String.contains text '.' || String.contains text 'e' || String.contains text 'E'
    then Ok text
    else Ok (text ^ ".0")
  else Error "vector contains non-finite float"

let vector_literal values =
  let rec loop acc = function
    | [] -> Ok ("[" ^ String.concat ", " (List.rev acc) ^ "]")
    | value :: rest -> (
        match quote_float value with
        | Ok text -> loop (text :: acc) rest
        | Error _ as error -> error)
  in
  loop [] values

let open_vault ~path ~embedding_config =
  match connect_database "open vault" path with
  | Error _ as error -> error
  | Ok conn -> (
      match ensure_schema_extensions conn with
      | Error _ as error -> error
      | Ok () -> (
          match read_meta conn with
          | Error cause -> Error (Ladybug { operation = "read Meta row"; cause })
          | Ok rows -> check_meta path ~embedding_config rows))
      |> Result.map (fun () -> conn)
```

## File: lib/indago/parser.ml
```
type line = Parser_line.t = {
  text : string;
  start_offset : int;
  end_offset : int;
}

let pos start_offset end_offset = Position.unsafe_make ~start_offset ~end_offset
let block ?block_id position value : Ast.block = { Ast.position; block_id; value }
let inline position value : Ast.inline = { Ast.position; value }
let line_text_without_newline = Parser_line.text_without_newline
let lines = Parser_line.split
let is_blank = Parser_line.is_blank

let parse_inlines = Parser_inline.parse
let extract_trailing_block_id = Parser_inline.extract_trailing_block_id

let atx_heading line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec indent i = if i < len && text.[i] = ' ' then indent (i + 1) else i in
  let indent = indent 0 in
  if indent > 3 then None
  else
    let rec hashes i = if i < len && text.[i] = '#' then hashes (i + 1) else i in
    let stop = hashes indent in
    let level = stop - indent in
    if level < 1 || level > 6 then None
    else if stop < len && text.[stop] <> ' ' && text.[stop] <> '\t' then None
    else
      let content_start =
        if stop < len && (text.[stop] = ' ' || text.[stop] = '\t') then stop + 1 else stop
      in
      let raw_content = String.sub text content_start (len - content_start) in
      let rec strip_closing_hashes text =
        let trimmed = String.trim text in
        let len = String.length trimmed in
        let rec hashes i =
          if i >= 0 && trimmed.[i] = '#' then hashes (i - 1) else i
        in
        let before_hashes = hashes (len - 1) in
        if before_hashes < 0 && len > 0 then ""
        else if before_hashes >= 0 && before_hashes + 1 < len
           && (trimmed.[before_hashes] = ' ' || trimmed.[before_hashes] = '\t')
        then String.sub trimmed 0 before_hashes |> String.trim
        else trimmed
      in
      let content = strip_closing_hashes raw_content in
      Some (level, content_start, content)

let is_thematic line =
  let text = line_text_without_newline line.text |> String.trim in
  let len = String.length text in
  len >= 3
  &&
  let ch = text.[0] in
  (ch = '-' || ch = '*' || ch = '_')
  && String.for_all (fun c -> c = ch || c = ' ') text

let setext_marker line =
  let text = line_text_without_newline line.text |> String.trim in
  let len = String.length text in
  if len = 0 then None
  else
    let ch = text.[0] in
    if (ch = '=' || ch = '-') && String.for_all (fun c -> c = ch || c = ' ') text
    then Some (if ch = '=' then 1 else 2)
    else None

let fence_marker text =
  let raw = line_text_without_newline text in
  let len = String.length raw in
  let rec count_indent index =
    if index < len && raw.[index] = ' ' then count_indent (index + 1) else index
  in
  let indent = count_indent 0 in
  if indent <= 3 && len - indent >= 3 then
    let text = String.sub raw indent (len - indent) in
    let ch = text.[0] in
    if ch = '`' || ch = '~' then
      let rec finish index =
        if index < String.length text && Char.equal text.[index] ch then
          finish (index + 1)
        else index
      in
      let stop = finish 0 in
      if stop >= 3 then
        Some
          ( String.sub text 0 stop,
            String.sub text stop (String.length text - stop) |> String.trim )
      else None
    else None
  else None

let code_kind info contents =
  let info = Option.value ~default:"" info |> String.lowercase_ascii in
  let lower_contents = String.lowercase_ascii contents in
  if String.starts_with ~prefix:"mermaid" info then Ast.Mermaid
  else if String.starts_with ~prefix:"math" info then Math
  else if
    String_util.contains_substring ~needle:"excalidraw" info
    || String_util.contains_substring ~needle:"excalidraw" lower_contents
  then Excalidraw
  else Generic

let strip_quote text =
  let text = line_text_without_newline text in
  let len = String.length text in
  let rec indent index =
    if index < len && index < 3 && text.[index] = ' ' then indent (index + 1)
    else index
  in
  let start = indent 0 in
  if start < len && text.[start] = '>' then
    let content_start =
      if start + 1 < len && text.[start + 1] = ' ' then start + 2 else start + 1
    in
    String.sub text content_start (len - content_start)
  else text

let quoted_line line =
  let text = line_text_without_newline line.text in
  let len = String.length text in
  let rec indent index =
    if index < len && index < 3 && text.[index] = ' ' then indent (index + 1)
    else index
  in
  let start = indent 0 in
  if start < len && text.[start] = '>' then
    let content_start =
      if start + 1 < len && text.[start + 1] = ' ' then start + 2 else start + 1
    in
    Some
      {
        text = String.sub line.text content_start (String.length line.text - content_start);
        start_offset = line.start_offset + content_start;
        end_offset = line.end_offset;
      }
  else None

let html_block_closer opening =
  let opening = String.trim opening |> String.lowercase_ascii in
  if String.starts_with ~prefix:"<!--" opening then Some "-->"
  else if String.starts_with ~prefix:"<?" opening then Some "?>"
  else if String.starts_with ~prefix:"<!" opening then Some ">"
  else
    let paired =
      [ "script"; "pre"; "style"; "div"; "table"; "section"; "article"; "nav" ]
    in
    paired
    |> List.find_map (fun tag ->
           let prefix = "<" ^ tag in
           let prefix_len = String.length prefix in
           if String.starts_with ~prefix opening
              && (String.length opening = prefix_len
                 || match opening.[prefix_len] with
                    | ' ' | '\t' | '>' -> true
                    | _ -> false)
           then Some ("</" ^ tag ^ ">")
           else None)

let is_html_block_start text = html_block_closer text <> None

let fence_closes ~opening closing =
  String.length closing >= String.length opening
  && String.length closing > 0
  && String.for_all (Char.equal opening.[0]) closing

let list_marker text =
  let text = line_text_without_newline text in
  let rec leading_spaces index =
    if index < String.length text && text.[index] = ' ' then leading_spaces (index + 1)
    else index
  in
  let indent = leading_spaces 0 in
  if String.length text >= indent + 2 then
    let marker = text.[indent] in
    if
      (marker = '-' || marker = '*' || marker = '+')
      && text.[indent + 1] = ' '
    then Some (indent, String.make 1 marker, indent + 2)
    else
      let rec digits index =
        if index < String.length text then
          match text.[index] with
          | '0' .. '9' -> digits (index + 1)
          | _ -> index
        else index
      in
      let stop = digits indent in
      if stop > indent && stop + 1 < String.length text
         && (text.[stop] = '.' || text.[stop] = ')')
         && text.[stop + 1] = ' '
      then Some (indent, String.sub text indent (stop - indent + 1), stop + 2)
      else None
  else None

let setext_heading_candidate line =
  (not (is_blank line))
  && atx_heading line = None
  && (not (is_thematic line))
  && fence_marker line.text = None
  && list_marker line.text = None
  && (not (String.starts_with ~prefix:">" (String.trim (line_text_without_newline line.text))))
  && (not (String.starts_with ~prefix:"<" (String.trim (line_text_without_newline line.text))))

let indented_code_line line =
  let text = line_text_without_newline line.text in
  if String.length text >= 4 && String.sub text 0 4 = "    " then
    Some (String.sub text 4 (String.length text - 4))
  else None

let leading_spaces text =
  let text = line_text_without_newline text in
  let rec loop index =
    if index < String.length text && text.[index] = ' ' then loop (index + 1)
    else index
  in
  loop 0

let task_prefix text =
  if String.length text >= 4 && text.[0] = '[' && text.[2] = ']' && text.[3] = ' ' then
    match text.[1] with
    | ' ' -> (Some false, String.sub text 4 (String.length text - 4), 4)
    | 'x' | 'X' -> (Some true, String.sub text 4 (String.length text - 4), 4)
    | _ -> (None, text, 0)
  else (None, text, 0)

let reference_definition = Parser_reference.definition
let collect_references = Parser_reference.collect

let rec parse_blocks ~references acc = function
  | [] -> List.rev acc
  | line :: rest when is_blank line -> parse_blocks ~references acc rest
  | line :: rest when reference_definition line <> None ->
      parse_blocks ~references acc rest
  | line :: marker :: rest
    when setext_heading_candidate line && setext_marker marker <> None ->
      (match setext_marker marker with
      | None -> parse_non_heading ~references acc line (marker :: rest)
      | Some level ->
          let text = line_text_without_newline line.text in
          let content, block_id =
            parse_inlines ~references ~base:line.start_offset text
            |> extract_trailing_block_id
          in
          let value = Ast.Heading { level; content } in
          parse_blocks ~references
            (block ?block_id (pos line.start_offset marker.end_offset) value :: acc)
            rest)
  | line :: rest -> (
      match atx_heading line with
      | Some (level, content_start, content) ->
          let content, block_id =
            parse_inlines ~references ~base:(line.start_offset + content_start) content
            |> extract_trailing_block_id
          in
          let value =
            Ast.Heading
              { level; content }
          in
          parse_blocks ~references (block ?block_id (pos line.start_offset line.end_offset) value :: acc) rest
      | None when is_thematic line ->
          parse_blocks ~references (block (pos line.start_offset line.end_offset) Ast.Thematic_break :: acc) rest
      | None -> parse_non_heading ~references acc line rest)

and parse_non_heading ~references acc line rest =
  let text = line_text_without_newline line.text in
  match fence_marker line.text with
  | Some (fence, info_text) ->
      let rec collect contents = function
        | [] ->
            let end_offset =
              match contents with last :: _ -> last.end_offset | [] -> line.end_offset
            in
            (List.rev contents, [], end_offset)
        | next :: rest -> (
            match fence_marker next.text with
            | Some (closing, trailing) when trailing = "" && fence_closes ~opening:fence closing ->
                (List.rev contents, rest, next.end_offset)
            | _ -> collect (next :: contents) rest)
      in
      let content_lines, rest, end_offset = collect [] rest in
      let contents = String.concat "" (List.map (fun line -> line.text) content_lines) in
      let info = if info_text = "" then None else Some info_text in
      let value = Ast.Code_block { fence; info; contents; kind = code_kind info contents } in
      parse_blocks ~references (block (pos line.start_offset end_offset) value :: acc) rest
  | None when indented_code_line line <> None -> parse_indented_code ~references acc line rest
  | None when String.trim text = "$$" ->
      let rec collect contents = function
        | [] ->
            let end_offset =
              match contents with last :: _ -> last.end_offset | [] -> line.end_offset
            in
            (List.rev contents, [], end_offset)
        | next :: rest ->
            if String.trim (line_text_without_newline next.text) = "$$" then
              (List.rev contents, rest, next.end_offset)
            else collect (next :: contents) rest
      in
      let content_lines, rest, end_offset = collect [] rest in
      let contents = String.concat "" (List.map (fun line -> line.text) content_lines) in
      parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Math_block contents) :: acc) rest
  | None when String.starts_with ~prefix:"> [!" (String.trim text) ->
      parse_callout ~references acc line rest
  | None when String.starts_with ~prefix:">" (String.trim text) ->
      parse_block_quote ~references acc line rest
  | None when String.starts_with ~prefix:"<" (String.trim text) && is_html_block_start text ->
      parse_html_block ~references acc line rest
  | None when String.starts_with ~prefix:"[^" text -> parse_footnote_or_paragraph ~references acc line rest
  | None -> (
      match list_marker line.text with
      | Some _ -> parse_list ~references acc line rest
      | None -> parse_paragraph ~references acc line rest)

and collect_quoted first rest =
  let rec collect quoted = function
    | next :: rest when String.starts_with ~prefix:">" (String.trim next.text) ->
        collect (next :: quoted) rest
    | rest -> (List.rev quoted, rest)
  in
  collect [ first ] rest

and parse_callout ~references acc line rest =
  let quoted, rest = collect_quoted line rest in
  match quoted_line line with
  | None -> parse_block_quote ~references acc line rest
  | Some first_line -> (
      let first = line_text_without_newline first_line.text in
      match String.index_opt first ']' with
      | None -> parse_block_quote ~references acc line rest
      | Some close ->
          let kind =
            if close > 2 then String.sub first 2 (close - 2) |> String.lowercase_ascii else ""
          in
          let title_start =
            let rec skip index =
              if index < String.length first
                 && (first.[index] = ' ' || first.[index] = '\t')
              then skip (index + 1)
              else index
            in
            skip (close + 1)
          in
          let title =
            if title_start < String.length first then
              String.sub first title_start (String.length first - title_start)
            else ""
          in
          let contents =
            match quoted with
            | _first :: rest -> List.filter_map quoted_line rest |> parse_blocks ~references []
            | [] -> []
          in
          let end_offset =
            match List.rev quoted with last :: _ -> last.end_offset | [] -> line.end_offset
          in
          let value =
            Ast.Callout
              {
                kind;
                title =
                  parse_inlines ~references
                    ~base:(first_line.start_offset + title_start)
                    title;
                contents;
              }
          in
          parse_blocks ~references (block (pos line.start_offset end_offset) value :: acc) rest)

and parse_block_quote ~references acc line rest =
  let quoted, rest = collect_quoted line rest in
  let contents =
    quoted
    |> List.filter_map quoted_line
    |> parse_blocks ~references []
  in
  let end_offset =
    match List.rev quoted with last :: _ -> last.end_offset | [] -> line.end_offset
  in
  parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Block_quote contents) :: acc) rest

and parse_html_block ~references acc line rest =
  let first_text = line_text_without_newline line.text in
  let closer = html_block_closer first_text in
  let rec collect_until_close lines = function
    | [] -> (List.rev lines, [])
    | next :: tail ->
        let text = line_text_without_newline next.text |> String.lowercase_ascii in
        let lines = next :: lines in
        if
          match closer with
          | None -> false
          | Some closer -> String_util.contains_substring ~needle:closer text
        then (List.rev lines, tail)
        else collect_until_close lines tail
  in
  let rec collect_until_blank lines = function
    | next :: tail when not (is_blank next) -> collect_until_blank (next :: lines) tail
    | rest -> (List.rev lines, rest)
  in
  let html_lines, rest =
    if
      match closer with
      | Some closer ->
          String_util.contains_substring ~needle:closer
            (String.lowercase_ascii first_text)
      | None -> false
    then ([ line ], rest)
    else
      match closer with
      | Some _ -> collect_until_close [ line ] rest
      | None -> collect_until_blank [ line ] rest
  in
  let contents =
    html_lines
    |> List.map (fun line -> line_text_without_newline line.text)
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev html_lines with last :: _ -> last.end_offset | [] -> line.start_offset
  in
  parse_blocks ~references (block (pos line.start_offset end_offset) (Ast.Html_block contents) :: acc) rest

and parse_footnote_or_paragraph ~references acc line rest =
  let text = line_text_without_newline line.text in
  match String.index_opt text ']' with
  | Some close when close + 1 < String.length text && text.[close + 1] = ':' ->
      let label = String.sub text 2 (close - 2) in
      let content_start = close + 2 in
      let first_content =
        String.sub text content_start (String.length text - content_start) |> String.trim
      in
      let rec collect lines = function
        | next :: tail -> (
            match indented_code_line next with
            | Some _ -> collect (next :: lines) tail
            | None -> (List.rev lines, next :: tail))
        | [] -> (List.rev lines, [])
      in
      let continuation_lines, rest = collect [] rest in
      let continuation = List.filter_map indented_code_line continuation_lines in
      let content = String.concat "\n" (first_content :: continuation) in
      let end_offset =
        match List.rev continuation_lines with
        | [] -> line.end_offset
        | last :: _ -> last.end_offset
      in
      let value =
        Ast.Footnote_def
          { label; content = parse_inlines ~references ~base:(line.start_offset + content_start) content }
      in
      parse_blocks ~references (block (pos line.start_offset end_offset) value :: acc) rest
  | _ -> parse_paragraph ~references acc line rest

and parse_indented_code ~references acc line rest =
  let rec has_following_indented_code = function
    | [] -> false
    | next :: tail when is_blank next -> has_following_indented_code tail
    | next :: _ -> indented_code_line next <> None
  in
  let rec collect lines = function
    | next :: tail when indented_code_line next <> None -> collect (next :: lines) tail
    | next :: tail when is_blank next && has_following_indented_code tail ->
        collect (next :: lines) tail
    | rest -> (List.rev lines, rest)
  in
  let code_lines, rest = collect [ line ] rest in
  let contents =
    code_lines
    |> List.map (fun line ->
           match indented_code_line line with
           | Some text -> text
           | None -> "")
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev code_lines with last :: _ -> last.end_offset | [] -> line.end_offset
  in
  parse_blocks ~references
    (block (pos line.start_offset end_offset) (Ast.Indented_code_block contents) :: acc)
    rest

and parse_list ~references acc line rest =
  let rec item_end (item : Ast.list_item) =
    let end_offsets =
      Position.end_offset item.position
      :: List.map item_end item.Ast.children
      @ List.map (fun (block : Ast.block) -> Position.end_offset block.position) item.blocks
    in
    List.fold_left max 0 end_offsets
  in
  let strip_list_continuation indent line =
    let text = line_text_without_newline line.text in
    let line_indent = leading_spaces line.text in
    let strip =
      if line_indent >= indent + 4 then indent else min (indent + 2) line_indent
    in
    {
      line with
      text = String.sub text strip (String.length text - strip);
      start_offset = line.start_offset + strip;
    }
  in
  let block_continuation indent line =
    let stripped = strip_list_continuation indent line in
    let text = line_text_without_newline stripped.text in
    let line_indent = leading_spaces line.text in
    String.starts_with ~prefix:">" (String.trim text)
    || fence_marker text <> None
    || line_indent >= indent + 4
  in
  let collect_block_continuation indent first rest =
    let rec collect acc = function
      | next :: tail -> (
          match list_marker next.text with
          | Some (item_indent, _, _) when item_indent <= indent ->
              (List.rev acc, next :: tail)
          | _ when is_blank next || leading_spaces next.text > indent ->
              collect (strip_list_continuation indent next :: acc) tail
          | _ -> (List.rev acc, next :: tail))
      | [] -> (List.rev acc, [])
    in
    let lines, rest = collect [ strip_list_continuation indent first ] rest in
    (parse_blocks ~references [] lines, rest)
  in
  let append_continuation parent line continuation_start =
    let line_text = line_text_without_newline line.text in
    let text =
      String.sub line_text continuation_start
        (String.length line_text - continuation_start)
      |> String.trim
    in
    let continuation =
      parse_inlines ~references ~base:(line.start_offset + continuation_start) text
    in
    let content =
      parent.Ast.content
      @ [ inline (pos line.start_offset line.start_offset) Ast.Soft_break ]
      @ continuation
    in
    {
      parent with
      Ast.content;
      position =
        pos (Position.start_offset parent.position) line.end_offset;
    }
  in
  let rec parse_items indent items = function
    | next :: rest -> (
        match list_marker next.text with
        | Some (item_indent, _, _) when item_indent < indent ->
            (List.rev items, next :: rest)
        | Some (item_indent, _, _) when item_indent > indent -> (
            match items with
            | [] -> (List.rev items, next :: rest)
            | (parent : Ast.list_item) :: parents ->
                let children, rest = parse_items item_indent [] (next :: rest) in
                let end_offset =
                  match List.rev children with
                  | [] -> Position.end_offset parent.position
                  | child :: _ -> item_end child
                in
                let parent =
                  {
                    parent with
                    Ast.children;
                    position =
                      pos (Position.start_offset parent.position) end_offset;
                  }
                in
                parse_items indent (parent :: parents) rest)
        | Some (item_indent, marker, content_start) when item_indent = indent ->
            let line_text = line_text_without_newline next.text in
            let raw = String.sub line_text content_start (String.length line_text - content_start) in
            let checked, content, task_len = task_prefix raw in
            let content, block_id =
              parse_inlines ~references ~base:(next.start_offset + content_start + task_len) content
              |> extract_trailing_block_id
            in
            let item =
              {
                Ast.position = pos next.start_offset next.end_offset;
                marker;
                checked;
                block_id;
                content;
                children = [];
                blocks = [];
              }
            in
            parse_items indent (item :: items) rest
        | Some (_, _, _) -> (List.rev items, next :: rest)
        | None ->
            let line_indent = leading_spaces next.text in
            if is_blank next then
              match items with
              | [] -> (List.rev items, next :: rest)
              | parent :: parents -> (
                  match rest with
                  | following :: _ when leading_spaces following.text > indent ->
                      let blocks, rest =
                        collect_block_continuation indent next rest
                      in
                      let parent =
                        {
                          parent with
                          Ast.blocks = parent.blocks @ blocks;
                          position =
                            pos (Position.start_offset parent.position)
                              (item_end
                                 { parent with blocks = parent.blocks @ blocks });
                        }
                      in
                      parse_items indent (parent :: parents) rest
                  | _ -> (List.rev items, next :: rest))
            else if line_indent > indent then
              match items with
              | [] -> (List.rev items, next :: rest)
              | parent :: parents ->
                  if block_continuation indent next then
                    let blocks, rest = collect_block_continuation indent next rest in
                    let parent =
                      {
                        parent with
                        Ast.blocks = parent.blocks @ blocks;
                        position =
                          pos (Position.start_offset parent.position)
                            (item_end { parent with blocks = parent.blocks @ blocks });
                      }
                    in
                    parse_items indent (parent :: parents) rest
                  else
                    let parent =
                      append_continuation parent next
                        (min (indent + 2)
                           (String.length (line_text_without_newline next.text)))
                    in
                    parse_items indent (parent :: parents) rest
            else (List.rev items, next :: rest))
    | [] -> (List.rev items, [])
  in
  let initial_indent =
    match list_marker line.text with
    | Some (indent, _, _) -> indent
    | None -> 0
  in
  let items, rest = parse_items initial_indent [] (line :: rest) in
  let position =
    match (items, List.rev items) with
    | first :: _, last :: _ ->
        pos (Position.start_offset first.position) (item_end last)
    | _ -> pos line.start_offset line.end_offset
  in
  parse_blocks ~references (block position (Ast.List items) :: acc) rest

and parse_paragraph ~references acc first rest =
  (* Pipe-table syntax intentionally remains paragraph text until Indago has a
     table AST variant; indexing must not infer unsupported table structure. *)
  let rec collect paragraph_lines = function
    | next :: tail
      when (not (is_blank next))
           && atx_heading next = None
           && (not (is_thematic next))
           && setext_marker next = None
           && fence_marker next.text = None
           && (not (String.starts_with ~prefix:">" (String.trim (line_text_without_newline next.text))))
           && list_marker next.text = None ->
        collect (next :: paragraph_lines) tail
    | rest -> (List.rev paragraph_lines, rest)
  in
  let paragraph_lines, rest = collect [ first ] rest in
  let text =
    paragraph_lines
    |> List.map (fun line -> line_text_without_newline line.text)
    |> String.concat "\n"
  in
  let end_offset =
    match List.rev paragraph_lines with last :: _ -> last.end_offset | [] -> first.end_offset
  in
  let inlines, block_id =
    parse_inlines ~references ~base:first.start_offset text |> extract_trailing_block_id
  in
  let value = Ast.Paragraph inlines in
  parse_blocks ~references (block ?block_id (pos first.start_offset end_offset) value :: acc) rest

let parse_frontmatter source source_lines =
  match source_lines with
  | first :: rest when line_text_without_newline first.text = "---" ->
      let rec find_close raw_lines = function
        | [] -> Ok (None, 0, source_lines)
        | line :: tail when line_text_without_newline line.text = "---" ->
            let raw = String.concat "" (List.map (fun line -> line.text) (List.rev raw_lines)) in
            let start_offset = first.end_offset in
            Frontmatter.parse ~source ~start_offset ~raw
            |> Result.map (fun frontmatter -> (Some frontmatter, line.end_offset, tail))
        | line :: tail -> find_close (line :: raw_lines) tail
      in
      find_close [] rest
  | _ -> Ok (None, 0, source_lines)

let parse source =
  let source_lines = lines source in
  match parse_frontmatter source source_lines with
  | Error _ as error -> error
  | Ok (frontmatter, body_start, body_lines) ->
      let references = collect_references body_lines in
      let blocks = parse_blocks ~references [] body_lines in
      Ok { Ast.position = pos 0 (String.length source); frontmatter; body_start; references; blocks }
```

## File: lib/indago/indago.ml
```
module Position = Position
module Parse_error = Parse_error
module Ast = Ast
module Document = Document
module Frontmatter = Frontmatter
module Parser = Parser
module Emitter = Emitter
module Output = Output
module Json_view = Json_view
module Config = Config
module Embedding_config = Embedding_config
module Embedding = Embedding
module Vault = Vault
module Note = Note
module Db = Db
module Schema = Schema
module Indexer = Indexer
module Query_embed = Query_embed
module Search = Search
module Graph_query = Graph_query
module Health = Health
module Cypher = Cypher

module Private = struct
  module Slug = Slug
  module Indexer_sections = Indexer_sections
  module Indexer_link_resolver = Indexer_link_resolver
  module Indexer_embedding_queue = Indexer_embedding_queue
end
```

## File: lib/indago/indago.mli
```
(** Indago — markdown parser and query engine for linked notes. *)

module Position = Position
module Parse_error = Parse_error
module Ast = Ast
module Document = Document
module Frontmatter = Frontmatter
module Parser = Parser
module Emitter = Emitter
module Output = Output
module Json_view = Json_view
module Config = Config
module Embedding_config = Embedding_config
module Embedding = Embedding
module Vault = Vault
module Note = Note
module Db = Db
module Schema = Schema
module Indexer = Indexer
module Query_embed = Query_embed
module Search = Search
module Graph_query = Graph_query
module Health = Health
module Cypher = Cypher

module Private : sig
  module Slug = Slug
  module Indexer_sections = Indexer_sections
  module Indexer_link_resolver = Indexer_link_resolver
  module Indexer_embedding_queue = Indexer_embedding_queue
end
```

## File: lib/indago/indexer.mli
```
type error =
  | File_error of string
  | Parse_error of Parse_error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Embedding_error of string
  | Duplicate_note_id of {
      id : string;
      existing_relative : string;
      new_relative : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

val pp_error : Format.formatter -> error -> unit

type summary = {
  files_scanned : int;
  files_indexed : int;
  files_skipped : int;
  files_failed : int;
}

type embedding_summary = {
  sections_scanned : int;
  sections_embedded : int;
  sections_skipped : int;
  sections_failed : int;
}

type embedding_provider = {
  model_id : string;
  dimensions : int;
  config_hash : string;
  embed : string list -> (float list list, error) Eta.Effect.t;
}

val index_file : Db.Connection.t -> vault_root:string -> path:string -> (unit, error) Eta.Effect.t
val index_vault : Db.Connection.t -> vault:Vault.t -> force:bool -> (summary, error) Eta.Effect.t
val embed_pending :
  Db.Connection.t ->
  vault_root:string ->
  embedding_provider ->
  ?batch_size:int ->
  unit ->
  (embedding_summary, error) Eta.Effect.t

val openrouter_embedding_provider :
  Eta_http.Client.t ->
  api_key:Eta_ai.api_key ->
  model_id:string ->
  dimensions:int ->
  embedding_provider
```

## File: lib/indago/output.ml
```
module Json = struct
  (* Indago keeps this small JSON type as an output boundary so parser, indexer,
     and CLI code do not expose Yojson constructors as public API. *)
  type t =
    | Null
    | Bool of bool
    | Int of int
    | Float of float
    | String of string
    | List of t list
    | Object of (string * t) list

  let rec to_yojson = function
    | Null -> `Null
    | Bool value -> `Bool value
    | Int value -> `Int value
    | Float value -> `Float value
    | String value -> `String value
    | List values -> `List (List.map to_yojson values)
    | Object fields ->
        `Assoc (List.map (fun (key, value) -> (key, to_yojson value)) fields)

  let to_string ?(pretty = false) value =
    if pretty then Yojson.Safe.pretty_to_string (to_yojson value)
    else Yojson.Safe.to_string (to_yojson value)

  let rec of_yojson = function
    | `Null -> Null
    | `Bool value -> Bool value
    | `Int value -> Int value
    | `Intlit value | `String value -> String value
    | `Float value -> Float value
    | `List values -> List (List.map of_yojson values)
    | `Assoc fields ->
        Object (List.map (fun (key, value) -> (key, of_yojson value)) fields)
    | `Tuple values -> List (List.map of_yojson values)
    | `Variant (name, value) ->
        let fields =
          match value with
          | None -> [ ("tag", String name) ]
          | Some value -> [ ("tag", String name); ("value", of_yojson value) ]
        in
        Object fields

  let parse text =
    try Ok (Yojson.Basic.from_string text |> of_yojson)
    with Yojson.Json_error message -> Error message
end

module Tty = struct
  let stdout_is_tty () = Unix.isatty Unix.stdout
end

module Mode = struct
  type t = Pretty | Compact

  let resolve ~json ~pretty () =
    match (json, pretty) with
    (* The CLI validates flag conflicts before reaching this pure resolver.
       Pretty wins here so direct library callers get readable output. *)
    | Some true, Some true -> Pretty
    | Some true, _ -> Compact
    | _, Some true -> Pretty
    | Some false, Some false | Some false, None | None, Some false | None, None
      ->
        if Tty.stdout_is_tty () then Pretty else Compact
end

module Stderr = struct
  let timestamp () =
    let open Unix in
    let tm = gettimeofday () in
    let secs = floor tm in
    let millis = int_of_float ((tm -. secs) *. 1000.) in
    let time = gmtime secs in
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ"
      (time.tm_year + 1900) (time.tm_mon + 1) time.tm_mday
      time.tm_hour time.tm_min time.tm_sec millis

  let emit level message =
    let record =
      Json.Object
        [
          ("level", String level);
          ("message", String message);
          ("timestamp", String (timestamp ()));
        ]
    in
    prerr_endline (Json.to_string record)

  let warn message = emit "warn" message
  let error message = emit "error" message
end

module Exit = struct
  type t = Ok | Usage_error | Internal_error

  let code = function
    | Ok -> 0
    | Usage_error -> 64
    | Internal_error -> 70

  let exit_with status = Stdlib.exit (code status)
end
```

## File: lib/indago/search.ml
```
type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string
  | Schema_error of string

type hit = {
  section_id : string;
  note_id : string;
  note_title : string;
  note_path : string;
  heading : string;
  heading_breadcrumb : string;
  byte_start : int;
  byte_end : int;
  backlinks : (string * string) list;
}

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Invalid_value message | Schema_error message ->
      Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let vector_literal vector =
  match Db.vector_literal (Array.to_list vector) with
  | Ok value -> Ok value
  | Error message -> Error (Invalid_value message)

let embedding_meta conn =
  let query =
    Db.Query.raw
      ~cypher:"MATCH (m:Meta) RETURN m.embedding_dimensions, m.embedding_config_hash"
      ~decode:
        Db.Decode.(
          tuple2 (int "m.embedding_dimensions")
            (string "m.embedding_config_hash"))
      ()
  in
  match Db.Connection.query conn query |> db "read Meta embedding config" with
  | Error _ as error -> error
  | Ok [ (dimensions, config_hash) ] -> Ok (Int64.to_int dimensions, config_hash)
  | Ok [] -> Error (Schema_error "missing Meta row; delete .indago/ and re-init")
  | Ok _ -> Error (Schema_error "multiple Meta rows; delete .indago/ and re-init")

let query_separator = function
  | ' ' | '\t' | '\n' | '\r' -> true
  | _ -> false

let bm25_query_text query =
  let query = String.trim query in
  if query = "" then Ok None
  else if
    String.exists
      (fun ch -> Char.code ch < 0x20 && not (query_separator ch))
      query
  then
    Error (Invalid_value "BM25 query must not contain control characters")
  else
    let quote_token token =
      let buffer = Buffer.create (String.length token + 2) in
      Buffer.add_char buffer '"';
      String.iter
        (function
          | '"' -> Buffer.add_string buffer "\\\""
          | '\\' -> Buffer.add_string buffer "\\\\"
          | char -> Buffer.add_char buffer char)
        token;
      Buffer.add_char buffer '"';
      Buffer.contents buffer
    in
    query
    |> String.split_on_char ' '
    |> List.concat_map (String.split_on_char '\t')
    |> List.concat_map (String.split_on_char '\n')
    |> List.concat_map (String.split_on_char '\r')
    |> List.map String.trim
    |> List.filter (( <> ) "")
    |> List.map quote_token
    |> String.concat " "
    |> fun query -> Ok (Some query)

let bm25 conn ~query ~top_k =
  if top_k <= 0 then Ok []
  else match bm25_query_text query with
  | Error _ as error -> error
  | Ok None -> Ok []
  | Ok (Some query) ->
    let cypher =
      "CALL QUERY_FTS_INDEX('Section', 'fts_section_text', $query) RETURN node.id, score ORDER BY score DESC, node.id ASC LIMIT $top_k"
    in
    let params =
      [
        Db.Param.string "query" query;
        Db.Param.int "top_k" (Int64.of_int top_k);
      ]
    in
    let fts =
      Db.Connection.query conn
        (Db.Query.raw ~cypher ~params
           ~decode:Db.Decode.(tuple2 (string "node.id") (float "score"))
           ())
      |> db "query Section BM25 index"
    in
    match fts with
    | Error (Db_error { cause = Eta_ladybug.Driver_error { message; _ }; _ })
      when String_util.contains_substring ~needle:"fts_section_text" message ->
        Error (Schema_error "query Section BM25 index failed; expected indexes from inv-i7bj")
    | Error _ as error -> error
    | Ok rows -> Ok rows

let check_embedding_config conn ~(embedding_config : Embedding_config.t) =
  match embedding_meta conn with
  | Error _ as error -> error
  | Ok (_, stored_config_hash) ->
      if not (String.equal stored_config_hash embedding_config.hash) then
        Error
          (Schema_error
             "embedding config changed since this vault was indexed; run indago rebuild")
      else
        let query =
          Db.Query.raw
            ~cypher:"MATCH (s:Section) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.embedding_config_hash"
            ~decode:Db.Decode.(value "s.embedding_config_hash")
            ()
        in
        match
          Db.Connection.query conn query |> db "read Section embedding coverage"
        with
        | Error _ as error -> error
        | Ok hashes
          when List.for_all
                 (function
                   | Db.Value.String hash ->
                       String.equal hash embedding_config.hash
                   | _ -> false)
                 hashes ->
            Ok ()
        | Ok _ ->
            Error
              (Schema_error
                 "section embeddings are missing or stale; run indago rebuild")

let vector conn ~(embedding_config : Embedding_config.t) ~query_vec ~top_k =
  if top_k <= 0 then Ok []
  else
    match embedding_meta conn with
    | Error _ as error -> error
    | Ok (dimensions, stored_config_hash) ->
        if Array.length query_vec <> dimensions then
          Error
            (Invalid_value
               (Printf.sprintf
                  "query vector dimension mismatch: got %d, expected %d"
                  (Array.length query_vec) dimensions))
        else
          match check_embedding_config conn ~embedding_config with
          | Error _ as error -> error
          | Ok () -> (
              match vector_literal query_vec with
              | Error _ as error -> error
              | Ok literal ->
                  (* DuckDB's hnsw extension requires a literal vector argument in
                     CALL QUERY_VECTOR_INDEX; it does not support $param placeholders.
                     This is the one remaining string-concatenated Cypher in Indago.
                     If LadybugDB ever supports parameterized proc-call arguments,
                     switch to Db.Param.list here. *)
                  let cypher =
                    "CALL QUERY_VECTOR_INDEX('Section', 'hnsw_section_embedding', "
                    ^ literal
                    ^ ", $top_k) RETURN node.id, distance"
                  in
                  let vector_result =
                    Db.Connection.query conn
                      (Db.Query.raw ~cypher
                         ~params:[ Db.Param.int "top_k" (Int64.of_int top_k) ]
                         ~decode:
                           Db.Decode.(tuple2 (string "node.id") (float "distance"))
                         ())
                    |> db "query Section vector index"
                  in
                  match vector_result with
                  | Error (Db_error { cause = Eta_ladybug.Driver_error { message; _ }; _ })
                    when String_util.contains_substring
                           ~needle:"hnsw_section_embedding" message ->
                      Error (Schema_error "query Section vector index failed; expected indexes from inv-i7bj")
                  | Error _ as error -> error
                  | Ok rows ->
                      Ok
                        (List.sort
                           (fun (left_id, left) (right_id, right) ->
                             match Float.compare left right with
                             | 0 -> String.compare left_id right_id
                             | order -> order)
                           rows))

let rrf ~bm25 ~vector ~top_k ?(k = 60) () =
  if top_k <= 0 then []
  else
    let table = Hashtbl.create 32 in
    let add ranked =
      let seen = Hashtbl.create (List.length ranked) in
      let rec loop index = function
        | [] -> ()
        | (section_id, _) :: rest ->
            if Hashtbl.mem seen section_id then loop (index + 1) rest
            else (
              Hashtbl.add seen section_id ();
          let rank = index + 1 in
          let previous = Option.value (Hashtbl.find_opt table section_id) ~default:0.0 in
              Hashtbl.replace table section_id
                (previous +. (1.0 /. float_of_int (k + rank)));
              loop (index + 1) rest)
      in
      loop 0 ranked
    in
    add bm25;
    add vector;
    table |> Hashtbl.to_seq |> List.of_seq
    |> List.sort (fun (left_id, left_score) (right_id, right_score) ->
           match Float.compare right_score left_score with
           | 0 -> String.compare left_id right_id
           | value -> value)
    |> List.to_seq |> Seq.take top_k |> List.of_seq

let backlinks conn ~note_id ~cap =
  if cap <= 0 then Ok []
  else
    let cypher =
      "MATCH (src:Note)-[r:LinksTo|Embeds]->(dst:Note {id: $note_id}) RETURN DISTINCT src.id, src.title ORDER BY src.title ASC, src.id ASC LIMIT $cap"
    in
    Db.Connection.query conn
      (Db.Query.raw ~cypher
         ~params:
           [
             Db.Param.string "note_id" note_id;
             Db.Param.int "cap" (Int64.of_int cap);
           ]
         ~decode:Db.Decode.(tuple2 (string "src.id") (string "src.title"))
         ())
    |> db "hydrate search hit backlinks"

let heading_breadcrumb ancestors heading =
  ancestors @ [ heading ]
  |> List.map String.trim
  |> List.filter (( <> ) "")
  |> String.concat " > "

let section_ancestor_headings conn ~section_id =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "section_id" section_id ]
      ~cypher:
        "MATCH (s:Section {id: $section_id})-[:ParentSection*]->(parent:Section) WHERE parent.heading <> '' RETURN parent.level, parent.byte_start, parent.heading ORDER BY parent.level ASC, parent.byte_start ASC"
      ~decode:
        Db.Decode.(tuple3 (int "parent.level") (int "parent.byte_start") (string "parent.heading"))
      ()
  in
  Db.Connection.query conn query
  |> db "hydrate search hit heading breadcrumb"
  |> Result.map (fun rows ->
         rows
         |> List.filter_map (fun (_level, _byte_start, heading) ->
                let heading = String.trim heading in
                if heading = "" then None else Some heading))

let hydrate_hit conn ~backlinks_cap ~section_id =
  let cypher =
    "MATCH (s:Section {id: $section_id})<-[:HasSection]-(n:Note) RETURN s.id, n.id, n.title, n.relative_path, s.heading, s.byte_start, s.byte_end"
  in
  Db.Connection.query conn
    (Db.Query.raw ~cypher
       ~params:[ Db.Param.string "section_id" section_id ]
       ~decode:
         Db.Decode.(
           tuple3
             (tuple3 (string "s.id") (string "n.id") (string "n.title"))
             (tuple3 (string "n.relative_path") (string "s.heading") (int "s.byte_start"))
             (int "s.byte_end"))
       ())
  |> db "hydrate search hit"
  |> function
  | Error _ as error -> error
  | Ok [] -> Ok None
  | Ok [ ((section_id, note_id, note_title), (note_path, heading, byte_start), byte_end) ] ->
      (match
         ( backlinks conn ~note_id ~cap:backlinks_cap,
           section_ancestor_headings conn ~section_id )
       with
      | Error _ as error, _ | _, (Error _ as error) -> error
      | Ok backlinks, Ok ancestors ->
          Ok
            (Some
               {
                 section_id;
                 note_id;
                 note_title;
                 note_path;
                 heading;
                 heading_breadcrumb = heading_breadcrumb ancestors heading;
                 byte_start = Int64.to_int byte_start;
                 byte_end = Int64.to_int byte_end;
                 backlinks;
               }))
  | Ok _ -> Error (Schema_error ("duplicate Section id: " ^ section_id))
```

## File: lib/indago/note.ml
```
let pad2 value = if value < 10 then "0" ^ string_of_int value else string_of_int value

let timestamp tm =
  Printf.sprintf "%04d%s%s%s%s" (tm.Unix.tm_year + 1900) (pad2 (tm.tm_mon + 1))
    (pad2 tm.tm_mday) (pad2 tm.tm_hour) (pad2 tm.tm_min)

let iso8601 tm =
  Printf.sprintf "%04d-%s-%sT%s:%s:%s" (tm.Unix.tm_year + 1900)
    (pad2 (tm.tm_mon + 1)) (pad2 tm.tm_mday) (pad2 tm.tm_hour)
    (pad2 tm.tm_min) (pad2 tm.tm_sec)

let format_token tm token =
  match token with
  | 'Y' -> Printf.sprintf "%04d" (tm.Unix.tm_year + 1900)
  | 'm' -> pad2 (tm.tm_mon + 1)
  | 'd' -> pad2 tm.tm_mday
  | 'H' -> pad2 tm.tm_hour
  | 'M' -> pad2 tm.tm_min
  | 'S' -> pad2 tm.tm_sec
  | token -> "%" ^ String.make 1 token

let format_time tm fmt =
  let buffer = Buffer.create (String.length fmt) in
  let rec loop index =
    if index >= String.length fmt then Buffer.contents buffer
    else if fmt.[index] = '%' && index + 1 < String.length fmt then (
      Buffer.add_string buffer (format_token tm fmt.[index + 1]);
      loop (index + 2))
    else (
      Buffer.add_char buffer fmt.[index];
      loop (index + 1))
  in
  loop 0

let slug = Slug.filename

type error =
  | Invalid_value of string
  | Json_error of string
  | Io_error of string
  | Parse_error of Parse_error.t
  | Vault_marker_missing of string
  | Note_ref_not_found of string
  | Ambiguous_note_ref of string
  | Editor_failed of int

let pp_error ppf = function
  | Invalid_value message | Json_error message | Io_error message ->
      Format.pp_print_string ppf message
  | Parse_error error -> Parse_error.pp ppf error
  | Vault_marker_missing path ->
      Format.fprintf ppf "vault marker not found: %s" path
  | Note_ref_not_found ref -> Format.fprintf ppf "note ref not found: %s" ref
  | Ambiguous_note_ref ref -> Format.fprintf ppf "note ref is ambiguous: %s" ref
  | Editor_failed status ->
      Format.fprintf ppf "editor exited with status %d" status

let show_error error = Format.asprintf "%a" pp_error error

let yaml_string text =
  let buffer = Buffer.create (String.length text + 2) in
  Buffer.add_char buffer '"';
  String.iter
    (function
      | '\\' -> Buffer.add_string buffer "\\\\"
      | '"' -> Buffer.add_string buffer "\\\""
      | '\n' -> Buffer.add_string buffer "\\n"
      | '\r' -> Buffer.add_string buffer "\\r"
      | '\t' -> Buffer.add_string buffer "\\t"
      | ch when Char.code ch < 0x20 ->
          Buffer.add_string buffer (Printf.sprintf "\\u%04x" (Char.code ch))
      | ch -> Buffer.add_char buffer ch)
    text;
  Buffer.add_char buffer '"';
  Buffer.contents buffer

type frontmatter_value =
  | Null
  | Bool of bool
  | Number of string
  | Bare of string
  | String of string
  | List of frontmatter_value list
  | Object of (string * frontmatter_value) list

type show = {
  path : string;
  frontmatter : (string * frontmatter_value) list;
  body : string;
}

let rec frontmatter_value_of_yaml = function
  | Ast.Yaml_null -> Null
  | Yaml_bool value -> Bool value
  | Yaml_number value -> Number value
  | Yaml_date value -> String value
  | Yaml_string value -> String value
  | Yaml_list values -> List (List.map frontmatter_value_of_yaml values)
  | Yaml_object fields ->
      Object
        (List.map
           (fun (key, value) -> (key, frontmatter_value_of_yaml value))
           fields)

let rec to_json = function
  | Null -> Output.Json.Null
  | Bool value -> Output.Json.Bool value
  | Number value -> (
      match int_of_string_opt value with
      | Some number -> Output.Json.Int number
      | None -> (
          match float_of_string_opt value with
          | Some number -> Output.Json.Float number
          | None -> Output.Json.String value))
  | Bare value | String value -> Output.Json.String value
  | List values -> Output.Json.List (List.map to_json values)
  | Object fields ->
      Output.Json.Object
        (List.map (fun (key, value) -> (key, to_json value)) fields)

let rec to_db_value = function
  | Null -> Db.Value.Null
  | Bool value -> Db.Value.Bool value
  | Number value -> (
      match Int64.of_string_opt value with
      | Some value -> Db.Value.Int value
      | None -> (
          match float_of_string_opt value with
          | Some value -> Db.Value.Float value
          | None -> Db.Value.String value))
  | Bare value | String value -> Db.Value.String value
  | List values -> Db.Value.List (List.map to_db_value values)
  | Object fields ->
      Db.Value.Struct
        (List.map (fun (key, value) -> (key, to_db_value value)) fields)

let safe_bare_yaml text =
  text <> ""
  && not
       (String.exists
          (function
            | '[' | ']' | '{' | '}' | ':' | '#' | '&' | '*' | '!' | '|' | '>'
            | '\'' | '"' | '\n' | '\r' | '\t' ->
                true
            | _ -> false)
          text)

let record_to_json (record : show) =
  Output.Json.Object
    [
      ("path", Output.Json.String record.path);
      ( "frontmatter",
        Output.Json.Object
          (List.map (fun (key, value) -> (key, to_json value)) record.frontmatter) );
      ("body", Output.Json.String record.body);
    ]

let record_to_pretty (record : show) =
  let frontmatter =
    record.frontmatter
    |> List.map (fun (key, value) ->
           key ^ ": " ^ Output.Json.to_string (to_json value))
    |> String.concat "\n"
  in
  if frontmatter = "" then record.body
  else "frontmatter:\n" ^ frontmatter ^ "\n---\n" ^ record.body

let rec of_json = function
  | Output.Json.Null -> Null
  | Output.Json.Bool value -> Bool value
  | Output.Json.Int value -> Number (Int.to_string value)
  | Output.Json.Float value -> Number (Printf.sprintf "%.14g" value)
  | Output.Json.String value -> String value
  | Output.Json.List values -> List (List.map of_json values)
  | Output.Json.Object fields ->
      Object (List.map (fun (key, value) -> (key, of_json value)) fields)

let rec yaml_at indent = function
  | Null -> "null"
  | Bool true -> "true"
  | Bool false -> "false"
  | Number v | Bare v -> v
  | String v -> yaml_string v
  | List [] -> "[]"
  | List values
    when List.for_all
           (function Null | Bool _ | Number _ | Bare _ | String _ -> true | _ -> false)
           values ->
      let scalar_yaml = function
        | Null | Bool _ | Number _ | Bare _ | String _ as value -> yaml_at 0 value
        | List _ | Object _ -> invalid_arg "scalar_yaml"
      in
      "["
      ^ (values |> List.map scalar_yaml |> String.concat ", ")
      ^ "]"
  | List values ->
      let pad = String.make indent ' ' in
      String.concat "\n"
        (List.map (fun v ->
             match v with
             | Null | Bool _ | Number _ | Bare _ | String _ ->
                 pad ^ "- " ^ yaml_at 0 v
             | _ ->
                 pad ^ "-\n" ^ yaml_at (indent + 2) v)
           values)
  | Object [] -> "{}"
  | Object fields ->
      let pad = String.make indent ' ' in
      String.concat "\n"
        (List.map (fun (k, v) ->
             match v with
             | Null | Bool _ | Number _ | Bare _ | String _ ->
                 pad ^ k ^ ": " ^ yaml_at 0 v
             | _ ->
                 pad ^ k ^ ":\n" ^ yaml_at (indent + 2) v)
           fields)

let yaml_field (key, value) =
  let rendered = yaml_at 2 value in
  if String.contains rendered '\n' then key ^ ":\n" ^ rendered
  else key ^ ": " ^ yaml_at 0 value

let render_frontmatter fields =
  "---\n" ^ String.concat "\n" (List.map yaml_field fields) ^ "\n---\n"

let merge_fields base updates =
  List.fold_left
    (fun acc (key, value) ->
      let filtered =
        List.filter (fun (existing, _) -> existing <> key) acc
      in
      filtered @ [ (key, value) ])
    base updates

let bare_safe_updates fields =
  List.map
    (fun (key, value) ->
      match value with
      | String text when safe_bare_yaml text -> (key, Bare text)
      | _ -> (key, value))
    fields

let rec bare_safe_value = function
  | String text when safe_bare_yaml text -> Bare text
  | List values -> List (List.map bare_safe_value values)
  | Object fields ->
      Object (List.map (fun (key, value) -> (key, bare_safe_value value)) fields)
  | value -> value

let bare_safe_existing fields =
  List.map
    (fun (key, value) ->
      (key, frontmatter_value_of_yaml value |> bare_safe_value))
    fields

let parse_frontmatter_flag text =
  match String.index_opt text '=' with
  | None -> Error (Invalid_value "frontmatter must have KEY=VALUE shape")
  | Some 0 -> Error (Invalid_value "frontmatter key must not be empty")
  | Some index ->
      let key = String.sub text 0 index |> String.trim in
      let value =
        String.sub text (index + 1) (String.length text - index - 1)
        |> String.trim
      in
      if key = "" then Error (Invalid_value "frontmatter key must not be empty")
      else
        let value =
          if String.length value >= 4 && String.starts_with ~prefix:"[[" value
             && String.ends_with ~suffix:"]]" value
          then String value
          else if String.contains value ',' then
            List
              (value |> String.split_on_char ',' |> List.map String.trim
             |> List.filter (fun item -> item <> "")
             |> List.map (fun item -> Bare item))
          else
            match String.lowercase_ascii value with
            | "true" -> Bool true
            | "false" -> Bool false
            | "null" | "~" | "" -> Null
            | _ -> (
                match int_of_string_opt value with
                | Some _ -> Number value
                | None -> (
                    match float_of_string_opt value with
                    | Some _ when String.contains value '.' -> Number value
                    | _ -> Bare value))
        in
        Ok (key, value)

let parse_new_json text =
  match Output.Json.parse text with
  | Error message -> Error (Json_error message)
  | Ok (Output.Json.Object fields) -> (
      let find_string key =
        match List.assoc_opt key fields with
        | Some (Output.Json.String s) -> Some s
        | Some _ -> None
        | None -> None
      in
      match find_string "title" with
      | None ->
          if List.mem_assoc "title" fields then Error (Invalid_value "title must be a string")
          else Error (Invalid_value "title is required")
      | Some title -> (
          let frontmatter =
            match List.assoc_opt "frontmatter" fields with
            | None -> Ok []
            | Some (Output.Json.Object fs) ->
                Ok (List.map (fun (k, v) -> (k, of_json v)) fs)
            | Some _ -> Error (Invalid_value "frontmatter must be a JSON object")
          in
          let body =
            match List.assoc_opt "body" fields with
            | None -> Ok None
            | Some (Output.Json.String b) -> Ok (Some b)
            | Some _ -> Error (Invalid_value "body must be a string")
          in
          match (frontmatter, body) with
          | Ok frontmatter, Ok body -> Ok (title, frontmatter, body)
          | Error _ as error, _ | _, (Error _ as error) -> error))
  | Ok _ -> Error (Invalid_value "JSON input must be an object")

let parse_update_json text =
  match Output.Json.parse text with
  | Error message -> Error (Json_error message)
  | Ok (Output.Json.Object fields) ->
      if List.mem_assoc "title" fields then
        Error (Invalid_value "title is not accepted by note update")
      else begin
        let frontmatter =
          match List.assoc_opt "frontmatter" fields with
          | None -> Ok []
          | Some (Output.Json.Object fs) ->
              Ok (List.map (fun (k, v) -> (k, of_json v)) fs)
          | Some _ -> Error (Invalid_value "frontmatter must be a JSON object")
        in
        let body =
          match List.assoc_opt "body" fields with
          | None -> Ok None
          | Some (Output.Json.String b) -> Ok (Some b)
          | Some _ -> Error (Invalid_value "body must be a string")
        in
        match (frontmatter, body) with
        | Ok [], Ok None -> Error (Invalid_value "note update requires frontmatter or body")
        | Ok frontmatter, Ok body -> Ok (frontmatter, body)
        | Error _ as error, _ | _, (Error _ as error) -> error
      end
  | Ok _ -> Error (Invalid_value "JSON input must be an object")

let random_uuid_bytes () =
  let path = "/dev/urandom" in
  try
    let fd = Unix.openfile path [ Unix.O_RDONLY ] 0 in
    let channel = Unix.in_channel_of_descr fd in
    let bytes = Bytes.create 16 in
    (try
       really_input channel bytes 0 16;
       close_in channel;
       Ok bytes
     with exn ->
       close_in_noerr channel;
       Error (Io_error (Printexc.to_string exn)))
  with Unix.Unix_error (_, _, message) -> Error (Io_error message)

let uuid4 () =
  let hex = "0123456789abcdef" in
  random_uuid_bytes ()
  |> Result.map (fun bytes ->
         Bytes.set bytes 6 (Char.chr ((Char.code (Bytes.get bytes 6) land 0x0f) lor 0x40));
         Bytes.set bytes 8 (Char.chr ((Char.code (Bytes.get bytes 8) land 0x3f) lor 0x80));
         let buffer = Buffer.create 36 in
         for index = 0 to 15 do
           if index = 4 || index = 6 || index = 8 || index = 10 then
             Buffer.add_char buffer '-';
           let byte = Char.code (Bytes.get bytes index) in
           Buffer.add_char buffer hex.[byte lsr 4];
           Buffer.add_char buffer hex.[byte land 0x0f]
         done;
         Buffer.contents buffer)

let replace_placeholders ~tm ~title ~uuid template =
  let rec loop index acc =
    match String.index_from_opt template index '{' with
    | None ->
        Buffer.add_substring acc template index (String.length template - index);
        Buffer.contents acc
    | Some start
      when start + 1 < String.length template && template.[start + 1] = '{' -> (
        Buffer.add_substring acc template index (start - index);
        match String.index_from_opt template (start + 2) '}' with
        | Some close
          when close + 1 < String.length template && template.[close + 1] = '}' ->
            let name = String.sub template (start + 2) (close - start - 2) |> String.trim in
            let replacement =
              if name = "title" then title
              else if name = "uuid" then uuid
              else if String.starts_with ~prefix:"date:" name then
                String.sub name 5 (String.length name - 5) |> format_time tm
              else if String.starts_with ~prefix:"time:" name then
                String.sub name 5 (String.length name - 5) |> format_time tm
              else "{{" ^ name ^ "}}"
            in
            Buffer.add_string acc replacement;
            loop (close + 2) acc
        | _ ->
            Buffer.add_string acc "{{";
            loop (start + 2) acc)
    | Some start ->
        Buffer.add_substring acc template index (start - index + 1);
        loop (start + 1) acc
  in
  loop 0 (Buffer.create (String.length template))

let marker_exists vault = Sys.file_exists (Vault.marker_dir vault.Vault.root)

let mkdir_p path =
  let rec loop path =
    if path = "" || Sys.file_exists path then ()
    else (
      loop (Filename.dirname path);
      Unix.mkdir path 0o755)
  in
  loop path

let read_template vault name =
  let file = name ^ ".md" in
  let local =
    Filename.concat (Filename.concat (Vault.marker_dir vault.Vault.root) "templates") file
  in
  let global = Filename.concat (Config.global_template_dir ()) file in
  let path = if Sys.file_exists local then local else global in
  if Sys.file_exists path then
    try Ok (In_channel.with_open_bin path In_channel.input_all)
    with Sys_error message -> Error (Io_error message)
  else Error (Invalid_value ("template not found: " ^ name))

let note_dir vault =
  let folder = vault.Vault.config.note_folder in
  let has_parent_segment =
    folder |> String.split_on_char Filename.dir_sep.[0]
    |> List.exists (String.equal "..")
  in
  if folder = "" then Ok vault.root
  else if Filename.is_relative folder
          && not (String.contains folder '\000' || has_parent_segment)
  then
    Ok (Filename.concat vault.root folder)
  else Error (Invalid_value "note.default_folder must be relative to the vault root")

let open_available_path dir base =
  let rec loop suffix =
    let name =
      if suffix = 1 then base ^ ".md" else Printf.sprintf "%s-%d.md" base suffix
    in
    let path = Filename.concat dir name in
    try
      let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL ] 0o644 in
      Ok (path, fd)
    with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> loop (suffix + 1)
    | Unix.Unix_error (_, _, message) -> Error (Io_error message)
  in
  loop 1

let render ~tm ~uuid ~title ?body ?(frontmatter = []) template =
  let id = timestamp tm in
  let fields =
    merge_fields
      [
        ("id", Bare id);
        ("created", Bare (iso8601 tm));
        ("aliases", List [ String title ]);
      ]
      frontmatter
  in
  let default_body =
    match template with
    | None -> "# " ^ title ^ "\n"
    | Some template ->
        let body = replace_placeholders ~tm ~title ~uuid template |> String.trim in
        if body = "" then "# " ^ title ^ "\n" else "# " ^ title ^ "\n\n" ^ body ^ "\n"
  in
  render_frontmatter fields ^ Option.value body ~default:default_body

let create_sync ?now ?uuid ?editor ?(frontmatter = []) ?body ~vault ~title ~template ~edit () =
  if String.trim title = "" then Error (Invalid_value "note title must not be empty")
  else if not (marker_exists vault) then
    Error (Vault_marker_missing (Vault.marker_dir vault.root))
  else
    let now = Option.value now ~default:(Unix.gettimeofday ()) in
    let tm = Unix.localtime now in
    let uuid =
      match uuid with
      | Some uuid -> Ok uuid
      | None -> uuid4 ()
    in
    match (uuid, note_dir vault) with
    | Error _ as error, _ | _, (Error _ as error) -> error
    | Ok uuid, Ok dir -> (
        let template_result =
          match template with None -> Ok None | Some name -> read_template vault name |> Result.map Option.some
        in
        match template_result with
        | Error _ as error -> error
        | Ok template -> (
            try
              mkdir_p dir;
              let path, fd =
                match open_available_path dir (timestamp tm ^ "-" ^ slug title) with
                | Ok value -> value
                | Error error -> raise (Sys_error (show_error error))
              in
              let contents = render ~tm ~uuid ~title ?body ~frontmatter template in
              let channel = Unix.out_channel_of_descr fd in
              (try
                 output_string channel contents;
                 close_out channel
               with exn ->
                 close_out_noerr channel;
                 (try Unix.unlink path with _ -> ());
                 raise exn);
              if edit then
                let editor =
                  match editor with
                  | Some value -> value
                  | None -> Option.value (Sys.getenv_opt "EDITOR") ~default:"vi"
                in
                let status = Sys.command (editor ^ " " ^ Filename.quote path) in
                if status <> 0 then Error (Editor_failed status)
                else Ok path
              else Ok path
            with Sys_error message -> Error (Io_error message)))

let create ?now ?uuid ?editor ?frontmatter ?body ~vault ~title ~template ~edit () =
  Eta.Effect.sync (fun () ->
      create_sync ?now ?uuid ?editor ?frontmatter ?body ~vault ~title ~template
        ~edit ())
  |> Eta.Effect.bind Eta.Effect.from_result

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error message -> Error (Io_error message)

let write_file_atomic path contents =
  let tmp =
    Filename.concat (Filename.dirname path)
      (Filename.basename path ^ ".tmp." ^ string_of_int (Unix.getpid ()))
  in
  try
    Out_channel.with_open_bin tmp (fun channel -> output_string channel contents);
    Unix.rename tmp path;
    Ok ()
  with
  | Sys_error message ->
      (try if Sys.file_exists tmp then Unix.unlink tmp with _ -> ());
      Error (Io_error message)
  | Unix.Unix_error (_, _, message) ->
      (try if Sys.file_exists tmp then Unix.unlink tmp with _ -> ());
      Error (Io_error message)

let has_md_suffix path = Filename.check_suffix path ".md"

let resolve_existing_path ref =
  let path = if Filename.is_relative ref then Filename.concat (Sys.getcwd ()) ref else ref in
  if Sys.file_exists path && not (Sys.is_directory path) then Some path else None

let collect_markdown_files root =
  let rec loop acc dir =
    Sys.readdir dir
    |> Array.fold_left
         (fun acc name ->
           let path = Filename.concat dir name in
           if name = ".indago" then acc
           else if Sys.is_directory path then loop acc path
           else if has_md_suffix path then path :: acc
           else acc)
         acc
  in
  loop [] root

let resolve_ref ~vault ~ref =
  match resolve_existing_path ref with
  | Some path -> Ok path
  | None ->
      let stem = if has_md_suffix ref then Filename.chop_suffix ref ".md" else ref in
      let matches =
        collect_markdown_files vault.Vault.root
        |> List.filter (fun path ->
               let name = Filename.basename path in
               let candidate =
                 if has_md_suffix name then Filename.chop_suffix name ".md" else name
               in
               candidate = stem)
      in
      match matches with
      | [ path ] -> Ok path
      | [] -> Error (Note_ref_not_found ref)
      | _ -> Error (Ambiguous_note_ref ref)

let split_frontmatter source =
  let lines = String.split_on_char '\n' source in
  match lines with
  | first :: rest when String.trim first = "---" ->
      let rec loop raw = function
        | [] -> Error (Invalid_value "unterminated frontmatter")
        | line :: tail when String.trim line = "---" ->
            let raw_text = String.concat "\n" (List.rev raw) in
            let body = String.concat "\n" tail in
            Ok (Some raw_text, body)
        | line :: tail -> loop (line :: raw) tail
      in
      loop [] rest
  | _ -> Ok (None, source)

let show ~vault ~ref =
  match resolve_ref ~vault ~ref with
  | Error _ as error -> error
  | Ok path -> (
      match read_file path with
      | Error _ as error -> error
      | Ok source -> (
          match split_frontmatter source with
          | Error _ as error -> error
          | Ok (None, body) -> Ok { path; frontmatter = []; body }
          | Ok (Some raw, body) -> (
              match Frontmatter.parse ~source:raw ~start_offset:0 ~raw with
              | Error error -> Error (Parse_error error)
              | Ok frontmatter ->
                  let fields =
                    List.map
                      (fun (key, value) ->
                        (key, frontmatter_value_of_yaml value))
                      frontmatter.Ast.fields
                  in
                  Ok { path; frontmatter = fields; body })))

let update ~vault ~ref ~frontmatter ~body =
  if frontmatter = [] && body = None then
    Error (Invalid_value "note update requires frontmatter or body")
  else
    match resolve_ref ~vault ~ref with
    | Error _ as error -> error
    | Ok path -> (
        match read_file path with
        | Error _ as error -> error
        | Ok source -> (
            match split_frontmatter source with
            | Error _ as error -> error
            | Ok (raw, old_body) -> (
                let body = Option.value body ~default:old_body in
                let frontmatter_text =
                  match raw with
                  | None -> Ok (render_frontmatter frontmatter)
                  | Some raw -> (
                      match Frontmatter.parse ~source:raw ~start_offset:0 ~raw with
                      | Error error -> Error (Parse_error error)
                      | Ok parsed ->
                          let existing = bare_safe_existing parsed.Ast.fields in
                          let merged = merge_fields existing (bare_safe_updates frontmatter) in
                          Ok (render_frontmatter merged))
                in
                match frontmatter_text with
                | Error _ as error -> error
                | Ok text ->
                    let contents = text ^ body in
                    match write_file_atomic path contents with
                    | Error _ as error -> error
                    | Ok () -> Ok path)))
```

## File: lib/indago/indexer.ml
```
type error =
  | File_error of string
  | Parse_error of Parse_error.t
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Embedding_error of string
  | Duplicate_note_id of {
      id : string;
      existing_relative : string;
      new_relative : string;
    }
  | Duplicate_block_id of {
      note_id : string;
      block_id : string;
    }

let pp_error ppf = function
  | File_error message -> Format.pp_print_string ppf message
  | Parse_error error -> Parse_error.pp ppf error
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Embedding_error message -> Format.pp_print_string ppf message
  | Duplicate_note_id { id; existing_relative; new_relative } ->
      Format.fprintf ppf
        "duplicate note id %S: already used by %S, cannot index %S; fix frontmatter id or delete/recreate the vault"
        id existing_relative new_relative
  | Duplicate_block_id { note_id; block_id } ->
      Format.fprintf ppf
        "duplicate block id %S in note %S; make block ids unique before indexing"
        block_id note_id

type summary = {
  files_scanned : int;
  files_indexed : int;
  files_skipped : int;
  files_failed : int;
}

type embedding_summary = {
  sections_scanned : int;
  sections_embedded : int;
  sections_skipped : int;
  sections_failed : int;
}

type embedding_provider = {
  model_id : string;
  dimensions : int;
  config_hash : string;
  embed : string list -> (float list list, error) Eta.Effect.t;
}

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let trim_slashes path =
  let length = String.length path in
  let start = ref 0 in
  while !start < length && path.[!start] = '/' do
    incr start
  done;
  let stop = ref length in
  while !stop > !start && path.[!stop - 1] = '/' do
    decr stop
  done;
  String.sub path !start (!stop - !start)

let relative_path ~root path =
  let root = trim_slashes root in
  let path = trim_slashes path in
  let prefix = root ^ "/" in
  if String.length path >= String.length prefix
     && String.sub path 0 (String.length prefix) = prefix
  then String.sub path (String.length prefix) (String.length path - String.length prefix)
  else Filename.basename path

let drop_markdown_extension path =
  if Filename.check_suffix path ".markdown" then
    String.sub path 0 (String.length path - String.length ".markdown")
  else if Filename.check_suffix path ".md" then
    String.sub path 0 (String.length path - String.length ".md")
  else path

let contains_parent_segment path =
  path
  |> String.map (function '\\' -> '/' | char -> char)
  |> String.split_on_char '/'
  |> List.exists (String.equal "..")

let unsafe_wikilink_target target =
  (not (Filename.is_relative target)) || contains_parent_segment target

let yaml_string key fields =
  List.find_map
    (fun (name, value) ->
      if String.equal name key then
        match value with Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some value | _ -> None
      else None)
    fields

let substring source start stop = String.sub source start (max 0 (stop - start))

let uniq strings =
  List.fold_left
    (fun acc value -> if List.exists (String.equal value) acc then acc else value :: acc)
    [] strings
  |> List.rev

let json_for_db value = Output.Json.to_string value

let frontmatter_fields = function
  | None -> "{}"
  | Some (frontmatter : Ast.frontmatter) ->
      Output.Json.Object
        [
          ("raw", String frontmatter.raw);
          ( "fields",
            Object
              (List.map
                 (fun (key, value) -> (key, Json_view.yaml value))
                 frontmatter.fields) );
        ]
      |> json_for_db

let yaml_string_list key fields =
  List.find_map
    (fun (name, value) ->
      if String.equal name key then
        match value with
        | Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some [ value ]
        | Yaml_list values ->
            let values =
              List.filter_map
                (function
                  | Ast.Yaml_string value | Yaml_date value | Yaml_number value -> Some value
                  | _ -> None)
                values
            in
            Some values
        | _ -> Some []
      else None)
    fields
  |> Option.value ~default:[]

let frontmatter_tags fields =
  let strip_hash tag =
    if String.length tag > 0 && tag.[0] = '#' then
      String.sub tag 1 (String.length tag - 1)
    else tag
  in
  yaml_string_list "tags" fields @ yaml_string_list "tag" fields
  |> List.map strip_hash
  |> List.filter (fun tag -> tag <> "")

let inline_field_values fields =
  fields
  |> List.rev
  |> List.map (fun (key, value) ->
         Output.Json.Object
           [ ("key", Output.Json.String key); ("value", Output.Json.String value) ])
  |> fun fields -> json_for_db (List fields)

let exec operation ?params conn statement =
  Db.Connection.exec ?params conn statement |> db operation

let rec ensure_dir path =
  if Sys.file_exists path then
    if Sys.is_directory path then Ok ()
    else Error (File_error (path ^ " exists and is not a directory"))
  else
    try
      Result.bind (ensure_dir (Filename.dirname path)) (fun () ->
          Unix.mkdir path 0o755;
          Ok ())
    with
    | Unix.Unix_error (_, _, message) | Sys_error message ->
        Error (File_error message)

let read_lock_holder path =
  try
    match String.trim (In_channel.with_open_bin path In_channel.input_all) with
    | "" -> "unknown"
    | pid -> pid
  with Sys_error _ -> "unknown"

let lock_held_error path =
  Error
    (File_error
       (Printf.sprintf "vault is locked by another indago process: %s (pid %s)"
          path (read_lock_holder path)))

let write_lock_holder fd =
  let pid = string_of_int (Unix.getpid ()) in
  Unix.ftruncate fd 0;
  ignore (Unix.write_substring fd pid 0 (String.length pid))

let with_vault_lock_sync ~vault_root f =
  let lock_path = Filename.concat (Vault.marker_dir vault_root) "lock" in
  try
    match ensure_dir (Vault.marker_dir vault_root) with
    | Error _ as error -> error
    | Ok () ->
    let fd = Unix.openfile lock_path [ Unix.O_RDWR; Unix.O_CREAT ] 0o644 in
    Fun.protect
      ~finally:(fun () ->
        (try Unix.lockf fd Unix.F_ULOCK 0 with _ -> ());
        Unix.close fd)
      (fun () ->
        (match Unix.lockf fd Unix.F_TLOCK 0 with
        | exception Unix.Unix_error (Unix.EACCES, _, _)
        | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
            lock_held_error lock_path
        | exception Unix.Unix_error (_, _, message) -> Error (File_error message)
        | () ->
            write_lock_holder fd;
            f ()))
  with
  | Unix.Unix_error (_, _, message) -> Error (File_error message)
  | Sys_error message -> Error (File_error message)

let acquire_vault_lock_sync ~vault_root =
  let lock_path = Filename.concat (Vault.marker_dir vault_root) "lock" in
  try
    match ensure_dir (Vault.marker_dir vault_root) with
    | Error _ as error -> error
    | Ok () ->
    let fd = Unix.openfile lock_path [ Unix.O_RDWR; Unix.O_CREAT ] 0o644 in
    (match Unix.lockf fd Unix.F_TLOCK 0 with
    | exception Unix.Unix_error (Unix.EACCES, _, _)
    | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
        Unix.close fd;
        lock_held_error lock_path
    | exception Unix.Unix_error (_, _, message) ->
        Unix.close fd;
        Error (File_error message)
    | () ->
        write_lock_holder fd;
        Ok fd)
  with
  | Unix.Unix_error (_, _, message) -> Error (File_error message)
  | Sys_error message -> Error (File_error message)

let release_vault_lock_sync fd =
  try
    Unix.lockf fd Unix.F_ULOCK 0;
    Unix.close fd;
    Ok ()
  with Unix.Unix_error (_, _, message) -> Error (File_error message)

let freshness_error = function
  | Indexer_freshness.File_error message -> File_error message

type note_metadata = {
  note_id : string;
  relative_path : string;
  filename : string;
  display_title : string;
  h1_title : string;
  aliases : string list;
  created : string option;
  frontmatter_tags : string list;
}

let first_h1_title blocks =
  List.find_map
    (fun (block : Ast.block) ->
      match block.value with
      | Heading { level = 1; content } -> Some (Indexer_ast_collect.inline_text content)
      | _ -> None)
    blocks

let extract_note_metadata ~relative_path ~filename (document : Document.t) =
  let note_id =
    match document.frontmatter with
    | Some frontmatter -> (
        match yaml_string "id" frontmatter.fields with
        | Some id -> id
        | None -> drop_markdown_extension relative_path)
    | None -> drop_markdown_extension relative_path
  in
  let h1_title = Option.value (first_h1_title document.blocks) ~default:"" in
  let display_title =
    match document.frontmatter with
    | Some frontmatter -> (
        match yaml_string "title" frontmatter.fields with
        | Some title -> title
        | None ->
            if String.equal h1_title "" then
              Filename.basename (drop_markdown_extension relative_path)
            else h1_title)
    | None ->
        if String.equal h1_title "" then
          Filename.basename (drop_markdown_extension relative_path)
        else h1_title
  in
  let aliases =
    match document.frontmatter with
    | None -> []
    | Some frontmatter -> yaml_string_list "aliases" frontmatter.fields
  in
  let created =
    match document.frontmatter with
    | None -> None
    | Some frontmatter -> yaml_string "created" frontmatter.fields
  in
  let frontmatter_tags =
    match document.frontmatter with
    | None -> []
    | Some frontmatter -> frontmatter_tags frontmatter.fields
  in
  {
    note_id;
    relative_path;
    filename;
    display_title;
    h1_title;
    aliases;
    created;
    frontmatter_tags;
  }

let note_candidate_of_file ~vault_root path =
  try
    let source = In_channel.with_open_bin path In_channel.input_all in
    match Parser.parse source with
    | Error error ->
        Output.Stderr.error
          (Format.asprintf "candidate parse failed for %s: %a" path
             Parse_error.pp error);
        None
    | Ok document ->
        let relative = relative_path ~root:vault_root path in
        let metadata =
          extract_note_metadata ~relative_path:relative
            ~filename:(Filename.basename path) document
        in
        Some
          {
            Indexer_link_resolver.id = metadata.note_id;
            relative_path = metadata.relative_path;
            filename = metadata.filename;
            title = metadata.h1_title;
            aliases = metadata.aliases;
          }
  with Sys_error message ->
    Output.Stderr.error
      (Printf.sprintf "candidate read failed for %s: %s" path message);
    None

let merge_note_candidates existing planned =
  let table = Hashtbl.create (List.length existing + List.length planned) in
  List.iter (fun candidate -> Hashtbl.replace table candidate.Indexer_link_resolver.id candidate) existing;
  List.iter (fun candidate -> Hashtbl.replace table candidate.Indexer_link_resolver.id candidate) planned;
  Hashtbl.fold (fun _ candidate acc -> candidate :: acc) table []

let string_list_value = function
  | Db.Value.List values ->
      values
      |> List.filter_map (function Db.Value.String value -> Some value | _ -> None)
  | _ -> []

let h1_titles conn =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (n:Note)-[:HasSection]->(s:Section) WHERE s.level = 1 RETURN n.id, s.heading ORDER BY s.byte_start"
      ~decode:Db.Decode.(tuple2 (string "n.id") (string "s.heading"))
      ()
  in
  Db.Connection.query conn query |> db "resolve Note H1 titles"
  |> Result.map (fun rows ->
         let table = Hashtbl.create (List.length rows) in
         List.iter
           (fun (id, heading) ->
             if not (Hashtbl.mem table id) then Hashtbl.add table id heading)
           rows;
         table)

let query_note_candidates conn =
  let query =
    Db.Query.raw
      ~cypher:"MATCH (n:Note) RETURN n.id, n.relative_path, n.filename, n.title, n.aliases"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple3 (string "n.id") (string "n.relative_path") (string "n.filename"))
            (string "n.title") (value "n.aliases"))
      ()
  in
  match
    ( Db.Connection.query conn query |> db "resolve Note target",
      h1_titles conn )
  with
  | Error _ as error, _ -> error
  | _, (Error _ as error) -> error
  | Ok rows, Ok h1_titles ->
      Ok
        (List.map
           (fun (((id, relative_path, filename), _display_title, aliases)) ->
             {
               Indexer_link_resolver.id;
               relative_path;
               filename;
               title = Option.value (Hashtbl.find_opt h1_titles id) ~default:"";
               aliases = string_list_value aliases;
             })
           rows)

let warn_unsafe_wikilink ~note_id target =
  Output.Stderr.warn
    (Printf.sprintf
       "wikilink target rejected outside vault: note_id=%s target=%s action=fix-or-remove-link"
       note_id target)

let resolve_one_link_target ~note_id ~candidates link =
  let target = drop_markdown_extension link.Ast.target in
  if target = "" then Some note_id
  else if unsafe_wikilink_target target then (
    warn_unsafe_wikilink ~note_id target;
    None)
  else
    match Indexer_link_resolver.resolve candidates target with
    | Some _ as resolved -> resolved
    | None -> Some target

let writer_error = function
  | Indexer_note_writer.Db_error { operation; cause } ->
      Db_error { operation; cause }
  | Indexer_note_writer.Duplicate_note_id { id; existing_relative; new_relative } ->
      Duplicate_note_id { id; existing_relative; new_relative }
  | Indexer_note_writer.Duplicate_block_id { note_id; block_id } ->
      Duplicate_block_id { note_id; block_id }

let missing_index_error error =
  let text = Format.asprintf "%a" pp_error error |> String.lowercase_ascii in
  List.exists
    (fun needle -> String_util.contains_substring ~needle text)
    [ "does not exist"; "not found"; "no such"; "unknown index"; "connection_query: unknown" ]

let ignore_missing_index_drop index_name = function
  | Ok () -> Ok ()
  | Error error when missing_index_error error ->
      Output.Stderr.warn
        (Format.asprintf
           "drop %s skipped because the index does not exist: %a" index_name
           pp_error error);
      Ok ()
  | Error _ as error -> error

let index_file_sync conn ~candidates ~vault_root ~path =
  match Indexer_freshness.read_snapshot path |> Result.map_error freshness_error with
  | Error _ as error -> error
  | Ok { source; mtime_ms } -> (
      match Parser.parse source with
      | Error error -> Error (Parse_error error)
      | Ok document ->
          let relative = relative_path ~root:vault_root path in
          let metadata =
            extract_note_metadata ~relative_path:relative
              ~filename:(Filename.basename path) document
          in
          let note_id = metadata.note_id in
          let title = metadata.display_title in
          let frontmatter = frontmatter_fields document.frontmatter in
          let created = metadata.created in
          let aliases = metadata.aliases in
          let frontmatter_tags = metadata.frontmatter_tags in
          let collected = Indexer_ast_collect.blocks document.blocks in
          let inline_fields = inline_field_values collected.inline_fields in
          let sections =
            Indexer_sections.build ~body_start:document.body_start ~note_id ~source
              document.blocks
          in
          let candidate_index = Indexer_link_resolver.build candidates in
          let resolve_pairs xs =
            List.filter_map (fun link ->
                Option.map (fun target -> (link, target))
                  (resolve_one_link_target ~note_id ~candidates:candidate_index link))
              xs
          in
          let links_with_target = resolve_pairs collected.links in
          let embeds_with_target = resolve_pairs collected.embeds in
          let link_targets = List.map snd links_with_target in
          let embed_targets = List.map snd embeds_with_target in
          let all_targets = link_targets @ embed_targets |> uniq in
          let promotion_ghost_ids =
            [
              drop_markdown_extension relative;
              drop_markdown_extension (Filename.basename path);
              title;
              metadata.h1_title;
            ]
            @ aliases
            |> List.filter (fun id -> not (String.equal id ""))
            |> uniq
          in
          let candidate_table =
            let t = Hashtbl.create (List.length candidates) in
            List.iter (fun (c : Indexer_link_resolver.note_candidate) -> Hashtbl.add t c.Indexer_link_resolver.id ()) candidates;
            t
          in
          let ghost_ids =
            List.filter (fun id -> not (Hashtbl.mem candidate_table id)) all_targets
          in
          let write : Indexer_note_writer.t =
            {
              note =
                {
                  id = note_id;
                  title;
                  relative_path = relative;
                  filename = Filename.basename path;
                  content_hash = Digest.string source |> Digest.to_hex;
                  mtime_ms;
                  aliases;
                  created;
                  frontmatter;
                  inline_fields;
                };
              source;
              sections;
              block_ids = collected.block_ids;
              inline_tags = collected.tags;
              frontmatter_tags;
              ghost_ids;
              promotion_ghost_ids;
              link_targets;
              embed_targets;
              links_with_target;
              embeds_with_target;
            }
          in
          Indexer_note_writer.persist conn write |> Result.map_error writer_error)

let index_file conn ~vault_root ~path =
  Eta.Effect.sync (fun () ->
      with_vault_lock_sync ~vault_root (fun () ->
      match query_note_candidates conn with
      | Error _ as error -> error
      | Ok candidates -> index_file_sync conn ~candidates ~vault_root ~path))
  |> Eta.Effect.bind Eta.Effect.from_result

let existing_file_state conn relative =
  let query =
    Db.Query.raw
      ~params:[ Db.Param.string "relative_path" relative ]
      ~cypher:"MATCH (n:Note {relative_path: $relative_path}) RETURN n.content_hash, n.mtime_ms"
      ~decode:Db.Decode.(tuple2 (string "n.content_hash") (int "n.mtime_ms"))
      ()
  in
  Db.Connection.query conn query |> db "read Note freshness state"

let fresh conn ~vault_root path =
  let relative = relative_path ~root:vault_root path in
  match
    ( Indexer_freshness.read_snapshot path |> Result.map_error freshness_error,
      existing_file_state conn relative )
  with
  | Ok { source; mtime_ms }, Ok [ (stored_hash, stored_mtime_ms) ] ->
      let hash = Digest.string source |> Digest.to_hex in
      Ok (String.equal hash stored_hash && mtime_ms <= stored_mtime_ms)
  | Ok _, Ok [] -> Ok false
  | Ok _, Ok _ -> Ok false
  | Error _ as error, _ -> error
  | _, (Error _ as error) -> error

let index_vault_sync conn ~(vault : Vault.t) ~force =
  let files = Vault.walk_files vault in
  let current_relatives =
    List.map (fun path -> relative_path ~root:vault.root path) files
  in
  let summary =
    match
      Indexer_note_writer.cleanup_deleted_files conn current_relatives
      |> Result.map_error writer_error
    with
    | Error error -> Error error
    | Ok deleted_files ->
        let planned_candidates =
          List.filter_map (note_candidate_of_file ~vault_root:vault.root) files
        in
        let existing_result = query_note_candidates conn in
        let planned_stubs_result =
          match existing_result with
          | Error _ as error -> error
          | Ok existing ->
              let existing_ids = Hashtbl.create (List.length existing) in
              List.iter
                (fun (candidate : Indexer_link_resolver.note_candidate) ->
                  Hashtbl.replace existing_ids candidate.Indexer_link_resolver.id ())
                existing;
              planned_candidates
              |> List.filter (fun (candidate : Indexer_link_resolver.note_candidate) ->
                     not (Hashtbl.mem existing_ids candidate.Indexer_link_resolver.id))
              |> Indexer_note_writer.create_planned_note_stubs conn
              |> Result.map_error writer_error
        in
        let candidates_result =
          existing_result
          |> Result.map (fun existing -> merge_note_candidates existing planned_candidates)
        in
        let indexed_files = ref [] in
        let index_result =
        List.fold_left
          (fun result path ->
            let summary =
              match result with
              | Ok summary -> summary
              | Error _ ->
                  { files_scanned = 0; files_indexed = 0; files_skipped = 0; files_failed = 0 }
            in
            let summary = { summary with files_scanned = summary.files_scanned + 1 } in
            let should_index =
              if force then Ok true
              else fresh conn ~vault_root:vault.root path |> Result.map not
            in
            match should_index with
            | Error error ->
                Output.Stderr.error
                  (Format.asprintf "index failed for %s: %a" path pp_error error);
                Ok { summary with files_failed = summary.files_failed + 1 }
            | Ok false -> Ok { summary with files_skipped = summary.files_skipped + 1 }
            | Ok true -> (
                match candidates_result with
                | Error error ->
                    Output.Stderr.error
                      (Format.asprintf "index failed for %s: %a" path pp_error error);
                    Ok { summary with files_failed = summary.files_failed + 1 }
                | Ok candidates -> (
                    match index_file_sync conn ~candidates ~vault_root:vault.root ~path with
                    | Ok () ->
                        indexed_files := path :: !indexed_files;
                        Ok { summary with files_indexed = summary.files_indexed + 1 }
                    | Error error ->
                        Output.Stderr.error
                          (Format.asprintf "index failed for %s: %a" path pp_error error);
                        Ok { summary with files_failed = summary.files_failed + 1 })))
          (Ok { files_scanned = 0; files_indexed = 0; files_skipped = 0; files_failed = 0 })
          files
        in
        let reconcile_result summary =
          match query_note_candidates conn with
          | Error _ as error -> error
          | Ok final_candidates ->
              List.fold_left
                (fun result path ->
                  Result.bind result (fun () ->
                      index_file_sync conn ~candidates:final_candidates
                        ~vault_root:vault.root ~path))
                (Ok ()) !indexed_files
              |> Result.map (fun () -> summary)
        in
        (match planned_stubs_result with
        | Error _ as error -> error
        | Ok () -> Result.bind index_result reconcile_result)
        |> Result.map (fun summary -> (summary, deleted_files))
  in
  match summary with
  | Error _ as error -> error
  | Ok (summary, false) when summary.files_indexed = 0 -> Ok summary
  | Ok (summary, _) -> (
      match
        exec "drop Section FTS index" conn
          "CALL DROP_FTS_INDEX('Section', 'fts_section_text')"
        |> ignore_missing_index_drop "Section FTS index"
      with
      | Error _ as error -> error
      | Ok () -> (
          match exec "create Section FTS index" conn Schema.fts_index.create_call with
          | Ok () -> Ok summary
          | Error _ as error -> error))

let index_vault conn ~vault ~force =
  Eta.Effect.sync (fun () ->
      with_vault_lock_sync ~vault_root:vault.Vault.root (fun () ->
          index_vault_sync conn ~vault ~force))
  |> Eta.Effect.bind Eta.Effect.from_result

let sections conn : (Indexer_embedding_queue.section list, error) result =
  let query =
    Db.Query.raw
      ~cypher:
        "MATCH (s:Section)<-[:HasSection]-(n:Note) WHERE NOT (s.level = 0 AND s.heading = '' AND s.text = '') RETURN s.id, s.note_id, s.text, s.content_hash, s.embedding_model_id, s.embedding_config_hash, s.level + 0 AS level, s.heading, s.byte_start, n.title"
      ~decode:
        Db.Decode.(
          tuple3
            (tuple3 (string "s.id") (string "s.note_id") (string "s.text"))
            (tuple3
               (tuple3 (string "s.content_hash") (value "s.embedding_model_id")
                  (value "s.embedding_config_hash"))
               (int "level") (string "s.heading"))
            (tuple2 (int "s.byte_start") (string "n.title")))
      ()
  in
  Db.Connection.query conn query |> db "read Sections for embedding"
  |> Result.map
       (fun rows ->
         rows
         |> List.map
              (fun ((section_id, note_id, section_text), ((content_hash, embedding_model_id, embedding_config_hash), level, heading), (byte_start, note_title)) ->
                {
                  Indexer_embedding_queue.section_id;
                  note_id;
                  note_title;
                  section_text;
                  section_payload = section_text;
                  content_hash;
                  level = Int64.to_int level;
                  heading;
                  byte_start = Int64.to_int byte_start;
                  embedding_model_id;
                  embedding_config_hash;
                })
         |> Indexer_embedding_queue.attach_payloads)

let update_embedding conn provider (section : Indexer_embedding_queue.section) vector =
  if List.length vector <> provider.dimensions then
    Error
      (Embedding_error
         (Printf.sprintf
            "embedding dimension mismatch for %s: got %d, expected %d"
            section.section_id (List.length vector) provider.dimensions))
  else
    exec "update Section embedding"
      ~params:
        [
          Db.Param.string "id" section.section_id;
          Db.Param.list "embedding" (List.map (fun v -> Db.Value.Float v) vector);
          Db.Param.string "model_id" provider.model_id;
          Db.Param.string "config_hash" provider.config_hash;
        ]
      conn
      "MATCH (s:Section {id: $id}) SET s.embedding = $embedding, s.embedding_model_id = $model_id, s.embedding_config_hash = $config_hash"

let cache_id ~content_hash ~config_hash = content_hash ^ ":" ^ config_hash

let vector_json vector =
  Output.Json.List (List.map (fun value -> Output.Json.Float value) vector)
  |> Output.Json.to_string

let vector_of_json text =
  match Output.Json.parse text with
  | Ok (Output.Json.List values) ->
      let rec loop acc = function
        | [] -> Some (List.rev acc)
        | Output.Json.Float value :: rest -> loop (value :: acc) rest
        | Output.Json.Int value :: rest -> loop (float_of_int value :: acc) rest
        | _ -> None
      in
      loop [] values
  | _ -> None

let vector_of_db_value = function
  | Db.Value.String text -> vector_of_json text
  | _ -> None

let cached_embedding conn provider (section : Indexer_embedding_queue.section) =
  let query =
    Db.Query.raw
      ~params:
        [
          Db.Param.string "id"
            (cache_id ~content_hash:section.content_hash
               ~config_hash:provider.config_hash);
        ]
      ~cypher:"MATCH (c:EmbeddingCache {id: $id}) RETURN c.embedding"
      ~decode:Db.Decode.(value "c.embedding")
      ()
  in
  match Db.Connection.query conn query |> db "read EmbeddingCache" with
  | Error _ as error -> error
  | Ok [] -> Ok None
  | Ok [ value ] -> (
      match vector_of_db_value value with
      | Some vector -> Ok (Some vector)
      | None ->
          Error
            (Embedding_error
               (Printf.sprintf "cached embedding has invalid vector value for %s: %s"
                  section.section_id
                  (Db.value_to_json value |> Output.Json.to_string))))
  | Ok _ ->
      Error
        (Embedding_error
           ("duplicate cached embedding for " ^ section.section_id))

let write_embedding_cache conn provider (section : Indexer_embedding_queue.section) vector =
  exec "write EmbeddingCache"
    ~params:
      [
        Db.Param.string "id"
          (cache_id ~content_hash:section.content_hash
             ~config_hash:provider.config_hash);
        Db.Param.string "content_hash" section.content_hash;
        Db.Param.string "config_hash" provider.config_hash;
        Db.Param.string "embedding" (vector_json vector);
      ]
    conn
    "MERGE (c:EmbeddingCache {id: $id}) SET c.content_hash = $content_hash, c.embedding_config_hash = $config_hash, c.embedding = $embedding"

let apply_batch conn provider sections vectors =
  let rec loop summary sections vectors =
    match (sections, vectors) with
    | [], [] -> Ok summary
    | section :: sections, vector :: vectors -> (
        match
          let ( let* ) = Result.bind in
          let* () = update_embedding conn provider section vector in
          write_embedding_cache conn provider section vector
        with
        | Ok () ->
            loop
              { summary with sections_embedded = summary.sections_embedded + 1 }
              sections vectors
        | Error error ->
            Output.Stderr.error
              (Format.asprintf "embedding failed for %s: %a" section.section_id
                 pp_error error);
            loop { summary with sections_failed = summary.sections_failed + 1 }
              sections vectors)
    | _ -> Error (Embedding_error "embedding provider returned wrong vector count")
  in
  loop
    { sections_scanned = 0; sections_embedded = 0; sections_skipped = 0; sections_failed = 0 }
    sections vectors

let drop_vector_index conn =
  exec "drop Section vector index" conn
    "CALL DROP_VECTOR_INDEX('Section', 'hnsw_section_embedding')"
  |> ignore_missing_index_drop "Section vector index"

let create_vector_index conn =
  exec "create Section vector index" conn Schema.vector_index.create_call

let merge_embedding_summary left right =
  {
    sections_scanned = left.sections_scanned + right.sections_scanned;
    sections_embedded = left.sections_embedded + right.sections_embedded;
    sections_skipped = left.sections_skipped + right.sections_skipped;
    sections_failed = left.sections_failed + right.sections_failed;
  }

let default_embedding_concurrency = 4

let rec par_map f = function
  | [] -> Eta.Effect.pure []
  | x :: rest ->
      Eta.Effect.par (f x) (par_map f rest)
      |> Eta.Effect.map (fun (value, values) -> value :: values)

let result_sync f =
  Eta.Effect.sync f |> Eta.Effect.bind Eta.Effect.from_result

let embed_pending conn ~vault_root provider ?(batch_size = 16) () =
  let concurrency = default_embedding_concurrency in
  let open Eta.Effect in
  result_sync (fun () -> acquire_vault_lock_sync ~vault_root)
  |> bind (fun lock_fd ->
  from_result (sections conn)
  |> bind (fun all_sections ->
         let queue_provider =
           {
             Indexer_embedding_queue.model_id = provider.model_id;
             config_hash = provider.config_hash;
           }
         in
         let needs_provider, skipped =
           List.partition
             (Indexer_embedding_queue.needs_embedding queue_provider)
             all_sections
         in
         let cached_result =
           List.fold_left
             (fun result section ->
               Result.bind result (fun (cached_count, pending) ->
                   match cached_embedding conn provider section with
                   | Error _ as error -> error
                   | Ok None -> Ok (cached_count, section :: pending)
                   | Ok (Some vector) ->
                       update_embedding conn provider section vector
                       |> Result.map (fun () -> (cached_count + 1, pending))))
             (Ok (0, [])) needs_provider
         in
         from_result cached_result |> bind (fun (cached_count, pending_rev) ->
         let pending = List.rev pending_rev in
         let initial =
           {
             sections_scanned = List.length all_sections;
             sections_embedded = cached_count;
             sections_skipped = List.length skipped;
             sections_failed = 0;
           }
         in
         let fetch (batch : Indexer_embedding_queue.section list) =
           let payloads =
             List.map
               (fun (section : Indexer_embedding_queue.section) ->
                 Indexer_embedding_queue.truncate_payload
                   ~section_id:section.section_id section.section_payload)
               batch
           in
           provider.embed payloads |> map (fun vectors -> (batch, vectors))
         in
         let apply_window fetched =
           let rec loop summary = function
             | [] -> pure summary
             | (batch, vectors) :: rest ->
                 result_sync (fun () -> apply_batch conn provider batch vectors)
                 |> bind (fun batch_summary ->
                        loop (merge_embedding_summary summary batch_summary)
                          rest)
           in
           loop
             { sections_scanned = 0; sections_embedded = 0; sections_skipped = 0; sections_failed = 0 }
             fetched
         in
         let rec run summary batches =
           match Indexer_embedding_queue.take concurrency batches with
           | [], [] -> pure summary
           | window, rest ->
               par_map fetch window
               |> bind apply_window
               |> bind (fun window_summary ->
                      run (merge_embedding_summary summary window_summary) rest)
         in
         match (cached_count, pending) with
         | 0, [] -> pure initial
         | _, [] ->
             result_sync (fun () -> drop_vector_index conn)
             |> bind (fun () -> pure initial)
             |> finally (result_sync (fun () -> create_vector_index conn))
         | _, _ ->
             result_sync (fun () -> drop_vector_index conn)
             |> bind (fun () ->
                    run initial (Indexer_embedding_queue.batches batch_size pending))
             |> finally (result_sync (fun () -> create_vector_index conn))))
  |> finally (result_sync (fun () -> release_vault_lock_sync lock_fd)))

let vectors_of_response (response : Eta_ai.embedding_response) =
  let vectors =
    response.Eta_ai.embeddings
    |> List.map (fun embedding ->
           match embedding.Eta_ai.embedding with
           | Eta_ai.Embedding_float vector -> Ok vector
           | Embedding_base64 _ ->
               Error (Embedding_error "embedding provider returned base64 vectors"))
  in
  List.fold_right
    (fun result acc ->
      match (result, acc) with
      | Ok value, Ok values -> Ok (value :: values)
      | Error _ as error, _ -> error
      | _, (Error _ as error) -> error)
    vectors (Ok [])

let openrouter_embedding_provider client ~api_key ~model_id ~dimensions =
  let embedding_config = Embedding_config.openrouter ~model:model_id ~dimensions in
  {
    model_id;
    dimensions;
    config_hash = embedding_config.hash;
    embed =
      (fun payloads ->
        let request =
          Embedding.request ~model:model_id ~dimensions
            ~input:(Eta_ai.Embedding_texts payloads)
        in
        Eta_ai_openrouter.Embeddings.run_with_routing client ~api_key
          ~input_type:embedding_config.document_input_type request
        |> Eta.Effect.map_error (fun error ->
               Embedding_error (Embedding.error_to_string error))
        |> Eta.Effect.timeout_as (Eta.Duration.seconds 120)
             ~on_timeout:
               (Embedding_error "embedding provider timed out after 120 seconds")
        |> Eta.Effect.bind (fun response ->
               Eta.Effect.from_result (vectors_of_response response)));
  }
```
