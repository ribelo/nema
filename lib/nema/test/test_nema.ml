open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let check_position label position start_offset end_offset =
  Alcotest.(check int)
    (label ^ " start") start_offset (Position.start_offset position);
  Alcotest.(check int) (label ^ " end") end_offset (Position.end_offset position)

let test_crlf_inline_positions () =
  (* CRLF line breaks are two bytes. Inline positions after a CRLF must reflect
     the original source offsets, not a single-byte-per-break collapse. *)
  let source = "a\r\n[[B]]\r\n" in
  match Parser.parse source with
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error
  | Ok { Ast.blocks = [ { value = Paragraph inlines; _ } ]; _ } -> (
      match
        List.find_opt
          (fun (i : Ast.inline) ->
            match i.value with Ast.Wikilink _ -> true | _ -> false)
          inlines
      with
      | Some link -> check_position "wikilink" link.position 3 8
      | None -> Alcotest.fail "expected a wikilink inline")
  | Ok _ -> Alcotest.fail "unexpected AST"

let test_two_marker_line_is_not_thematic_break () =
  (* "- -" has only two dashes, so it is a list item, not a thematic break
     (which requires three or more matching markers). *)
  match Parser.parse "- -\n" with
  | Ok { Ast.blocks = [ { value = Thematic_break; _ } ]; _ } ->
      Alcotest.fail "two markers must not be a thematic break"
  | Ok _ -> ()
  | Error e -> Alcotest.failf "%a" Parse_error.pp e

let test_frontmatter_and_heading () =
  let source =
    "---\ntitle: Test note\naliases: [One, Two]\ndraft: false\n---\n# Heading [[Target#Part|Alias]] #tag\n"
  in
  let document = parse_ok source in
  check_position "document" document.position 0 (String.length source);
  match document.frontmatter with
  | None -> Alcotest.fail "expected frontmatter"
  | Some frontmatter -> (
      Alcotest.(check int) "frontmatter fields" 3 (List.length frontmatter.fields);
      Alcotest.(check int) "block count" 1 (List.length document.blocks);
      match document.blocks with
      | [ { Ast.value = Heading { level; content }; _ } ] ->
          Alcotest.(check int) "heading level" 1 level;
          Alcotest.(check int) "heading inline count" 4 (List.length content);
          let has_wikilink =
            List.exists
              (fun (node : Ast.inline) ->
                match node with
                | { Ast.value = Wikilink { target; heading; alias; _ }; _ } ->
                    target = "Target" && heading = Some "Part"
                    && (match alias with
                    | Some [ { value = Text "Alias"; _ } ] -> true
                    | _ -> false)
                | _ -> false)
              content
          in
          Alcotest.(check bool) "wikilink" true has_wikilink
      | _ -> Alcotest.fail "expected one heading")

let test_blocks_and_obsidian_inlines () =
  let fence = String.make 3 (Char.chr 96) in
  let source =
    String.concat "\n"
      [
        "- [x] done [[Note]]";
        "- [ ] todo #work/project";
        "";
        "> [!warning] Careful";
        "> Body with ![[Embed#^block]]";
        "";
        "field:: value with ==mark== and $x$ ^block-id";
        "";
        "[^n]: footnote body";
        "";
        fence ^ "mermaid";
        "graph TD";
        fence;
        "";
      ]
  in
  let document = parse_ok source in
  match document.blocks with
  | [
   { Ast.value = List [ first; second ]; _ };
   { value = Callout { kind; contents; _ }; _ };
   { value = Paragraph [ { value = Dataview_field { key; value }; _ } ]; block_id = Some "block-id"; _ };
   { value = Footnote_def { label; _ }; _ };
   { value = Code_block { kind = Mermaid; contents = code; _ }; _ };
  ] ->
      Alcotest.(check (option bool)) "done checked" (Some true) first.checked;
      Alcotest.(check (option bool)) "todo checked" (Some false) second.checked;
      Alcotest.(check string) "callout kind" "warning" kind;
      (match contents with
      | [ { Ast.value = Paragraph [ { value = Text "Body with "; _ }; { value = Embed { block = Some "block"; _ }; _ } ]; _ } ] -> ()
      | _ -> Alcotest.fail "callout body was not parsed as blocks");
      Alcotest.(check string) "dataview key" "field" key;
      Alcotest.(check bool) "dataview value parsed" true (List.length value >= 3);
      Alcotest.(check string) "footnote label" "n" label;
      Alcotest.(check string) "mermaid contents" "graph TD\n" code
  | _ -> Alcotest.fail "unexpected block shape"

let test_footnote_definition_continuation () =
  let document = parse_ok "[^n]: first\n    second [[Note]]\n\nAfter\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Footnote_def
         {
           label = "n";
           content =
             [
               { value = Text "first"; _ };
               { value = Soft_break; _ };
               { value = Text "second "; _ };
               { value = Wikilink { target = "Note"; _ }; _ };
             ];
         };
     _;
   };
   { value = Paragraph [ { value = Text "After"; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected multiline footnote definition"

let test_footnote_definition_continuation_roundtrip () =
  let source = "[^n]: first\n    second [[Note]]\n\nAfter\n" in
  let document = parse_ok source in
  let emitted = Emitter.emit document in
  let reparsed = parse_ok emitted in
  Alcotest.(check bool) "footnote continuation roundtrip" true
    (Ast.equal_document document reparsed)

let test_footnote_definition_trimmed_content_position () =
  let source = "[^n]:   [[Target]]\n" in
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Footnote_def { content; _ }; _ } ]; _ } -> (
      match content with
      | [ { Ast.value = Wikilink _; position } ] ->
          check_position "footnote link" position 8 18
      | _ -> Alcotest.fail "expected one wikilink")
  | Ok _ -> Alcotest.fail "unexpected AST"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_footnote_reference_label_normalization () =
  match (parse_ok "[^A  B] [^a b]\n").blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Footnote_ref "a b"; _ };
           { value = Text " "; _ };
           { value = Footnote_ref "a b"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected normalized footnote refs"

let test_footnote_definition_label_and_block_id_normalization () =
  (match (parse_ok "[^A  B]: text ^fn-id\n").blocks with
  | [ { Ast.value = Footnote_def { label = "a b"; content = [ { value = Text "text"; _ } ]; _ }; block_id = Some "fn-id"; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected normalized footnote definition label and block id");
  match (parse_ok "[^n]: *text* ^fn-id\n").blocks with
  | [
   {
     Ast.value =
       Footnote_def
         {
           label = "n";
           content =
             [ { value = Emphasis [ { value = Text "text"; _ } ]; _ } ];
         };
     block_id = Some "fn-id";
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected formatted footnote content with block id"

let test_footnote_definition_inside_list_item () =
  (match (parse_ok "- [^n]: text\n").blocks with
  | [ { Ast.value = List [ { content = []; blocks = [ { value = Footnote_def { label = "n"; content = [ { value = Text "text"; _ } ]; _ }; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected marker-line footnote definition inside list item");
  match (parse_ok "- item\n  [^n]: text\n").blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content = [ { value = Text "item"; _ } ];
             blocks =
               [ { value = Footnote_def { label = "n"; content = [ { value = Text "text"; _ } ]; _ }; _ } ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected continuation footnote definition inside list item"

let test_footnote_definition_lazy_and_blank_continuations () =
  let expect source =
    match (parse_ok source).blocks with
    | [ { Ast.value = Footnote_def { content; _ }; _ } ] -> (
        match content with
        | [ { Ast.value = Text "first"; _ }; { value = Soft_break; _ }; { value = Text "second"; _ } ] ->
            ()
        | _ -> Alcotest.fail "expected flattened footnote continuation")
    | _ -> Alcotest.failf "expected footnote definition for %S" source
  in
  expect "[^n]: first\n\n    second\n";
  expect "[^n]: first\n   second\n";
  match (parse_ok "> [^n]: first\n> second\n").blocks with
  | [
   {
     Ast.value =
       Block_quote
         [
           {
             value =
               Footnote_def
                 {
                   content =
                     [
                       { value = Text "first"; _ };
                       { value = Soft_break; _ };
                       { value = Text "second"; _ };
                     ];
                   _;
                 };
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected blockquote footnote lazy continuation"

let test_footnote_definition_commonmark_edge_cases () =
  List.iter
    (fun source ->
      match (parse_ok source).blocks with
      | [ { Ast.value = Footnote_def { label = "n"; content = []; _ }; _ } ] -> ()
      | _ -> Alcotest.failf "expected empty valid footnote definition for %S" source)
    [ "[^n]:\n"; "[^n]:   \n" ];
  (match (parse_ok "[^n]:\n    second\n").blocks with
  | [ { Ast.value = Footnote_def { label = "n"; content = [ { value = Text "second"; _ } ]; _ }; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected indented continuation after empty first line");
  (match (parse_ok "[^n]:   pre text\n").blocks with
  | [ { Ast.value = Footnote_def { label = "n"; content = [ { value = Text "pre text"; _ } ]; _ }; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected leading marker padding to be stripped");
  (match (parse_ok "[^n]: /url\n").blocks with
  | [ { Ast.value = Footnote_def { label = "n"; content = [ { value = Text "/url"; _ } ]; _ }; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected /url to remain footnote content");
  match (parse_ok "[^n]: one\n[^n]: two\n").blocks with
  | [
   { Ast.value = Footnote_def { label = "n"; content = [ { value = Text "one"; _ } ]; _ }; _ };
   { value = Footnote_def { label = "n"; content = [ { value = Text "two"; _ } ]; _ }; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected duplicate footnote definitions to stay explicit"

let test_obsidian_embed_and_block_ids () =
  let document = parse_ok "Paragraph ![[Image#^asset]] ^para\n- item ^li\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Text "Paragraph "; _ };
           { value = Embed { target = "Image"; block = Some "asset"; _ }; _ };
         ];
     block_id = Some "para";
     _;
   };
   { value = List [ { content = [ { value = Text "item"; _ } ]; block_id = Some "li"; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected embed and block-bound IDs"

let test_wikilink_alias_inline_ast_and_block_id () =
  let document = parse_ok "[[note|**alias** ^alias-id]]\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value =
               Wikilink
                 {
                   target = "note";
                   alias =
                     Some
                       [
                         { value = Strong [ { value = Text "alias"; _ } ]; _ };
                         { value = Text " ^alias-id"; _ };
                       ];
                   _;
                 };
             _;
           };
         ];
     block_id = None;
     _;
   };
  ] ->
      Alcotest.(check string) "roundtrip alias"
        "[[note|**alias** \\^alias-id]]\n" (Emitter.emit document)
  | _ -> Alcotest.fail "expected wikilink alias as inline AST and trailing block id"

let test_wikilink_empty_target_with_alias_is_literal () =
  let document = parse_ok "[[|alias]]\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[[|alias]]"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected malformed empty-target wikilink to stay literal"

let test_wikilink_escaped_delimiters () =
  let document = parse_ok "[[A\\|B]] [[A\\#B]] [[A\\]B]] [[A#B\\|C]]\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Wikilink { target = "A|B"; heading = None; alias = None; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A#B"; heading = None; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A]B"; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A"; heading = Some "B|C"; alias = None; _ }; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected escaped wikilink delimiters to stay in their fields"

let test_wikilink_delimiter_edge_cases () =
  let document =
    parse_ok "[[A\\|B\\|C]] [[A\\#B\\#C]] [[A\\\\|B]] [[A\\\\\\|B]]\n"
  in
  (match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Wikilink { target = "A|B|C"; alias = None; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A#B#C"; heading = None; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A\\"; alias = Some [ { value = Text "B"; _ } ]; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A\\|B"; alias = None; _ }; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected escaped delimiter edge cases");
  match Parser.parse "[[A#^B#C]]\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Text "[[A#^B#C]]"; _ } ]; _ } ]; _ } ->
      ()
  | Ok _ -> Alcotest.fail "expected invalid wikilinks to stay literal"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_wikilink_rejects_nested_target_delimiters () =
  match Parser.parse "[[A [[B]]]]\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Text "[[A [[B]]]]"; _ } ]; _ } ]; _ } ->
      ()
  | Ok _ -> Alcotest.fail "expected nested target delimiters to stay literal"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_nested_wikilink_in_alias () =
  match Parser.parse "[[A|see [[B]]]]\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Wikilink link; _ } ]; _ } ]; _ } -> (
      Alcotest.(check string) "outer target" "A" link.target;
      match link.alias with
      | Some [ { value = Text "see "; _ }; { value = Wikilink { target = "B"; _ }; _ } ] -> ()
      | _ -> Alcotest.fail "alias did not contain nested wikilink")
  | Ok _ -> Alcotest.fail "unexpected AST"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_trailing_block_ids_inside_inline_containers () =
  let document =
    parse_ok "**Strong block ^strong-id**\n\n[Linked block ^link-id](target.md)\n"
  in
  match document.blocks with
  | [
   {
     Ast.value = Paragraph [ { value = Strong [ { value = Text "Strong block"; _ } ]; _ } ];
     block_id = Some "strong-id";
     _;
   };
   {
     value =
       Paragraph
         [
           {
             value =
               Markdown_link
                 { label = [ { value = Text "Linked block"; _ } ]; destination = "target.md"; _ };
             _;
           };
         ];
     block_id = Some "link-id";
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected block IDs extracted through inline containers"

let test_setext_and_ordered_lists () =
  let document = parse_ok "Setext\n======\n\n1. one\n2) two\n" in
  match document.blocks with
  | [
   { Ast.value = Heading { level = 1; content = [ { value = Text "Setext"; _ } ] }; _ };
   { value = List [ { marker = "1."; _ } ]; _ };
   { value = List [ { marker = "2)"; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected setext heading and split ordered lists"

let test_setext_does_not_steal_non_paragraph_blocks () =
  let document = parse_ok "- item\n---\n\n> quote\n---\n" in
  match document.blocks with
  | [
   { Ast.value = List [ { content = [ { value = Text "item"; _ } ]; _ } ]; _ };
   { value = Thematic_break; _ };
   { value = Block_quote [ { value = Paragraph [ { value = Text "quote"; _ } ]; _ } ]; _ };
   { value = Thematic_break; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected non-paragraph lines not to become setext headings"

let test_pipe_tables_are_plain_paragraphs () =
  let document = parse_ok "| A | B |\n|---|---|\n| 1 | 2 |\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Text "| A | B |"; _ };
           { value = Soft_break; _ };
           { value = Text "|---|---|"; _ };
           { value = Soft_break; _ };
           { value = Text "| 1 | 2 |"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected pipe tables to stay unsupported as paragraph text"

let test_nested_lists_and_indented_code () =
  let document =
    parse_ok "- parent\n  - child\n    1. grandchild\n- sibling\n\n      code\n\n      line\n"
  in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content = [ { value = Text "parent"; _ } ];
             children =
               [
                 {
                   content = [ { value = Text "child"; _ } ];
                   children =
                     [
                       {
                         marker = "1.";
                         content = [ { value = Text "grandchild"; _ } ];
                         children = [];
                         _;
                       };
                     ];
                   _;
                 };
               ];
             _;
           };
           {
             content = [ { value = Text "sibling"; _ } ];
             children = [];
             blocks = [ { value = Indented_code_block "code\n\nline"; _ } ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected nested list and indented code block"

let test_list_item_continuation_paragraph () =
  let document = parse_ok "- first\n  continued [[Note]]\n- second\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content =
               [
                 { value = Text "first"; _ };
                 { value = Soft_break; _ };
                 { value = Text "continued "; _ };
                 { value = Wikilink { target = "Note"; _ }; _ };
               ];
             _;
           };
           { content = [ { value = Text "second"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected list continuation paragraph"

let test_list_item_continuation_blocks () =
  let document = parse_ok "- first\n  > quoted [[Note]]\n\n      code\n- second\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content = [ { value = Text "first"; _ } ];
             blocks =
               [
                 {
                   value =
                     Block_quote
                       [
                         {
                           value =
                             Paragraph
                               [
                                 { value = Text "quoted "; _ };
                                 { value = Wikilink { target = "Note"; _ }; _ };
                               ];
                           _;
                         };
                       ];
                   _;
                 };
                 { value = Indented_code_block "code"; _ };
               ];
             _;
           };
           { content = [ { value = Text "second"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected list continuation blocks"

let test_loose_list_item_continuation_block () =
  let document = parse_ok "- first\n\n  continued [[Note]]\n- second\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content = [ { value = Text "first"; _ } ];
             blocks =
               [
                 {
                   value =
                     Paragraph
                       [
                         { value = Text "continued "; _ };
                         { value = Wikilink { target = "Note"; _ }; _ };
                       ];
                   _;
                 };
               ];
             _;
           };
           { content = [ { value = Text "second"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected loose list item continuation block"

let test_list_marker_accepts_tab_after_marker () =
  match Parser.parse "-\titem\n1.\tordered\n" with
  | Ok { Ast.blocks = [ { value = List [ first ]; _ }; { value = List [ second ]; _ } ]; _ } ->
      let item_text = match first.content with
        | [ { Ast.value = Text t; _ } ] -> t
        | _ -> Alcotest.fail "expected single Text in bullet item"
      in
      let ordered_text = match second.content with
        | [ { Ast.value = Text t; _ } ] -> t
        | _ -> Alcotest.fail "expected single Text in ordered item"
      in
      Alcotest.(check string) "bullet text" "item" item_text;
      Alcotest.(check string) "ordered text" "ordered" ordered_text
  | Ok { blocks = [ { value = List items; _ } ] } ->
      (* If parser combines into one list, check content is still correct *)
      Alcotest.(check int) "list items" 2 (List.length items);
      let texts = List.map (fun (item : Ast.list_item) ->
        match item.Ast.content with
        | [ { Ast.value = Text t; _ } ] -> t
        | _ -> Alcotest.fail "expected single Text"
      ) items in
      Alcotest.(check (list string)) "items" ["item"; "ordered"] texts
  | Ok _ -> Alcotest.fail "expected list blocks"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_list_marker_boundaries () =
  let document = parse_ok "- a\n+ b\n\n1. c\n2) d\n" in
  match document.blocks with
  | [
   { Ast.value = List [ { marker = "-"; content = [ { value = Text "a"; _ } ]; _ } ]; _ };
   { value = List [ { marker = "+"; content = [ { value = Text "b"; _ } ]; _ } ]; _ };
   { value = List [ { marker = "1."; content = [ { value = Text "c"; _ } ]; _ } ]; _ };
   { value = List [ { marker = "2)"; content = [ { value = Text "d"; _ } ]; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected marker changes to split lists"

let test_ordered_non_one_does_not_interrupt_paragraph () =
  match (parse_ok "Paragraph\n2. not a list item\n").blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Text "Paragraph"; _ };
           { value = Soft_break; _ };
           { value = Text "2. not a list item"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected non-1 ordered marker not to interrupt paragraph"

let test_task_list_marker_edge_cases () =
  let document = parse_ok "- [ ]\n- [x] \n  task\n- [x]\ttab\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           { checked = Some false; content = []; _ };
           { checked = Some true; content = [ { value = Text "task"; _ } ]; _ };
           { checked = Some true; content = [ { value = Text "tab"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected empty and tab-separated task markers"

let test_list_lazy_blank_and_hard_break_continuations () =
  let lazy_doc = parse_ok "- foo\nbar\n" in
  (match lazy_doc.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content =
               [
                 { value = Text "foo"; _ };
                 { value = Soft_break; _ };
                 { value = Text "bar"; _ };
               ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected lazy continuation in list item");
  let loose_doc = parse_ok "- a\n\n- b\n" in
  (match loose_doc.blocks with
  | [
   {
     Ast.value =
       List
         [
           { content = [ { value = Text "a"; _ } ]; _ };
           { content = [ { value = Text "b"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected blank line between sibling list items");
  let hard_doc = parse_ok "- a  \n  b\n" in
  match hard_doc.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content =
               [
                 { value = Text "a"; _ };
                 { value = Hard_break; _ };
                 { value = Text "b"; _ };
               ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected hard break inside list item"

let test_frontmatter_errors () =
  match Parser.parse "---\ntitle without separator\n---\n" with
  | Ok _ -> Alcotest.fail "expected parse error"
  | Error error ->
      Alcotest.(check string)
        "message" "frontmatter line must contain ':'" (Parse_error.message error)

let test_frontmatter_error_position () =
  match Parser.parse "---\nok: 1\nbad line\n---\n" with
  | Ok _ -> Alcotest.fail "expected parse error"
  | Error error ->
      check_position "bad frontmatter line" (Parse_error.position error) 10 18

let test_frontmatter_rejects_yaml_features () =
  let cases =
    [
      ("anchor", "---\nkey: &anchor value\n---\n", "frontmatter anchors are not supported");
      ("alias", "---\nkey: *anchor\n---\n", "frontmatter aliases are not supported");
      ("tag", "---\nkey: !Thing value\n---\n", "frontmatter tags are not supported");
      ("trailing anchor", "---\nkey: value &anchor\n---\n", "frontmatter anchors are not supported");
      ("trailing tag", "---\nkey: value !Thing\n---\n", "frontmatter tags are not supported");
      ("flow alias", "---\nkey: { nested: *anchor }\n---\n", "frontmatter aliases are not supported");
      ("list tag", "---\nkey: [one, !Thing two]\n---\n", "frontmatter tags are not supported");
    ]
  in
  List.iter
    (fun (name, source, message) ->
      match Parser.parse source with
      | Ok _ -> Alcotest.failf "expected %s parse error" name
      | Error error -> Alcotest.(check string) name message (Parse_error.message error))
    cases

let test_frontmatter_multiline_list () =
  let document = parse_ok "---\ntags:\n  - one\n  - two\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("tags", Yaml_list [ Yaml_string "one"; Yaml_string "two" ]) ]; _ } ->
      ()
  | _ -> Alcotest.fail "expected multiline YAML list"

let test_frontmatter_nested_object () =
  let document =
    parse_ok
      "---\nmeta:\n  owner: ribelo\n  flags:\n    - parser\n    - vault\nflow: {a: 1, b: true}\n---\nbody\n"
  in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ( "meta",
              Yaml_object
                [
                  ("owner", Yaml_string "ribelo");
                  ("flags", Yaml_list [ Yaml_string "parser"; Yaml_string "vault" ]);
                ] );
            ( "flow",
              Yaml_object [ ("a", Yaml_number "1"); ("b", Yaml_bool true) ] );
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected nested YAML object"

let test_frontmatter_list_objects_and_escapes () =
  let document =
    parse_ok
      "---\nitems:\n  - key: \"line\\nvalue\"\n    flag: true\nquoted: \"a \\\"quote\\\" and \\\\ slash\"\n---\nbody\n"
  in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ( "items",
              Yaml_list
                [
                  Yaml_object
                    [
                      ("key", Yaml_string "line\nvalue");
                      ("flag", Yaml_bool true);
                    ];
                ] );
            ("quoted", Yaml_string "a \"quote\" and \\ slash");
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected YAML list object and unescaped string"

let test_frontmatter_invalid_dates_are_strings () =
  let source =
    "---\ndates:\n  - 2026-13-01\n  - 2026-02-30\nflow: {bad: 2026-00-01}\n---\nbody\n"
  in
  match (parse_ok source).frontmatter with
  | Some
      {
        Ast.fields =
          [
            ( "dates",
              Yaml_list
                [ Yaml_string "2026-13-01"; Yaml_string "2026-02-30" ] );
            ("flow", Yaml_object [ ("bad", Yaml_string "2026-00-01") ]);
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected invalid ISO-shaped dates to remain strings"

let test_caret_inside_word_is_text_not_block_id () =
  let doc = parse_ok "E = mc^2\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "E = mc^2"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "caret exponent parsed as block id"

let test_url_fragment_is_not_tag () =
  let doc = parse_ok "See https://example.com/#anchor\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "no tag" false
        (List.exists
           (fun (i : Ast.inline) ->
              match i.value with Tag "anchor" -> true | _ -> false)
           inlines)
  | _ -> Alcotest.fail "unexpected AST"

let test_multiline_setext_heading () =
  let doc = parse_ok "Foo\nbar\n---\n" in
  match doc.blocks with
  | [ { Ast.value =
          Heading { level = 2;
                    content = [ { value = Text "Foo"; _ };
                                { value = Soft_break; _ };
                                { value = Text "bar"; _ } ] }; _ } ] ->
      ()
  | _ -> Alcotest.fail "multi-line setext heading parsed incorrectly"

let test_setext_commonmark_marker_rules () =
  let heading_text content =
    List.fold_left
      (fun acc (inline : Ast.inline) ->
        match inline.value with
        | Text text -> acc ^ text
        | Soft_break | Hard_break -> acc ^ "\n"
        | _ -> acc)
      "" content
  in
  let expect_not_heading source =
    match (parse_ok source).blocks with
    | [ { Ast.value = Heading _; _ } ] ->
        Alcotest.failf "unexpected setext heading for %S" source
    | _ -> ()
  in
  List.iter expect_not_heading
    [
      "\tFoo\n---\n";
      "Foo\n\t---\n";
      "    Foo\n---\n";
      "Foo\n    ---\n";
      "Foo\n= =\n";
      "Foo\n--- -\n";
    ];
  (match (parse_ok "Foo\n- -\n").blocks with
  | [ { Ast.value = Paragraph _; _ }; { value = List _; _ } ] -> ()
  | _ -> Alcotest.fail "expected dash pair to parse as paragraph then list");
  (match (parse_ok "Foo\n- - -\n").blocks with
  | [ { Ast.value = Paragraph _; _ }; { value = Thematic_break; _ } ] -> ()
  | _ -> Alcotest.fail "expected spaced triple dash to parse as thematic break");
  List.iter
    (fun (source, expected) ->
      match (parse_ok source).blocks with
      | [ { Ast.value = Heading { level = 2; content }; _ } ] ->
          Alcotest.(check string) "setext content" expected (heading_text content)
      | _ -> Alcotest.failf "expected setext heading for %S" source)
    [
      ("  Foo\n---\n", "Foo");
      ("Foo   \n---\n", "Foo");
      ("Foo\t\n---\n", "Foo");
      ("  Foo\n  bar\n---\n", "Foo\nbar");
      ("Foo\n-\n", "Foo");
    ]

let test_indented_footnote_definition () =
  let doc = parse_ok "   [^n]: footnote\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { label = "n"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "1-3 space indented footnote definition not recognized"

let test_malformed_reference_title_continuation_is_not_dropped () =
  let doc = parse_ok "[ref]: /url\n  \"unterminated\nText\n" in
  let rec text_of_inlines acc (inlines : Ast.inline list) =
    match inlines with
    | [] -> String.concat "" (List.rev acc)
    | i :: rest ->
        (match i.Ast.value with
         | Ast.Text text -> text_of_inlines (text :: acc) rest
         | _ -> text_of_inlines acc rest)
  in
  let text =
    match doc.blocks with
    | [ { Ast.value = Paragraph inlines; _ } ] -> text_of_inlines [] inlines
    | _ -> Alcotest.fail "expected paragraph containing malformed continuation"
  in
  let contains_substring ~needle haystack =
    let rec loop i =
      if i + String.length needle > String.length haystack then false
      else if String.sub haystack i (String.length needle) = needle then true
      else loop (i + 1)
    in
    loop 0
  in
  Alcotest.(check bool) "malformed title line preserved" true
    (contains_substring ~needle:"unterminated" text)

let test_frontmatter_unicode_escape_decoding () =
  let check source expected =
    match Parser.parse source with
    | Ok { Ast.frontmatter = Some { fields = [ ("title", Ast.Yaml_string value) ]; _ }; _ } ->
        Alcotest.(check string) "decoded title" expected value
    | Ok _ -> Alcotest.fail "unexpected AST"
    | Error e -> Alcotest.failf "parse error: %a" Parse_error.pp e
  in
  check "---\ntitle: \"\\u0041\"\n---\nbody\n" "A";
  check "---\ntitle: \"\\u00E9\"\n---\nbody\n" "é"

let test_frontmatter_list_object_empty_key_nested_value () =
  let document = parse_ok "---\nitems:\n  - key:\n      sub: value\n---\nbody\n" in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ( "items",
              Yaml_list
                [
                  Yaml_object
                    [ ("key", Yaml_object [ ("sub", Yaml_string "value") ]) ];
                ] );
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected nested object as empty list-object key value"

let test_frontmatter_list_colon_scalars_and_plain_punctuation () =
  let document =
    parse_ok "---\nlinks:\n  - https://example.com/a\nplain: R&D wow! A*\n---\nbody\n"
  in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ("links", Yaml_list [ Yaml_string "https://example.com/a" ]);
            ("plain", Yaml_string "R&D wow! A*");
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected colon URL and ordinary punctuation as scalars"

let test_frontmatter_plain_scalar_strips_inline_comment () =
  let document =
    parse_ok
      "---\ntitle: Hello # comment\nlanguage: C#\nquoted: \"Hello # not comment\"\n---\nbody\n"
  in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ("title", Yaml_string "Hello");
            ("language", Yaml_string "C#");
            ("quoted", Yaml_string "Hello # not comment");
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected plain scalar inline comment to be stripped"

let test_frontmatter_single_quoted_string_unescapes_quote () =
  let document = parse_ok "---\ntitle: 'It''s fine'\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("title", Yaml_string "It's fine") ]; _ } -> ()
  | _ -> Alcotest.fail "expected doubled quote in single-quoted string to unescape"

let test_frontmatter_yaml_feature_error_uses_row_position () =
  match Parser.parse "---\nok: 1\nbad: &anchor value\n---\nbody\n" with
  | Ok _ -> Alcotest.fail "expected unsupported YAML feature error"
  | Error error -> check_position "feature row" (Parse_error.position error) 10 28

let test_frontmatter_flow_object_rejects_empty_key () =
  match Parser.parse "---\nflow: { : value }\n---\nbody\n" with
  | Ok _ -> Alcotest.fail "expected empty flow key error"
  | Error error ->
      Alcotest.(check string) "message" "frontmatter key must not be empty"
        (Parse_error.message error)

let test_frontmatter_iso_date () =
  let document = parse_ok "---\ndate: 2026-05-27\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("date", Yaml_date "2026-05-27") ]; _ } -> ()
  | _ -> Alcotest.fail "expected ISO date frontmatter scalar"

let test_frontmatter_accepts_trailing_comma_in_flow_list () =
  (* YAML permits a trailing comma in flow lists; Nema's comma splitter must
     not reject [a,] as containing an empty item. *)
  let document = parse_ok "---\nlist: [a,]\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("list", Ast.Yaml_list [ Ast.Yaml_string "a" ]) ]; _ } ->
      ()
  | _ -> Alcotest.fail "expected trailing comma flow list to parse"

let test_frontmatter_accepts_trailing_comma_in_flow_object () =
  (* YAML permits a trailing comma in flow objects; Nema's comma splitter must
     not reject {a: 1,} as containing an empty field. *)
  let document = parse_ok "---\nobj: {a: 1,}\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("obj", Ast.Yaml_object [ ("a", Ast.Yaml_number "1") ]) ]; _ } ->
	      ()
	  | _ -> Alcotest.fail "expected trailing comma flow object to parse"

let test_frontmatter_rejects_malformed_object_keys () =
  List.iter
    (fun source ->
      match Parser.parse source with
      | Error _ -> ()
      | Ok _ -> Alcotest.failf "expected malformed frontmatter key rejection for %S" source)
    [
      "---\nobj: {\"\": 1}\n---\n";
      "---\nobj: {'': 1}\n---\n";
      "---\nobj: {a b: 1}\n---\n";
      "---\nobj: {a:b: 1}\n---\n";
      "---\nobj: {a]: 1}\n---\n";
      "---\na:b: value\n---\n";
    ]

let test_frontmatter_multiline_scalars_and_flow_collections () =
  let document =
    parse_ok
      "---\nplain: value\n  continuation\nquoted: \"value\n  continuation\"\nitems: [a,\n  b]\nmeta: {a: 1,\n  b: 2}\n---\nbody\n"
  in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ("plain", Ast.Yaml_string "value continuation");
            ("quoted", Ast.Yaml_string "value continuation");
            ("items", Ast.Yaml_list [ Ast.Yaml_string "a"; Ast.Yaml_string "b" ]);
            ( "meta",
              Ast.Yaml_object
                [ ("a", Ast.Yaml_number "1"); ("b", Ast.Yaml_number "2") ] );
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected folded scalar and multiline flow frontmatter values"

let test_frontmatter_rejects_malformed_number () =
  match Parser.parse "---\nversion: 1.2.3\n---\nbody\n" with
  | Ok _ -> Alcotest.fail "expected malformed number rejection"
  | Error error ->
      Alcotest.(check string)
        "malformed number" "frontmatter number is malformed" (Parse_error.message error)

let test_frontmatter_accepts_dot_prefixed_number () =
  (* YAML allows numbers like .5 (no leading zero); is_number must accept them. *)
  let document = parse_ok "---\nvalue: .5\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("value", Ast.Yaml_number ".5") ]; _ } -> ()
  | _ -> Alcotest.fail "expected .5 to parse as a number"

let test_frontmatter_accepts_minus_dot_prefixed_number () =
  (* YAML allows numbers like -.5; is_number must accept them. *)
  let document = parse_ok "---\nvalue: -.5\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("value", Ast.Yaml_number "-.5") ]; _ } -> ()
  | _ -> Alcotest.fail "expected -.5 to parse as a number"

let test_frontmatter_accepts_scientific_notation () =
  (* YAML allows scientific notation like .5e2; is_number must accept them
     and Json_view must render them as Float without crashing. *)
  let document = parse_ok "---\nvalue: .5e2\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("value", Ast.Yaml_number ".5e2") ]; _ } ->
      (match Json_view.yaml (Ast.Yaml_number ".5e2") with
      | Output.Json.Float 50.0 -> ()
      | other -> Alcotest.failf "expected Float 50.0, got %s" (Output.Json.to_string other))
  | _ -> Alcotest.fail "expected .5e2 to parse as a number"

let test_json_view_yaml_number_scientific_notation () =
  (* Json_view.number must recognize scientific notation as a float, not fall
     back to string just because there is no decimal point. *)
  match Json_view.yaml (Ast.Yaml_number "1e10") with
  | Output.Json.Float value ->
      Alcotest.(check (float 1e-6)) "scientific notation float" 1e10 value
  | other ->
      Alcotest.failf "expected Float for 1e10, got %s"
        (Output.Json.to_string other)

let test_json_view_yaml_number_positive_sign () =
  (* Json_view.number must accept an explicit plus sign as an integer. *)
  match Json_view.yaml (Ast.Yaml_number "+5") with
  | Output.Json.Int value -> Alcotest.(check int) "positive int" 5 value
  | other ->
      Alcotest.failf "expected Int for +5, got %s" (Output.Json.to_string other)

let test_emitter_math_span_escapes_dollar () =
  (* Math span contents containing a literal '$' must be escaped on emission so
     the re-parser does not close the span early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Math_span "x $ y";
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Math_span "x $ y"; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_markdown_link_destination_escapes_paren () =
  (* Markdown link destinations containing ')' must be escaped on emission so
     the re-parser does not close the destination early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Markdown_link
                        {
                          label = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "label" } ];
                          destination = "url(x)y";
                          title = None;
                        };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "url(x)y"; _ }; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.failf "roundtrip changed destination to %S" destination
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_markdown_link_destination_unbalanced_paren_roundtrips () =
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Markdown_link
                        {
                          label = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "label" } ];
                          destination = "url)y";
                          title = None;
                        };
                  };
                ];
          };
        ];
    }
  in
  match Parser.parse (Emitter.emit document) with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "url)y"; _ }; _ } ]; _ } ]; _ } -> ()
  | Ok _ -> Alcotest.fail "destination with ')' did not roundtrip"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_markdown_note_links_are_collected_for_graph () =
  let document =
    parse_ok
      "[note](target.md) [heading](target.md#Heading) [spaced heading](target.md#Heading With Space) [block](target.md#^b) [same](#Local) [encoded](My%20Note.md) [encoded heading](My%20Note.md#Encoded%20Heading) [encoded block](My%20Note.md#^space%2Did) [external](https://example.com) [asset](image.png)\n"
  in
  let collected = Nema.Private.Indexer_ast_collect.blocks document.blocks in
  let has_link target heading block =
    List.exists
      (fun link ->
        String.equal link.Ast.target target
        && link.heading = heading && link.block = block)
      collected.markdown_links
  in
  Alcotest.(check bool) "target md" true
    (has_link "target.md" None None);
  Alcotest.(check bool) "heading fragment" true
    (has_link "target.md" (Some "Heading") None);
  Alcotest.(check bool) "spaced heading fragment" true
    (has_link "target.md" (Some "Heading With Space") None);
  Alcotest.(check bool) "block fragment" true
    (has_link "target.md" None (Some "b"));
  Alcotest.(check bool) "same-note fragment" true
    (has_link "" (Some "Local") None);
  Alcotest.(check bool) "percent-encoded target" true
    (has_link "My Note.md" None None);
  Alcotest.(check bool) "percent-encoded heading" true
    (has_link "My Note.md" (Some "Encoded Heading") None);
  Alcotest.(check bool) "percent-encoded block" true
    (has_link "My Note.md" None (Some "space-id"));
  Alcotest.(check int) "local markdown note links with decoded targets" 8
    (List.length collected.markdown_links)

let test_markdown_link_angle_destination_with_title_roundtrip () =
  let document = parse_ok "[x](<a b> \"t\")\n" in
  let emitted = Emitter.emit document in
  let reparsed = parse_ok emitted in
  match reparsed.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value =
               Markdown_link
                 {
                   destination = "a b";
                   title = Some "t";
                   _;
                 };
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination; title; _ }; _ } ]; _ } ] ->
      Alcotest.failf "roundtrip changed link to destination=%S title=%a"
        destination (Fmt.option Fmt.string) title
  | _ -> Alcotest.fail "unexpected reparsed shape"

let rec inline_texts inlines =
  List.map
    (fun (i : Ast.inline) ->
      match i.Ast.value with Text t -> t | _ -> Alcotest.fail "expected Text")
    inlines

let test_emitter_image_alt_escapes_bracket () =
  (* Image alt text containing ']' must be escaped on emission so the
     re-parser does not close the alt label early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Image
                        {
                          alt = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a]b" } ];
                          destination = "img.png";
                          title = None;
                        };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Image { alt; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "alt text roundtrips" "a]b"
        (String.concat "" (inline_texts alt))
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_commonmark_extra_inlines () =
  let document =
    parse_ok
      "![alt](image.png \"Image title\") <https://example.com> <span>html</span>\nsoft\nbreak\n_under_ __strong__\\\nhard\n"
  in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Image { destination = "image.png"; title = Some "Image title"; _ }; _ };
           { value = Text " "; _ };
           { value = Autolink "https://example.com"; _ };
           { value = Text " "; _ };
           { value = Html_inline "<span>"; _ };
           { value = Text "html"; _ };
           { value = Html_inline "</span>"; _ };
           { value = Soft_break; _ };
           { value = Text "soft"; _ };
           { value = Soft_break; _ };
           { value = Text "break"; _ };
           { value = Soft_break; _ };
           { value = Emphasis [ { value = Text "under"; _ } ]; _ };
           { value = Text " "; _ };
           { value = Strong [ { value = Text "strong"; _ } ]; _ };
           { value = Hard_break; _ };
           { value = Text "hard"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected extra CommonMark inline constructors"

let test_nested_emphasis_and_strong () =
  let document = parse_ok "*a **b** c*\n\n***bold-italic***\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value =
               Emphasis
                 [
                   { value = Text "a "; _ };
                   { value = Strong [ { value = Text "b"; _ } ]; _ };
                   { value = Text " c"; _ };
                 ];
             _;
           };
         ];
     _;
   };
   {
     value =
       Paragraph
         [
           {
             value =
               Emphasis
                 [
                   {
                     value = Strong [ { value = Text "bold-italic"; _ } ];
                     _;
                   };
                 ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected nested emphasis/strong AST"

let test_inline_escapes_and_delimiter_flanking () =
  let document =
    parse_ok "\\*literal\\* and \\[link\\] and \\#tag and foo__bar__ and * not emphasis *\n"
  in
  match document.blocks with
  | [
   {
     Ast.value = Paragraph inlines;
     _;
   };
  ] ->
      let text =
        inlines
        |> List.map (fun (inline : Ast.inline) ->
             match inline with
             | { Ast.value = Text text; _ } -> text
             | _ -> Alcotest.fail "expected only text inlines")
        |> String.concat ""
      in
      Alcotest.(check string) "literal text"
        "*literal* and [link] and #tag and foo__bar__ and * not emphasis *"
        text;
      let reparsed_text =
        match (parse_ok (Emitter.emit document)).blocks with
        | [ { Ast.value = Paragraph inlines; _ } ] ->
            inlines
            |> List.map (fun (inline : Ast.inline) ->
                 match inline with
                 | { Ast.value = Text text; _ } -> text
                 | _ -> Alcotest.fail "expected reparsed text inline")
            |> String.concat ""
        | _ -> Alcotest.fail "expected reparsed paragraph"
      in
      Alcotest.(check string) "escaped text roundtrip" text reparsed_text
  | _ -> Alcotest.fail "expected escapes and non-flanking delimiters as literal text"

let test_inline_delimiters_skip_opaque_constructs () =
  let document =
    parse_ok "**a `**` b** foo_bar_baz ==x `==` y== $x ` $ ` y$\n"
  in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Strong [ { value = Text "a "; _ }; { value = Code_span "**"; _ }; { value = Text " b"; _ } ]; _ };
           { value = Text " foo_bar_baz "; _ };
           { value = Highlight [ { value = Text "x "; _ }; { value = Code_span "=="; _ }; { value = Text " y"; _ } ]; _ };
           { value = Text " "; _ };
           { value = Math_span "x ` $ ` y"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected delimiter parsing to skip code spans and intraword underscores"

let test_trailing_block_id_ignores_trailing_spaces () =
  let document = parse_ok "  text ^id  \n" in
  match document.blocks with
  | [
   {
     Ast.block_id = Some "id";
     value = Paragraph [ { value = Text "  text"; _ } ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected trailing spaces after block id to be ignored"

let test_block_id_requires_whitespace_and_block_end () =
  List.iter
    (fun source ->
      match (parse_ok (source ^ "\n")).blocks with
      | [ { Ast.block_id = None; _ } ] -> ()
      | _ -> Alcotest.failf "expected %S not to extract a block id" source)
    [
      "text.^id";
      "!^id";
      "]]^id";
      ")^id";
      "2.^id";
      "^^id";
      "`code`^id";
      "*em*^id";
      "**bold**^id";
      "==mark==^id";
      "[[A]]^id";
      "[text](url)^id";
      "![alt](img.png)^id";
      "![[Note]]^id";
      "<https://x.com>^id";
      "<br>^id";
      "[^n]^id";
    ];
  match (parse_ok "before ^id after\n").blocks with
  | [ { Ast.value = Paragraph [ { value = Text "before ^id after"; _ } ]; block_id = None; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected middle block-id-looking text to stay literal"

let test_list_item_continuation_trailing_block_id () =
  match (parse_ok "- item\n  cont ^id\n").blocks with
  | [ { Ast.value = List [ item ]; _ } ] ->
      Alcotest.(check (option string)) "list item block id" (Some "id")
        item.block_id;
      (match item.content with
      | [ { value = Text "item"; _ }; { value = Soft_break; _ }; { value = Text "cont"; _ } ] ->
          ()
      | _ -> Alcotest.fail "expected continuation block id removed from item content")
  | _ -> Alcotest.fail "expected list item continuation block id"

let test_heading_block_id_requires_space_before_closing_hashes () =
  match (parse_ok "# Hi ^id###\n").blocks with
  | [ { Ast.value = Heading { level = 1; content = [ { value = Text "Hi ^id###"; _ } ] }; block_id = None; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected caret before content hashes to stay literal"

let test_math_span_delimiter_rules () =
  let document =
    parse_ok
      "Cost is $5 and \\$escaped\\$ but $x + y$ works and $ no math $ and $$blockish$$ stays\n"
  in
  match document.blocks with
  | [
   {
     Ast.value = Paragraph inlines;
     _;
   };
  ] ->
      let math_count =
        List.fold_left
          (fun count (inline : Ast.inline) ->
            match inline.Ast.value with Math_span _ -> count + 1 | _ -> count)
          0 inlines
      in
      let text =
        inlines
        |> List.map (fun (inline : Ast.inline) ->
             match inline with
             | { Ast.value = Text text; _ } -> text
             | { value = Math_span math; _ } -> "$" ^ math ^ "$"
             | _ -> Alcotest.fail "unexpected non-text inline")
        |> String.concat ""
      in
      Alcotest.(check int) "math span count" 1 math_count;
      Alcotest.(check string) "math literal text"
        "Cost is $5 and $escaped$ but $x + y$ works and $ no math $ and $$blockish$$ stays"
        text;
      let no_cross_break =
        parse_ok "$x\ny$\n"
      in
      let break_count =
        match no_cross_break.blocks with
        | [ { Ast.value = Paragraph inlines; _ } ] ->
            List.fold_left
              (fun count (inline : Ast.inline) ->
                match inline.value with Math_span _ -> count + 1 | _ -> count)
              0 inlines
        | _ -> 0
      in
      Alcotest.(check int) "math span line break count" 0 break_count;
      let adjacent = parse_ok "$a$$b$\n" in
      (match adjacent.blocks with
      | [ { Ast.value = Paragraph inlines; _ } ] -> (
          match
            List.find_map
              (fun (inline : Ast.inline) ->
                match inline.value with Math_span math -> Some math | _ -> None)
              inlines
          with
          | Some math -> Alcotest.(check string) "adjacent math close" "a" math
          | None -> Alcotest.fail "expected adjacent math span")
      | _ -> Alcotest.fail "expected adjacent math paragraph")
  | _ -> Alcotest.fail "expected math spans to reject escaped and whitespace delimiters"

let test_math_block_list_continuations () =
  let rec count_item (item : Ast.list_item) =
    count_math_blocks item.blocks
    + List.fold_left (fun count child -> count + count_item child) 0 item.children
  and count_math_blocks blocks =
    List.fold_left
      (fun count (block : Ast.block) ->
        match block.value with
        | Math_block _ -> count + 1
        | List items -> count + List.fold_left (fun acc item -> acc + count_item item) 0 items
        | Block_quote blocks | Callout { contents = blocks; _ } ->
            count + count_math_blocks blocks
        | _ -> count)
      0 blocks
  in
  List.iter
    (fun source ->
      let document = parse_ok source in
      Alcotest.(check int) "math block count" 1 (count_math_blocks document.blocks))
    [
      "- item\n  $$\n  x\n  $$\n";
      "- parent\n  - child\n    $$\n    x\n    $$\n";
      "- [ ] todo\n  $$\n  x\n  $$\n";
      "- item\n $$\n x\n $$\n";
      "> $$\nx\n> $$\n";
    ]

let test_first_line_thematic_break_not_frontmatter_error () =
  match (parse_ok "---\n").blocks with
  | [ { Ast.value = Thematic_break; _ } ] -> ()
  | _ -> Alcotest.fail "expected first-line thematic break"

let test_thematic_break_tabs_and_indented_code () =
  let expect_thematic source =
    match (parse_ok source).blocks with
    | [ { Ast.value = Thematic_break; _ } ] -> ()
    | _ -> Alcotest.failf "expected thematic break for %S" source
  in
  let expect_code ?(contents = "---") source =
    match (parse_ok source).blocks with
    | [ { Ast.value = Indented_code_block actual; _ } ] ->
        Alcotest.(check string) "code contents" contents actual
    | _ -> Alcotest.failf "expected indented code for %S" source
  in
  List.iter expect_thematic [ "-\t-\t-\n"; "*\t*\t*\n"; "_\t_\t_\n"; "- \t- \t-\n"; "-\t-\t-\t\n" ];
  expect_code "    ---\n";
  expect_code ~contents:"- - -" "    - - -\n";
  expect_code ~contents:" ---" "     ---\n";
  expect_code "\t---\n";
  expect_code ~contents:"\t---" "\t\t---\n";
  expect_code ~contents:" ---" "\t ---\n";
  match (parse_ok "- item\n\n      ---\n").blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             blocks = [ { value = Indented_code_block "---"; _ } ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected indented code block inside list item"

let test_unterminated_yaml_frontmatter_errors () =
  match Parser.parse "---\ntitle: Missing close\nbody\n" with
  | Ok _ -> Alcotest.fail "expected unterminated frontmatter error"
  | Error error ->
      Alcotest.(check string) "message" "frontmatter closing delimiter is missing"
        (Parse_error.message error)

let test_reference_links () =
  let document =
    parse_ok
      "See [the site][site], [collapsed][], [Über][über], and [inline](<https://example.com/inline> \"Inline title\").\n\n[site]: https://example.com \"Site title\"\n[collapsed]: /local 'Local title'\n[Über]: /unicode\n"
  in
  match document with
  | {
   Ast.references =
     [
       { label = "site"; destination = "https://example.com"; title = Some "Site title"; _ };
       { label = "collapsed"; destination = "/local"; title = Some "Local title"; _ };
       { label = "Über"; destination = "/unicode"; title = None; _ };
     ];
   blocks =
     [
       {
         value =
           Paragraph
             [
               { value = Text "See "; _ };
               { value = Markdown_link { destination = "https://example.com"; title = Some "Site title"; _ }; _ };
               { value = Text ", "; _ };
               { value = Markdown_link { destination = "/local"; title = Some "Local title"; _ }; _ };
               { value = Text ", "; _ };
               { value = Markdown_link { destination = "/unicode"; title = None; _ }; _ };
               { value = Text ", and "; _ };
               { value = Markdown_link { destination = "https://example.com/inline"; title = Some "Inline title"; _ }; _ };
               { value = Text "."; _ };
             ];
         _;
       };
     ];
   _;
  } ->
      ()
  | _ -> Alcotest.fail "expected reference links and definitions"

let test_indented_reference_definition () =
  (* Reference definitions may be indented up to three spaces and must still be
     collected and usable by reference links. *)
  let document = parse_ok "See [x][ref]\n\n   [ref]: /url\n" in
  let has_ref =
    List.exists
      (fun (d : Ast.reference_definition) ->
        d.label = "ref" && d.destination = "/url")
      document.references
  in
  Alcotest.(check bool) "indented reference collected" true has_ref;
  let has_link =
    List.exists
      (fun (b : Ast.block) ->
        match b.value with
        | Paragraph inlines ->
            List.exists
              (fun (i : Ast.inline) ->
                match i.value with
                | Ast.Markdown_link { destination = "/url"; _ } -> true
                | _ -> false)
              inlines
        | _ -> false)
      document.blocks
  in
  Alcotest.(check bool) "reference link resolves to /url" true has_link

let test_paragraph_stops_before_reference_definition () =
  let document = parse_ok "Paragraph\n[label]: https://example.com\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "Paragraph"; _ } ]; _ } ] ->
      Alcotest.(check int) "reference count" 1 (List.length document.references)
  | _ -> Alcotest.fail "expected reference definition outside paragraph"

let test_html_block_termination () =
  let document = parse_ok "<div>\nraw\n</div>\n\n# After\n<!-- note -->\nText\n" in
  match document.blocks with
  | [
   { Ast.value = Html_block "<div>\nraw\n</div>"; _ };
   { value = Heading { level = 1; content = [ { value = Text "After"; _ } ] }; _ };
   { value = Html_block "<!-- note -->"; _ };
   { value = Paragraph [ { value = Text "Text"; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected HTML block termination"

let test_html_block_commonmark_rules () =
  (match (parse_ok "<div>\n\ncontent\n</div>\n").blocks with
  | [
   { Ast.value = Html_block "<div>"; _ };
   { value = Paragraph [ { value = Text "content"; _ } ]; _ };
   { value = Html_block "</div>"; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected named HTML block to terminate at blank line");
  (match (parse_ok "<script>\nvar s = \"</script>\";\n</script>\n").blocks with
  | [ { Ast.value = Html_block "<script>\nvar s = \"</script>\";\n</script>"; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected script HTML block to close only at line start");
  (match (parse_ok "<![CDATA[\na > b\n]]>\n").blocks with
  | [ { Ast.value = Html_block "<![CDATA[\na > b\n]]>"; _ } ] -> ()
  | _ -> Alcotest.fail "expected CDATA HTML block to close at ]]>");
  match (parse_ok "<my-element>\ncontent\n</my-element>\n").blocks with
  | [ { Ast.value = Html_block "<my-element>\ncontent\n</my-element>"; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected standalone custom tag line to start HTML block"

let test_autolink_and_inline_html_at_line_start () =
  let document = parse_ok "<https://example.com>\n\n<span>inline</span>\n\n<divergent>\n" in
  match document.blocks with
  | [
   { Ast.value = Paragraph [ { value = Autolink "https://example.com"; _ } ]; _ };
   {
     value =
       Paragraph
         [
           { value = Html_inline "<span>"; _ };
           { value = Text "inline"; _ };
           { value = Html_inline "</span>"; _ };
         ];
     _;
	   };
	   { value = Html_block "<divergent>"; _ };
	  ] ->
	      ()
	  | _ -> Alcotest.fail "expected line-start autolink, inline HTML, and standalone HTML block"

let test_inline_html_preserves_gt_in_quoted_attribute () =
  (* Inline HTML with '>' inside a quoted attribute must not be split at that
     '>'; the parser must consume until the unquoted closing '>'. *)
  let document = parse_ok "<span title=\"a>b\">text</span>\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Html_inline "<span title=\"a>b\">"; _ }; { value = Text "text"; _ }; { value = Html_inline "</span>"; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      let desc =
        inlines |> List.map (fun (i : Ast.inline) ->
          match i.Ast.value with
          | Html_inline h -> Printf.sprintf "Html(%S)" h
          | Text t -> Printf.sprintf "Text(%S)" t
          | _ -> "other") |> String.concat ", "
      in
	      Alcotest.failf "parsed as %s" desc
	  | _ -> Alcotest.fail "unexpected reparsed shape"

let test_inline_html_special_delimiters () =
  let document =
    parse_ok "text <!-- a > b --> <?php if ($a > $b) ?> <![CDATA[ a > b ]]> more\n"
  in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Text "text "; _ };
           { value = Html_inline "<!-- a > b -->"; _ };
           { value = Text " "; _ };
           { value = Html_inline "<?php if ($a > $b) ?>"; _ };
           { value = Text " "; _ };
           { value = Html_inline "<![CDATA[ a > b ]]>"; _ };
           { value = Text " more"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected inline HTML comments, PI, and CDATA to use full closers"

let test_inline_html_is_opaque_for_emphasis () =
  match (parse_ok "*a <span title=\"*\">b* c*\n").blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value =
               Emphasis
                 [
                   { value = Text "a "; _ };
                   { value = Html_inline "<span title=\"*\">"; _ };
                   { value = Text "b"; _ };
                 ];
             _;
           };
           { value = Text " c*"; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected delimiter scan to skip asterisk inside HTML attribute"

let test_code_precedence_and_opaque_extensions () =
  let fence = String.make 3 (Char.chr 96) in
  let source =
    String.concat "\n"
      [
        "`#not-a-tag [[Nope]]` #tag";
        "";
        fence ^ "excalidraw";
        "# not a heading [[not-link]]";
        fence;
        "";
        "$$";
        "# not a tag";
        "$$";
        "";
      ]
  in
  let document = parse_ok source in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Code_span "#not-a-tag [[Nope]]"; _ };
           { value = Text " "; _ };
           { value = Tag "tag"; _ };
         ];
     _;
   };
   { value = Code_block { kind = Excalidraw; contents = "# not a heading [[not-link]]\n"; _ }; _ };
   { value = Math_block "# not a tag\n"; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected code precedence and opaque extension blocks"

let test_inferred_excalidraw_code_block_roundtrip () =
  let fence = String.make 3 (Char.chr 96) in
  let source = fence ^ "\ncontains excalidraw marker\n" ^ fence ^ "\n" in
  let document = parse_ok source in
  let emitted = Emitter.emit document in
  let reparsed = parse_ok emitted in
  Alcotest.(check bool) "inferred excalidraw roundtrip" true
    (Ast.equal_document document reparsed)

let test_fenced_code_precedes_setext () =
  let document = parse_ok "```vault/note.md\n---\n# not a heading\n" in
  match document.blocks with
  | [ { Ast.value = Code_block { info = Some "vault/note.md"; contents = "---\n# not a heading\n"; _ }; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected unterminated fenced code block, not setext heading"

let test_code_span_normalizes_line_endings () =
  let tick = String.make 1 (Char.chr 96) in
  let expect contents expected =
    let source = "start " ^ tick ^ contents ^ tick ^ " end" in
    match (parse_ok source).blocks with
    | [ { Ast.value = Paragraph inlines; _ } ] -> (
        match
          List.find_opt
            (fun (inline : Ast.inline) ->
              match inline.value with Code_span _ -> true | _ -> false)
            inlines
        with
        | Some { value = Code_span actual; _ } ->
            Alcotest.(check string) "code span" expected actual
        | _ -> Alcotest.failf "expected code span for %S" source)
    | _ -> Alcotest.failf "expected paragraph for %S" source
  in
  List.iter
    (fun (contents, expected) -> expect contents expected)
    [
      ("foo\nbar", "foo bar");
      ("\nfoo", " foo");
      ("foo\r\nbar", "foo bar");
      (" foo \n bar ", "foo   bar");
      ("foo  \nbar", "foo   bar");
    ]

let test_fenced_code_normalizes_content_indent_and_newlines () =
  let fence = String.make 3 (Char.chr 96) in
  let expect source expected =
    match (parse_ok source).blocks with
    | [ { Ast.value = Code_block { contents; _ }; _ } ] ->
        Alcotest.(check string) "code contents" expected contents
    | _ -> Alcotest.failf "expected fenced code block for %S" source
  in
  List.iter
    (fun (source, expected) -> expect source expected)
    [
      ("  " ^ fence ^ "\n  code\n  " ^ fence ^ "\n", "code\n");
      ("  " ^ fence ^ "\n code\n  " ^ fence ^ "\n", "code\n");
      ("  " ^ fence ^ "\n    code\n  " ^ fence ^ "\n", "  code\n");
      ("  " ^ fence ^ "\n  a\n b\n  c\n  " ^ fence ^ "\n", "a\nb\nc\n");
      (fence ^ "\r\nline1\r\nline2\r\n" ^ fence ^ "\r\n", "line1\nline2\n");
      (fence ^ "\r\nline\r\n", "line\n");
      ("  " ^ fence ^ "\n  a\n\n  b\n  " ^ fence ^ "\n", "a\n\nb\n");
    ];
  (match (parse_ok ("- item\n  " ^ fence ^ "\n  code\n  " ^ fence ^ "\n")).blocks with
  | [ { Ast.value = List [ { blocks = [ { value = Code_block { contents = "code\n"; _ }; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected list item to contain a fenced code block");
  match (parse_ok ("\t" ^ fence ^ "\n\tcode\n\t" ^ fence ^ "\n")).blocks with
  | [ { Ast.value = Indented_code_block contents; _ } ] ->
      Alcotest.(check string) "tab-indented fence contents" "```\ncode\n```" contents
  | _ -> Alcotest.fail "expected tab-indented fence to be indented code"

let test_variable_length_fenced_code () =
  let fence = String.make 3 (Char.chr 96) in
  let longer_fence = String.make 4 (Char.chr 96) in
  let source = fence ^ "ocaml\n# not heading\n" ^ longer_fence ^ "\n# Heading\n" in
  match (parse_ok source).blocks with
  | [
   { Ast.value = Code_block { fence = parsed_fence; info = Some "ocaml"; contents; _ }; _ };
   { value = Heading { level = 1; content = [ { value = Text "Heading"; _ } ] }; _ };
  ] ->
      Alcotest.(check string) "fence marker" fence parsed_fence;
      Alcotest.(check string) "code contents" "# not heading\n" contents
  | _ -> Alcotest.fail "expected 4-backtick fence to close symmetrically"

let test_code_span_backtick_runs_and_link_delimiters () =
  let source =
    "Span ``code ` inside`` and [nested [label]](https://example.test/a(b)c) ![alt [x]](img(a).png)\n"
  in
  let document = parse_ok source in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Text "Span "; _ };
           { value = Code_span "code ` inside"; _ };
           { value = Text " and "; _ };
           {
             value =
               Markdown_link
                 {
                   label = [ { value = Text "nested [label]"; _ } ];
                   destination = "https://example.test/a(b)c";
                   _;
                 };
             _;
           };
           { value = Text " "; _ };
           {
             value =
               Image
                 {
                   alt = [ { value = Text "alt [x]"; _ } ];
                   destination = "img(a).png";
                   _;
                 };
             _;
           };
         ];
     _;
   };
  ] ->
      let emitted = Emitter.emit document in
      let contains_code_span =
        let needle = "``code ` inside``" in
        let rec loop index =
          index + String.length needle <= String.length emitted
          && (String.sub emitted index (String.length needle) = needle
             || loop (index + 1))
        in
        loop 0
      in
      Alcotest.(check bool) "emitter keeps multi-backtick span" true
        contains_code_span
  | _ -> Alcotest.fail "expected code span and nested link/image delimiters"

let test_code_span_emit_backtick_roundtrip () =
  let tick = String.make 1 (Char.chr 96) in
  let cases = [ tick; tick ^ tick; "a" ^ tick; tick ^ "a"; " a " ] in
  List.iter
    (fun contents ->
      let document =
        {
          Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
          frontmatter = None;
          body_start = 0;
          references = [];
          blocks =
            [
              {
                position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                block_id = None;
                value =
                  Paragraph
                    [
                      {
                        position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                        value = Text "x ";
                      };
                      {
                        position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                        value = Code_span contents;
                      };
                      {
                        position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                        value = Text " y";
                      };
                    ];
              };
            ];
        }
      in
      let emitted = Emitter.emit document in
      match Parser.parse emitted with
      | Ok { blocks = [ { value = Paragraph [ { value = Text "x "; _ }; { value = Code_span reparsed; _ }; { value = Text " y"; _ } ]; _ } ]; _ } ->
          Alcotest.(check string) ("code span " ^ contents) contents reparsed
      | Ok _ -> Alcotest.failf "unexpected reparsed shape for %S: %S" contents emitted
      | Error error -> Alcotest.failf "failed to reparse %S: %a" emitted Parse_error.pp error)
    cases

let test_atx_heading_normalization_and_unclosed_positions () =
  let fence = String.make 3 (Char.chr 96) in
  let source = "   #\n   # ###\n   # Heading ###\n" ^ fence ^ "\ncode\n" in
  let document = parse_ok source in
  match document.blocks with
  | [
   { Ast.value = Heading { level = 1; content = [] }; _ };
   { value = Heading { level = 1; content = [] }; _ };
   { value = Heading { level = 1; content = [ { value = Text "Heading"; _ } ] }; _ };
   { value = Code_block _; position = code_pos; _ };
  ] ->
      Alcotest.(check string) "empty heading emit"
        ("#\n\n#\n\n# Heading\n\n" ^ fence ^ "\ncode\n" ^ fence ^ "\n")
        (Emitter.emit document);
      check_position "unclosed code" code_pos
        (String.length "   #\n   # ###\n   # Heading ###\n") (String.length source);
      let math_source = "$$\nmath\n" in
      (match (parse_ok math_source).blocks with
      | [ { Ast.value = Math_block _; position = math_pos; _ } ] ->
          check_position "unclosed math" math_pos 0 (String.length math_source)
      | _ -> Alcotest.fail "expected unclosed math block")
  | _ -> Alcotest.fail "expected normalized ATX headings and unclosed blocks"

let test_atx_heading_multiple_spaces_position () =
  match Parser.parse "#   [[Target]]\n" with
  | Ok { Ast.blocks = [ { value = Heading { content; _ }; _ } ]; _ } -> (
      match
        List.find_opt
          (fun (inline : Ast.inline) ->
            match inline.value with Wikilink _ -> true | _ -> false)
          content
      with
      | Some link -> check_position "heading wikilink" link.position 4 14
      | None -> Alcotest.fail "missing wikilink")
  | Ok _ -> Alcotest.fail "unexpected AST"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_fenced_code_rejects_invalid_closer () =
  let fence = String.make 3 (Char.chr 96) in
  let source =
    fence ^ "\nbody\n" ^ fence ^ " not-close\nstill code\n" ^ fence
    ^ "\n# After\n    " ^ fence ^ "\n"
  in
  match (parse_ok source).blocks with
  | [
   { Ast.value = Code_block { contents; _ }; _ };
   { value = Heading { level = 1; content = [ { value = Text "After"; _ } ] }; _ };
   { value = Indented_code_block _; _ };
  ] ->
      Alcotest.(check string) "invalid closer stays in code"
        ("body\n" ^ fence ^ " not-close\nstill code\n")
        contents
  | _ -> Alcotest.fail "expected trailing text and 4-space fence not to close code"

let test_nested_block_positions_use_original_source () =
  let quote_source = "> quoted ^qid\n" in
  (match (parse_ok quote_source).blocks with
  | [ { Ast.value = Block_quote [ { block_id = None; position; value = Paragraph [ { value = Text "quoted"; _ } ]; _ } ]; block_id = Some "qid"; _ } ] ->
      check_position "quoted paragraph" position 2 (String.length quote_source)
  | _ -> Alcotest.fail "expected quoted block id with original position");
  let callout_source = "> [!note] Title\n> body ^cid\n" in
  match (parse_ok callout_source).blocks with
  | [
   {
     Ast.value =
       Callout
         {
           title = [ { value = Text "Title"; position = title_pos } ];
           contents = [ { block_id = Some "cid"; position = body_pos; value = Paragraph [ { value = Text "body"; _ } ]; _ } ];
           _;
         };
     _;
   };
  ] ->
      check_position "callout title" title_pos 10 15;
      check_position "callout body" body_pos 18 (String.length callout_source)
  | _ -> Alcotest.fail "expected callout nested positions in original source"

let test_block_quote_lazy_continuations () =
  let document = parse_ok "> foo\nbar\n\n> baz\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Block_quote
         [
           {
             value =
               Paragraph
                 [
                   { value = Text "foo"; _ };
                   { value = Soft_break; _ };
                   { value = Text "bar"; _ };
                 ];
             _;
           };
           { value = Paragraph [ { value = Text "baz"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected block quote lazy continuations"

let test_callout_marker_and_block_id_rules () =
  (match (parse_ok "> [!] Title\n").blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph [ { value = Text "[!] Title"; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected empty callout kind to stay block quote");
  let document = parse_ok "> [! info]+ **Title ^callout-id**\n> - task\ncontinuation\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Callout
         {
           kind = "info";
           title = [ { value = Strong [ { value = Text "Title"; _ } ]; _ } ];
           contents =
             [
               {
                 value =
                   List
                     [
                       {
                         content =
                           [
                             { value = Text "task"; _ };
                             { value = Soft_break; _ };
                             { value = Text "continuation"; _ };
                           ];
                         _;
                       };
                     ];
                 _;
               };
             ];
         };
     block_id = Some "callout-id";
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected callout marker, title id, and lazy content"

let test_indented_blockquote_and_code_emit_newline () =
  let document = parse_ok "  > quoted\n" in
  (match document.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph [ { value = Text "quoted"; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected indented blockquote marker to be stripped");
  let fence = String.make 3 (Char.chr 96) in
  let emitted =
    Emitter.emit
      {
        Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
        frontmatter = None;
        body_start = 0;
        references = [];
        blocks =
          [
            {
              position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
              block_id = None;
              value = Code_block { fence; info = None; contents = "no newline"; kind = Generic };
            };
          ];
      }
  in
  Alcotest.(check string) "code fence separated" (fence ^ "\nno newline\n" ^ fence ^ "\n") emitted

let test_bracketed_dataview_field () =
  let document = parse_ok "[key:: **value**]\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value = Dataview_field { key = "key"; value = [ { value = Strong [ { value = Text "value"; _ } ]; _ } ] };
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected bracketed Dataview field"

let test_dataview_empty_key_stays_literal () =
  let document = parse_ok "[:: value]\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[:: value]"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected empty Dataview key to stay literal"

let test_dataview_value_does_not_recurse () =
  let document = parse_ok "[key:: a::b]\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value = Dataview_field { key = "key"; value = [ { value = Text "a::b"; _ } ] };
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected Dataview value colons as text"

let test_dataview_does_not_preempt_markdown_links () =
  let document =
    parse_ok
      "[ref]: /url\n\n[key:: value](dest.md) [key:: value][ref] [a [key:: value] b](dest.md)\n"
  in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Markdown_link { destination = "dest.md"; _ }; _ };
           { value = Text " "; _ };
           { value = Markdown_link { destination = "/url"; _ }; _ };
           { value = Text " "; _ };
           { value = Markdown_link { destination = "dest.md"; _ }; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected Markdown links to take precedence over Dataview"

let test_dataview_value_code_span_with_bracket () =
  let tick = String.make 1 (Char.chr 96) in
  let document = parse_ok ("[key:: " ^ tick ^ "]" ^ tick ^ "]\n") in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Dataview_field { key = "key"; value = [ { value = Code_span "]"; _ } ] }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected Dataview code span value containing bracket"

let test_dataview_unmatched_nested_bracket_stays_literal () =
  let document = parse_ok "[key:: [value]\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[key:: [value]"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected unmatched Dataview bracket to stay literal"

let test_frontmatter_flow_commas_and_block_scalars () =
  let document =
    parse_ok
      "---\naliases: [\"a,b\", c]\nmeta: {nested: [x, y], quoted: \"q,r\"}\n---\nbody\n"
  in
  (match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ("aliases", Yaml_list [ Yaml_string "a,b"; Yaml_string "c" ]);
            ( "meta",
              Yaml_object
                [
                  ("nested", Yaml_list [ Yaml_string "x"; Yaml_string "y" ]);
                  ("quoted", Yaml_string "q,r");
                ] );
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected quoted and nested flow values");
  match Parser.parse "---\nbody: |\n  text\n---\n" with
  | Ok _ -> Alcotest.fail "expected block scalar rejection"
  | Error error ->
      Alcotest.(check string)
        "block scalar message" "frontmatter block scalars are not supported"
        (Parse_error.message error)

let test_frontmatter_rejects_malformed_flow_and_keys () =
  let expect_error label source =
    match Parser.parse source with
    | Ok _ -> Alcotest.failf "%s unexpectedly parsed" label
    | Error _ -> ()
  in
  expect_error "anchor key" "---\n&anchor: value\n---\n";
  expect_error "tag key" "---\n!tag: value\n---\n";
  expect_error "empty flow list item" "---\nitems: [a,,b]\n---\n";
  expect_error "colonless flow object field" "---\nmeta: {a, b: c}\n---\n";
  let document = parse_ok "---\nmeta: {\"a:b\": 1}\n---\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("meta", Yaml_object [ ("a:b", Yaml_number "1") ]) ]; _ } -> ()
  | _ -> Alcotest.fail "expected quoted flow object key containing colon"

let check_position_bounds label source_length position =
  let start_offset = Position.start_offset position in
  let end_offset = Position.end_offset position in
  if start_offset < 0 || end_offset < start_offset || end_offset > source_length then
    Alcotest.failf "%s has invalid position %d..%d for source length %d"
      label start_offset end_offset source_length

let rec check_inline_positions source_length (inline : Ast.inline) =
  check_position_bounds "inline" source_length inline.position;
  match inline.value with
  | Emphasis children | Strong children | Highlight children ->
      List.iter (check_inline_positions source_length) children
  | Markdown_link { label; _ } ->
      List.iter (check_inline_positions source_length) label
  | Image { alt; _ } -> List.iter (check_inline_positions source_length) alt
  | Dataview_field { value; _ } ->
      List.iter (check_inline_positions source_length) value
  | Text _ | Code_span _ | Autolink _ | Html_inline _ | Soft_break | Hard_break
  | Wikilink _ | Embed _ | Tag _ | Block_id _ | Math_span _ | Footnote_ref _ ->
      ()

let rec check_list_item_positions source_length (item : Ast.list_item) =
  check_position_bounds "list item" source_length item.position;
  List.iter (check_inline_positions source_length) item.content;
  List.iter (check_list_item_positions source_length) item.children;
  List.iter (check_block_positions source_length) item.blocks

and check_block_positions source_length (block : Ast.block) =
  check_position_bounds "block" source_length block.position;
  match block.value with
  | Heading { content; _ } | Paragraph content ->
      List.iter (check_inline_positions source_length) content
  | Callout { title; contents; _ } ->
      List.iter (check_inline_positions source_length) title;
      List.iter (check_block_positions source_length) contents
  | Block_quote contents -> List.iter (check_block_positions source_length) contents
  | List items -> List.iter (check_list_item_positions source_length) items
  | Footnote_def { content; _ } ->
      List.iter (check_inline_positions source_length) content
  | Thematic_break | Code_block _ | Indented_code_block _ | Math_block _
  | Html_block _ ->
      ()

let rec fixture_files root =
  Sys.readdir root |> Array.to_list
  |> List.sort String.compare
  |> List.concat_map (fun name ->
         let path = Filename.concat root name in
         if Sys.is_directory path then fixture_files path
         else if Filename.check_suffix name ".md" then [ path ]
         else [])

let test_fixture_positions_are_bounded () =
  fixture_files "fixtures"
  |> List.iter (fun path ->
         let source = In_channel.with_open_bin path In_channel.input_all in
         let document = parse_ok source in
         let source_length = String.length source in
         check_position_bounds (path ^ " document") source_length document.position;
         Option.iter
           (fun (frontmatter : Ast.frontmatter) ->
             check_position_bounds (path ^ " frontmatter") source_length
               frontmatter.position)
           document.frontmatter;
         List.iter
           (fun (reference : Ast.reference_definition) ->
             check_position_bounds (path ^ " reference") source_length
               reference.position)
           document.references;
         List.iter (check_block_positions source_length) document.blocks)

let test_fixture_roundtrip () =
  let root = "fixtures" in
  let files = fixture_files root in
  Alcotest.(check bool) "fixtures exist" true (files <> []);
  List.iter
    (fun path ->
      let source = In_channel.with_open_bin path In_channel.input_all in
      let first = parse_ok source in
      let emitted = Emitter.emit first in
      let second = parse_ok emitted in
      if not (Ast.equal_document first second) then
        Alcotest.failf "round-trip changed AST for %s\nEmitted:\n%s" path emitted)
    files

let read_all fd =
  let buffer = Buffer.create 128 in
  let bytes = Bytes.create 128 in
  let rec loop () =
    match Unix.read fd bytes 0 (Bytes.length bytes) with
    | 0 -> ()
    | count ->
        Buffer.add_subbytes buffer bytes 0 count;
        loop ()
  in
  loop ();
  Buffer.contents buffer

let capture_stderr fn =
  let read_fd, write_fd = Unix.pipe () in
  let stderr_copy = Unix.dup Unix.stderr in
  let restored = ref false in
  Fun.protect
    ~finally:(fun () ->
      if not !restored then Unix.dup2 stderr_copy Unix.stderr;
      Unix.close stderr_copy)
    (fun () ->
      Unix.dup2 write_fd Unix.stderr;
      Unix.close write_fd;
      fn ();
      flush stderr;
      Unix.dup2 stderr_copy Unix.stderr;
      restored := true;
      let output = read_all read_fd in
      Unix.close read_fd;
      output)

let string_contains_substring needle haystack =
  let needle_length = String.length needle in
  let haystack_length = String.length haystack in
  let rec loop index =
    index + needle_length <= haystack_length
    && (String.sub haystack index needle_length = needle || loop (index + 1))
  in
  needle_length = 0 || loop 0

let test_output_json_compact_and_pretty () =
  let json =
    Output.Json.Object
      [
        ("kind", String "paragraph");
        ("text", String "line\nquote \"ok\"");
        ("items", List [ Bool true; Null; Int 3; Float 1.0 ]);
      ]
  in
  Alcotest.(check string) "compact"
    "{\"kind\":\"paragraph\",\"text\":\"line\\nquote \\\"ok\\\"\",\"items\":[true,null,3,1.0]}"
    (Output.Json.to_string json);
  Alcotest.(check string) "pretty"
    "{\n  \"kind\": \"paragraph\",\n  \"text\": \"line\\nquote \\\"ok\\\"\",\n  \"items\": [ true, null, 3, 1.0 ]\n}"
    (Output.Json.to_string ~pretty:true json)

let test_output_mode_tty_and_forced_flags () =
  Alcotest.(check bool) "pretty wins over json" true
    (Output.Mode.resolve ~json:(Some true) ~pretty:(Some true) ()
    = Output.Mode.Pretty);
  Alcotest.(check bool) "pretty forces pretty" true
    (Output.Mode.resolve ~json:None ~pretty:(Some true) () = Output.Mode.Pretty)

let test_output_stderr_modes () =
  let output =
    capture_stderr (fun () ->
        Output.Stderr.with_tty_check (fun () -> false) (fun () ->
            Output.Stderr.error "boom"))
  in
  Alcotest.(check bool) "error level" true
    (String.starts_with ~prefix:"{\"level\":\"error\"" output);
  Alcotest.(check bool) "message" true
    (string_contains_substring "\"message\":\"boom\"" output);
  Alcotest.(check bool) "timestamp" true
    (string_contains_substring "\"timestamp\":" output);
  Alcotest.(check bool) "line" true (String.ends_with ~suffix:"}\n" output);
  let plain =
    capture_stderr (fun () ->
        Output.Stderr.with_tty_check (fun () -> true) (fun () ->
            Output.Stderr.error "boom"))
  in
  Alcotest.(check string) "plain error" "nema: boom\n" plain

let test_output_exit_codes () =
  Alcotest.(check int) "ok" 0 (Output.Exit.code Ok);
  Alcotest.(check int) "usage" 64 (Output.Exit.code Usage_error);
  Alcotest.(check int) "needs sync" 65 (Output.Exit.code Needs_sync);
  Alcotest.(check int) "internal" 70 (Output.Exit.code Internal_error)

let json_field name fields =
  match List.assoc_opt name fields with
  | Some value -> value
  | None -> Alcotest.failf "missing JSON field %s" name

let json_kind = function
  | Output.Json.Object fields -> (
      match json_field "kind" fields with
      | String kind -> kind
      | _ -> Alcotest.fail "JSON kind must be a string")
  | _ -> Alcotest.fail "expected JSON object"

let test_json_view_document () =
  let fence = String.make 3 (Char.chr 96) in
  let source =
    String.concat "\n"
      [
        "---";
        "title: Test";
        "count: 2";
        "ratio: 1.5";
        "date: 2026-05-27";
        "flags: [true, false]";
        "---";
        "# Heading [[Target|Alias]]";
        "";
        fence ^ "mermaid";
        "graph TD";
        fence;
        "";
      ]
  in
  let document_json = Json_view.of_document (parse_ok source) in
  let fields =
    match document_json with
    | Output.Json.Object fields -> fields
    | _ -> Alcotest.fail "document JSON must be an object"
  in
  let yaml_fields =
    match json_field "frontmatter" fields with
    | Object frontmatter_fields -> (
        match json_field "fields" frontmatter_fields with
        | Object yaml_fields -> yaml_fields
        | _ -> Alcotest.fail "frontmatter fields must be an object")
    | _ -> Alcotest.fail "frontmatter must be an object"
  in
  Alcotest.(check string) "title" "Test"
    (match json_field "title" yaml_fields with
    | String value -> value
    | _ -> Alcotest.fail "title must be a string");
  Alcotest.(check int) "count" 2
    (match json_field "count" yaml_fields with
    | Int value -> value
    | _ -> Alcotest.fail "count must be an int");
  Alcotest.(check bool) "flags" true
    (match json_field "flags" yaml_fields with
    | List [ Bool true; Bool false ] -> true
    | _ -> false);
  match json_field "blocks" fields with
  | List [ heading; code ] ->
      Alcotest.(check string) "heading kind" "heading" (json_kind heading);
      Alcotest.(check string) "code kind" "code_fence" (json_kind code);
      (match code with
      | Object code_fields ->
          Alcotest.(check string) "code kind field" "mermaid"
            (match json_field "code_kind" code_fields with
            | String value -> value
            | _ -> Alcotest.fail "code_kind must be a string")
      | _ -> Alcotest.fail "code block must be an object")
  | _ -> Alcotest.fail "expected heading and code fence blocks"

let test_indexer_frontmatter_json_preserves_raw () =
  let source =
    String.concat "\n"
      [
        "---";
        "# preserved comment";
        "title: \"Quoted\"";
        "tags: [one, two]";
        "---";
        "# Body";
        "";
      ]
  in
  let document = parse_ok source in
  match Json_view.of_document document with
  | Object document_fields -> (
      match json_field "frontmatter" document_fields with
      | Object fields ->
          Alcotest.(check string) "raw frontmatter preserved"
            "# preserved comment\ntitle: \"Quoted\"\ntags: [one, two]\n"
            (match json_field "raw" fields with
            | String raw -> raw
            | _ -> Alcotest.fail "raw must be a string");
          (match json_field "fields" fields with
          | Object yaml_fields ->
              Alcotest.(check string) "parsed title still available" "Quoted"
                (match json_field "title" yaml_fields with
                | String title -> title
                | _ -> Alcotest.fail "title must be a string")
          | _ -> Alcotest.fail "fields must be an object")
      | _ -> Alcotest.fail "frontmatter JSON must be an object")
  | _ -> Alcotest.fail "document JSON must be an object"

let test_indexer_sections_unique_heading_ids () =
  let source =
    "# Same\nIntro\n## Same\nChild\n# Same\nAgain\n# !!!\nOther\n# !!!\n# École\n# école\n"
  in
  let document = parse_ok source in
  let sections =
    Private.Indexer_sections.build ~note_id:"note" ~source document.blocks
  in
  Alcotest.(check (list string))
    "heading ids"
    [ ""; "same"; "same-2"; "same-3"; "section"; "section-2"; "école"; "école-2" ]
    (List.map
       (fun (section : Private.Indexer_sections.indexed_section) ->
         section.heading_id)
       sections)

let test_indexer_sections_heading_id_excludes_block_id () =
  (* Section heading IDs must be derived from heading text only, not from a
     trailing block ID that is attached to the heading block. *)
  let source = "# Heading ^block-id\n" in
  let document = parse_ok source in
  let sections =
    Private.Indexer_sections.build ~note_id:"note" ~source document.blocks
  in
  match sections with
  | [ _synthetic; section ] ->
      Alcotest.(check string) "heading id ignores block id" "heading"
        section.heading_id
  | _ -> Alcotest.fail "expected synthetic and heading sections"

let test_nested_headings_are_indexed_as_sections () =
  let source = "> # Quoted\n> body\n" in
  let document = parse_ok source in
  let sections =
    Private.Indexer_sections.build ~note_id:"n" ~source document.blocks
  in
  Alcotest.(check bool) "quoted heading section exists" true
    (List.exists
       (fun (s : Private.Indexer_sections.indexed_section) ->
          s.heading = "Quoted" && s.level = 1)
       sections);
  let source = "- item\n  # Nested\n  body\n" in
  let document = parse_ok source in
  let sections =
    Private.Indexer_sections.build ~note_id:"n" ~source document.blocks
  in
  Alcotest.(check bool) "list item heading section exists" true
    (List.exists
       (fun (s : Private.Indexer_sections.indexed_section) ->
          s.heading = "Nested" && s.level = 1)
       sections)

let test_indexer_sections_preserve_whitespace_only_text () =
  let source = "  \n\t\n" in
  let document = parse_ok source in
  let sections =
    Private.Indexer_sections.build ~note_id:"note" ~source document.blocks
  in
  match sections with
  | [ section ] ->
      Alcotest.(check string) "synthetic text" source section.text
  | _ -> Alcotest.fail "expected one synthetic section"

let test_synthetic_section_preserves_leading_body_bytes () =
  let source = "\n# Heading\nbody\n" in
  let document = parse_ok source in
  let sections =
    Private.Indexer_sections.build ~body_start:0 ~note_id:"n" ~source
      document.blocks
  in
  match sections with
  | s0 :: _ ->
      Alcotest.(check int) "synthetic start" 0 s0.byte_start;
      Alcotest.(check string) "synthetic text" "\n" s0.text
  | [] -> Alcotest.fail "missing synthetic section"

let test_indexer_resolves_unicode_case_insensitively () =
  let candidates =
    [
      {
        Private.Indexer_link_resolver.id = "unicode";
        relative_path = "Notes/Überblick.md";
        filename = "Überblick.md";
        title = "Straße";
        aliases = [ "Résumé" ];
      };
    ]
  in
  Alcotest.(check (option string)) "filename" (Some "unicode")
    (Private.Indexer_link_resolver.resolve_candidate candidates "überblick");
  Alcotest.(check (option string)) "alias" (Some "unicode")
    (Private.Indexer_link_resolver.resolve_candidate candidates "résumé");
  Alcotest.(check (option string)) "title" (Some "unicode")
    (Private.Indexer_link_resolver.resolve_candidate candidates "straße")

let test_indexer_resolves_zettel_timestamp_stem () =
  (* A note stored as 202606191451-nbis.md resolves [[nbis]] via the clean stem
     (inv-n9xe); the raw timestamped stem still resolves too. *)
  let candidates =
    [
      {
        Private.Indexer_link_resolver.id = "nbis";
        relative_path = "tickers/202606191451-nbis.md";
        filename = "202606191451-nbis.md";
        title = "Nebius Group";
        aliases = [];
      };
    ]
  in
  Alcotest.(check (option string)) "clean stem resolves" (Some "nbis")
    (Private.Indexer_link_resolver.resolve_candidate candidates "nbis");
  Alcotest.(check (option string)) "raw timestamped stem resolves"
    (Some "nbis")
    (Private.Indexer_link_resolver.resolve_candidate candidates "202606191451-nbis")

let test_display_width_counts_cells_not_bytes () =
  Alcotest.(check int) "ascii" 3 (Nema.Unicode_string.display_width "abc");
  Alcotest.(check int) "acute e" 1 (Nema.Unicode_string.display_width "\195\169");
  Alcotest.(check int) "cjk" 4 (Nema.Unicode_string.display_width "\230\151\165\230\156\172")

let test_link_resolution_normalizes_unicode () =
  let composed = "Caf\195\169" in
  let decomposed = "Cafe\204\129" in
  let candidates =
    [
      {
        Private.Indexer_link_resolver.id = "cafe";
        relative_path = "cafe.md";
        filename = "cafe.md";
        title = composed;
        aliases = [];
      };
    ]
  in
  Alcotest.(check (option string)) "unicode-equivalent title resolves"
    (Some "cafe")
    (Private.Indexer_link_resolver.resolve_candidate candidates decomposed)

let test_read_snapshot_stable_read_returns_ok () =
  let tmp = Filename.temp_file "nema-freshness" ".md" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove tmp with _ -> ()) (fun () ->
      let content = String.make 100 'a' in
      let oc = open_out_bin tmp in
      output_string oc content;
      close_out oc;
      (match Private.Indexer_freshness.read_snapshot tmp with
       | Ok { source; _ } ->
           Alcotest.(check string) "stable read" content source
       | Error error ->
           Alcotest.failf "stable read failed: %a"
             Private.Indexer_freshness.pp_error error))

let test_health_check_json () =
  let check =
    Health.make ~id:"inv-h1dc" ~severity:Health.Error ~status:Health.Fail
      ~message:"missing index" ~remediation:"run nema rebuild" ()
  in
  Alcotest.(check string) "health json"
    "{\"id\":\"inv-h1dc\",\"severity\":\"error\",\"status\":\"fail\",\"message\":\"missing index\",\"remediation\":\"run nema rebuild\"}"
    (Health.check_to_json check |> Output.Json.to_string)

let mkdir_p path =
  let rec loop path =
    if path = "" || Sys.file_exists path then ()
    else (
      loop (Filename.dirname path);
      Unix.mkdir path 0o755)
  in
  loop path

let write_file path contents =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel contents)

let temp_dir name =
  let rec attempt n =
    let base =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "nema-%s-%d-%d" name (Random.bits ()) n)
    in
    try
      Unix.mkdir base 0o755;
      base
    with Unix.Unix_error (Unix.EEXIST, _, _) -> attempt (n + 1)
  in
  attempt 0

let kind_folder kind config =
  match Config.find_note_kind config kind with
  | Some kind -> kind.Config.folder
  | None -> Alcotest.fail ("missing kind: " ^ kind)

let test_config_rejects_negative_max_file_size () =
  (* max_file_size_bytes must be non-negative; a negative value makes the
     indexer reject every file silently without a clear config error. *)
  let root = temp_dir "config-negative" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n" [ "[files]"; "max_file_size_bytes = -1"; "" ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "expected negative max_file_size_bytes to be rejected"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "mentions non-negative" true
        (string_contains_substring "non-negative" message
        || string_contains_substring "negative" message)

let test_config_rejects_source_path_traversal () =
  let root = temp_dir "config-source-traversal" in
  let workspace = Filename.concat root "workspace" in
  mkdir_p (Filename.concat workspace ".nema");
  write_file (Filename.concat workspace ".nema/config.toml")
    (String.concat "\n"
       [
         "default_vault = \"docs\"";
         "";
         "[vaults.docs]";
         "path = \"../outside\"";
         "";
       ]);
  match Config.load ~workspace_root:workspace with
  | Ok _ -> Alcotest.fail "expected source traversal to be rejected"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "mentions traversal" true
        (string_contains_substring "workspace-relative" message)

let test_config_rejects_values_on_non_enum_field () =
  let root = temp_dir "config-non-enum-values" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"notes\"";
         "";
         "[note.kinds.note.fields.status]";
         "type = \"string\"";
         "values = [\"open\", \"closed\"]";
         "";
       ]);
  match Config.load ~workspace_root:vault with
  | Error (Config.Invalid_value { key; _ }) ->
      Alcotest.(check string) "key"
        "note.kinds.note.fields.status.values" key
  | Ok _ -> Alcotest.fail "values on non-enum field was silently ignored"
  | Error error ->
      Alcotest.failf "unexpected error: %s" (Config.show_error error)

let test_default_config_is_kindless_starter () =
  let root = temp_dir "config-default-kindless" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file
    (Filename.concat vault ".nema/config.toml")
    Config.default_config_toml;
  match Config.load ~workspace_root:vault with
  | Error e ->
      Alcotest.failf "default config failed to load: %a" Config.pp_error e
  | Ok config ->
      Alcotest.(check int) "compiled default kinds" 0
        (List.length Config.default.note_kinds);
      Alcotest.(check int) "starter config kinds" 0
        (List.length config.note_kinds);
      Alcotest.(check bool) "starter has no note kind tables" false
        (string_contains_substring "[note.kinds." Config.default_config_toml)

let test_config_rejects_global_field_type_conflict () =
  let root = temp_dir "config-field-conflict" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.task]";
         "folder = \"tasks\"";
         "[note.kinds.task.fields.status]";
         "type = \"string\"";
         "[note.kinds.ticket]";
         "folder = \"tickets\"";
         "[note.kinds.ticket.fields.status]";
         "type = \"bool\"";
         "";
       ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "conflicting global field type was accepted"
  | Error error ->
      Alcotest.(check bool) "field conflict" true
        (string_contains_substring "workspace-global field name"
           (Config.show_error error))

let test_config_rejects_global_relation_shape_conflict () =
  let root = temp_dir "config-relation-conflict" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.task]";
         "folder = \"tasks\"";
         "[note.kinds.task.fields.depends_on]";
         "type = \"link\"";
         "relation = \"depends_on\"";
         "[note.kinds.ticket]";
         "folder = \"tickets\"";
         "[note.kinds.ticket.fields.blocked_by]";
         "type = \"link_list\"";
         "relation = \"depends_on\"";
         "";
       ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "conflicting global relation shape was accepted"
  | Error error ->
      Alcotest.(check bool) "relation conflict" true
        (string_contains_substring "workspace-global relation name"
           (Config.show_error error))

let test_config_rejects_structural_note_column_field () =
  let root = temp_dir "config-structural-field" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"notes\"";
         "[note.kinds.note.fields.path]";
         "type = \"string\"";
         "";
       ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "structural Note column field was accepted"
  | Error error ->
      Alcotest.(check bool) "structural collision" true
        (string_contains_substring "structural Note column"
           (Config.show_error error))

let test_config_accepts_universal_title_field () =
  let root = temp_dir "config-title-field" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"notes\"";
         "[note.kinds.note.fields.title]";
         "type = \"string\"";
         "";
       ]);
  match Config.load ~workspace_root:vault with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check (list string)) "title reuses existing column" []
        (List.map fst (Config.declared_scalar_fields config))

let test_config_rejects_negative_embedding_dimensions () =
  (* embedding.dimensions must be positive; zero or negative dimensions are
     meaningless for vector stores and would cause downstream failures. *)
  let root = temp_dir "config-emb-dim" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n" [ "[embedding]"; "dimensions = -128"; "" ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "expected negative embedding.dimensions to be rejected"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "mentions non-negative or positive" true
        (string_contains_substring "non-negative" message
        || string_contains_substring "positive" message)

let test_config_rejects_zero_embedding_dimensions () =
  (* embedding.dimensions must be strictly positive; zero dimensions produce
     empty vectors that break similarity queries. *)
  let root = temp_dir "config-emb-zero" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n" [ "[embedding]"; "dimensions = 0"; "" ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "expected zero embedding.dimensions to be rejected"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "mentions positive" true
        (string_contains_substring "positive" message
        || string_contains_substring "non-negative" message)

let test_config_rejects_empty_embedding_model () =
  let root = temp_dir "config-empty-emb-model" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [ "[embedding]"; "model = \"\""; "dimensions = 128"; "" ]);
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "expected empty embedding.model to be rejected"
  | Error (Config.Invalid_value { key; message }) ->
      Alcotest.(check string) "key" "embedding.model" key;
      Alcotest.(check string) "message" "must not be empty" message
  | Error error ->
      Alcotest.failf "unexpected error: %s" (Config.show_error error)

let test_config_context_isolation () =
  let root = temp_dir "config" in
  let global_config = Filename.concat root "xdg/nema/config.toml" in
  let vault = Filename.concat root "vault" in
  Unix.mkdir vault 0o755;
  Unix.mkdir (Filename.concat vault ".nema") 0o755;
  write_file global_config
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"global-notes\"";
         "extra_fields = true";
         "[files]";
         "max_file_size_bytes = 12";
         "[embedding]";
         "dimensions = 128";
         "";
       ]);
  write_file
    (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [ "[note.kinds.note]"; "folder = \"local-notes\""; "extra_fields = true"; "" ]);
  let putenv = Unix.putenv [@@alert "-unsafe_multidomain"] in
  putenv "XDG_CONFIG_HOME" (Filename.concat root "xdg");
  match Config.load ~workspace_root:vault with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check string) "local note folder" "local-notes"
        (kind_folder "note" config);
      Alcotest.(check int) "default file limit" (10 * 1024 * 1024)
        config.max_file_size_bytes;
      Alcotest.(check int) "default embedding dimensions" 2560
        config.embedding_dimensions;
      Alcotest.(check string) "default embedding model" "qwen/qwen3-embedding-4b"
        config.embedding_model

let test_global_workspace_resolution () =
  let root = temp_dir "global-workspace" in
  let global_config = Filename.concat root "xdg/nema/config.toml" in
  let workspace = Filename.concat root "workspace" in
  mkdir_p (Filename.concat workspace ".nema");
  write_file global_config
    ("workspace_root = \"" ^ workspace ^ "\"\n");
  write_file
    (Filename.concat workspace ".nema/config.toml")
    "[note.kinds.note]\nfolder = \"inbox\"\nextra_fields = true\n[files]\nmax_file_size_bytes = 12\n";
  let putenv = Unix.putenv [@@alert "-unsafe_multidomain"] in
  putenv "XDG_CONFIG_HOME" (Filename.concat root "xdg");
  match Vault.resolve Global with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok resolved ->
      Alcotest.(check string) "global workspace root" workspace resolved.root;
      Alcotest.(check string) "global note folder" "inbox"
        (kind_folder "note" resolved.config);
      Alcotest.(check int) "global file limit" 12
        resolved.config.max_file_size_bytes

let test_global_workspace_requires_configured_root () =
  let root = temp_dir "global-missing" in
  let global_config = Filename.concat root "xdg/nema/config.toml" in
  write_file global_config Config.default_config_toml;
  let putenv = Unix.putenv [@@alert "-unsafe_multidomain"] in
  putenv "XDG_CONFIG_HOME" (Filename.concat root "xdg");
  match Vault.resolve Global with
  | Ok _ -> Alcotest.fail "global workspace unexpectedly resolved without workspace_root"
  | Error error ->
      let message = Vault.show_error error in
      Alcotest.(check bool) "mentions missing global workspace" true
        (string_contains_substring "global workspace is not configured" message)

let test_vault_discovery_falls_back_to_global_config () =
  let root = temp_dir "global-fallback" in
  let global_config = Filename.concat root "xdg/nema/config.toml" in
  let workspace = Filename.concat root "workspace" in
  mkdir_p (Filename.concat workspace ".nema");
  write_file global_config
    (String.concat "\n" [ "workspace_root = \"" ^ workspace ^ "\""; "" ]);
  let putenv = Unix.putenv [@@alert "-unsafe_multidomain"] in
  putenv "XDG_CONFIG_HOME" (Filename.concat root "xdg");
  match Vault.discover_root ~cwd:root with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok found -> Alcotest.(check string) "global fallback root" workspace found

let test_auto_workspace_error_mentions_initialization () =
  let root = temp_dir "auto-workspace-error" in
  let cwd = Filename.concat root "uninitialized" in
  let global_config = Filename.concat root "xdg/nema/config.toml" in
  mkdir_p cwd;
  write_file global_config "vault_root = \"/tmp/old-nema-config\"\n";
  let putenv = Unix.putenv [@@alert "-unsafe_multidomain"] in
  putenv "XDG_CONFIG_HOME" (Filename.concat root "xdg");
  match Vault.resolve (Auto cwd) with
  | Ok _ -> Alcotest.fail "auto workspace unexpectedly resolved"
  | Error error ->
      let message = Vault.show_error error in
      Alcotest.(check bool) "mentions initialization" true
        (string_contains_substring "workspace is not initialized" message);
      Alcotest.(check bool) "mentions init command" true
        (string_contains_substring "nema init" message);
      Alcotest.(check bool) "keeps config detail" true
        (string_contains_substring "unknown config key: vault_root" message)

let test_config_rejects_bad_toml () =
  let root = temp_dir "bad-config" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    "[note.kinds.note\nfolder = \"x\"\n";
  match Config.load ~workspace_root:vault with
  | Ok _ -> Alcotest.fail "expected malformed TOML to fail"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "has parser location" true
        (string_contains_substring ".nema/config.toml:" message)

let test_config_rejects_unknown_and_wrong_type () =
  let root = temp_dir "strict-config" in
  let unknown = Filename.concat root "unknown" in
  let wrong = Filename.concat root "wrong" in
  mkdir_p (Filename.concat unknown ".nema");
  mkdir_p (Filename.concat wrong ".nema");
  write_file (Filename.concat unknown ".nema/config.toml") "surprise = true\n";
  write_file (Filename.concat wrong ".nema/config.toml")
    (String.concat "\n" [ "[files]"; "max_file_size_bytes = \"large\""; "" ]);
  (match Config.load ~workspace_root:unknown with
  | Ok _ -> Alcotest.fail "expected unknown config key to fail"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "unknown key" true
        (string_contains_substring "unknown config key: surprise" message));
  match Config.load ~workspace_root:wrong with
  | Ok _ -> Alcotest.fail "expected wrong config type to fail"
	  | Error error ->
	      let message = Config.show_error error in
	      Alcotest.(check bool) "wrong type" true
	        (string_contains_substring
	           "config key files.max_file_size_bytes must be an integer" message)

let test_config_kindless_kind () =
  let root = temp_dir "kindless-config" in
  let valid = Filename.concat root "valid" in
  let invalid = Filename.concat root "invalid" in
  mkdir_p (Filename.concat valid ".nema");
  mkdir_p (Filename.concat invalid ".nema");
  write_file (Filename.concat valid ".nema/config.toml")
    (String.concat "\n"
       [
         "[note]";
         "kindless_kind = \"note\"";
         "[note.kinds.note]";
         "folder = \"inbox\"";
         "extra_fields = true";
         "";
       ]);
  write_file (Filename.concat invalid ".nema/config.toml")
    (String.concat "\n"
       [
         "[note]";
         "kindless_kind = \"missing\"";
         "[note.kinds.note]";
         "folder = \"inbox\"";
         "extra_fields = true";
         "";
       ]);
  (match Config.load ~workspace_root:valid with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check (option string)) "kindless kind" (Some "note")
        config.kindless_kind;
      Alcotest.(check bool) "rules hash changes" true
        (not
           (String.equal (Config.index_rules_hash Config.default)
              (Config.index_rules_hash config))));
  match Config.load ~workspace_root:invalid with
  | Ok _ -> Alcotest.fail "unknown kindless kind unexpectedly accepted"
  | Error error ->
      Alcotest.(check bool) "unknown kindless kind" true
        (string_contains_substring
           "note.kindless_kind must name a configured note kind"
           (Config.show_error error))

let test_config_embedding_provider () =
  let root = temp_dir "provider-config" in
  let valid = Filename.concat root "valid" in
  let invalid = Filename.concat root "invalid" in
  mkdir_p (Filename.concat valid ".nema");
  mkdir_p (Filename.concat invalid ".nema");
  write_file (Filename.concat valid ".nema/config.toml")
    "[embedding]\nprovider = \"openrouter\"\n";
  write_file (Filename.concat invalid ".nema/config.toml")
    "[embedding]\nprovider = \"local\"\n";
  (match Config.load ~workspace_root:valid with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check string) "provider" "openrouter"
        config.embedding_provider);
  match Config.load ~workspace_root:invalid with
  | Ok _ -> Alcotest.fail "unsupported provider unexpectedly accepted"
  | Error error ->
      let message = Config.show_error error in
      Alcotest.(check bool) "provider rejected" true
        (string_contains_substring
           "embedding.provider must be \"openrouter\"" message)

let test_config_embeddings_default_disabled () =
  let root = temp_dir "embedding-disabled-config" in
  let defaulted = Filename.concat root "defaulted" in
  let enabled = Filename.concat root "enabled" in
  mkdir_p (Filename.concat defaulted ".nema");
  mkdir_p (Filename.concat enabled ".nema");
  write_file (Filename.concat defaulted ".nema/config.toml") "";
  write_file (Filename.concat enabled ".nema/config.toml")
    "[embedding]\nenabled = true\n";
  (match Config.load ~workspace_root:defaulted with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check bool) "default disabled" false
        config.embedding_enabled);
  match Config.load ~workspace_root:enabled with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check bool) "explicit enabled" true
        config.embedding_enabled

let test_config_embedding_runtime_settings () =
  let root = temp_dir "embedding-runtime-config" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n"
       [ "[embedding]"; "batch_size = 8"; "concurrency = 3"; "" ]);
  match Config.load ~workspace_root:vault with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check int) "batch size" 8 config.embedding_batch_size;
      Alcotest.(check int) "concurrency" 3 config.embedding_concurrency

let test_config_rejects_invalid_embedding_runtime_settings () =
  let root = temp_dir "embedding-runtime-invalid-config" in
  let batch = Filename.concat root "batch" in
  let concurrency = Filename.concat root "concurrency" in
  mkdir_p (Filename.concat batch ".nema");
  mkdir_p (Filename.concat concurrency ".nema");
  write_file (Filename.concat batch ".nema/config.toml")
    "[embedding]\nbatch_size = 0\n";
  write_file (Filename.concat concurrency ".nema/config.toml")
    "[embedding]\nconcurrency = 0\n";
  (match Config.load ~workspace_root:batch with
  | Ok _ -> Alcotest.fail "expected zero embedding.batch_size to be rejected"
  | Error error ->
      Alcotest.(check bool) "batch size rejected" true
        (string_contains_substring "embedding.batch_size must be positive"
           (Config.show_error error)));
  match Config.load ~workspace_root:concurrency with
  | Ok _ -> Alcotest.fail "expected zero embedding.concurrency to be rejected"
  | Error error ->
      Alcotest.(check bool) "concurrency rejected" true
        (string_contains_substring "embedding.concurrency must be positive"
           (Config.show_error error))

let test_config_search_backlinks_cap () =
  let root = temp_dir "config-backlinks" in
  let vault = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault ".nema");
  write_file (Filename.concat vault ".nema/config.toml")
    (String.concat "\n" [ "[search]"; "backlinks_cap = 2"; "" ]);
  match Config.load ~workspace_root:vault with
  | Error error -> Alcotest.fail (Config.show_error error)
  | Ok config ->
      Alcotest.(check int) "backlinks cap" 2 config.search_backlinks_cap

let test_embedding_config_hash () =
  let base = Embedding_config.of_config Config.default in
  let same = Embedding_config.of_config Config.default in
  let changed_model =
    Embedding_config.of_config
      { Config.default with embedding_model = "openrouter/other-model" }
  in
  let changed_dimensions =
    Embedding_config.of_config
      { Config.default with embedding_dimensions = 128 }
  in
  Alcotest.(check string) "stable hash" base.hash same.hash;
  Alcotest.(check bool) "model changes hash" true
    (not (String.equal base.hash changed_model.hash));
  Alcotest.(check bool) "dimensions change hash" true
    (not (String.equal base.hash changed_dimensions.hash));
  Alcotest.(check string) "document input" "search_document"
    base.document_input_type;
  Alcotest.(check string) "query input" "search_query" base.query_input_type

let test_vault_discovery_and_repo_root_config () =
  let root = temp_dir "discover" in
  let repo = Filename.concat root "repo" in
  let vault = Filename.concat repo "notes" in
  let nested = Filename.concat vault "a/b" in
  mkdir_p (Filename.concat repo ".nema");
  mkdir_p nested;
  write_file (Filename.concat repo ".nema/config.toml")
    (String.concat "\n"
       [
         "default_vault = \"notes\"";
         "";
         "[vaults.notes]";
         "path = \"notes\"";
         "";
       ]);
  (match Vault.discover_root ~cwd:repo with
  | Ok found -> Alcotest.(check string) "repo workspace marker" repo found
  | Error error -> Alcotest.fail (Vault.show_error error));
  match Vault.discover_root ~cwd:nested with
  | Ok found -> Alcotest.(check string) "nested workspace marker" repo found
  | Error error -> Alcotest.fail (Vault.show_error error)

let test_vault_walker_scope () =
  let root = temp_dir "walk" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root "a.md") "ok";
  write_file (Filename.concat vault_root "b.markdown") "ok";
  write_file (Filename.concat vault_root "c.txt") "skip";
  write_file (Filename.concat vault_root ".obsidian/hidden.md") "skip";
  write_file (Filename.concat vault_root ".hidden/hidden.md") "skip";
  write_file (Filename.concat vault_root "node_modules/pkg/file.md") "skip";
  write_file (Filename.concat vault_root "large.md") "12345";
  write_file (Filename.concat vault_root "bad.md") (String.make 1 (Char.chr 0xFF));
  write_file (Filename.concat vault_root "overlong.md")
    (String.init 2 (function 0 -> Char.chr 0xC0 | _ -> Char.chr 0xAF));
  write_file (Filename.concat vault_root "surrogate.md")
    (String.init 3 (function
      | 0 -> Char.chr 0xED
      | 1 -> Char.chr 0xA0
      | _ -> Char.chr 0x80));
  write_file (Filename.concat vault_root "max.md")
    (String.init 4 (function
      | 0 -> Char.chr 0xF4
      | 1 -> Char.chr 0x8F
      | 2 -> Char.chr 0xBF
      | _ -> Char.chr 0xBF));
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n" [ "[files]"; "max_file_size_bytes = 4"; "" ]);
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      let names =
        match Vault.walk_files vault with
        | Error error -> Alcotest.fail (Vault.show_error error)
        | Ok files -> List.map Filename.basename files
      in
      Alcotest.(check (list string)) "scoped markdown files"
        [ "a.md"; "b.markdown"; "max.md" ] names

let test_workspace_sources_include_vault_and_file () =
  let workspace = temp_dir "workspace-sources" in
  mkdir_p (Filename.concat workspace ".nema");
  mkdir_p (Filename.concat workspace "docs");
  mkdir_p (Filename.concat workspace "plans");
  write_file (Filename.concat workspace "README.md") "---\nkind: doc\n---\n# README\n";
  write_file (Filename.concat workspace "docs/architecture.md")
    "---\nkind: doc\n---\n# Architecture\n";
  write_file (Filename.concat workspace "plans/ignored.md")
    "---\nkind: doc\n---\n# Ignored\n";
  write_file
    (Filename.concat workspace ".nema/config.toml")
    (String.concat "\n"
       [
         "default_vault = \"docs\"";
         "";
         "[vaults.docs]";
         "path = \"docs\"";
         "";
         "[index.files.readme]";
         "path = \"README.md\"";
         "";
         "[note.kinds.doc]";
         "folder = \".\"";
         "extra_fields = true";
         "";
       ]);
  match Vault.resolve (Explicit workspace) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      let files =
        match Vault.walk_files vault with
        | Error error -> Alcotest.fail (Vault.show_error error)
        | Ok files ->
            files
            |> List.map (fun path ->
                   let prefix = workspace ^ Filename.dir_sep in
                   if String.starts_with ~prefix path then
                     String.sub path (String.length prefix)
                       (String.length path - String.length prefix)
                   else path)
            |> List.sort String.compare
      in
      Alcotest.(check (list string)) "configured sources"
        [ "README.md"; "docs/architecture.md" ] files

let test_vault_walker_respects_gitignore () =
  let workspace = temp_dir "walk-gitignore" in
  mkdir_p (Filename.concat workspace ".nema");
  mkdir_p (Filename.concat workspace "ignored-dir");
  write_file (Filename.concat workspace ".gitignore")
    (String.concat "\n" [ "ignored.md"; "ignored-dir/"; "*.tmp.md"; "" ]);
  write_file (Filename.concat workspace ".nema/config.toml") "";
  write_file (Filename.concat workspace "visible.md") "ok";
  write_file (Filename.concat workspace "ignored.md") "skip";
  write_file (Filename.concat workspace "match.tmp.md") "skip";
  write_file (Filename.concat workspace "ignored-dir/nested.md") "skip";
  match Vault.resolve (Explicit workspace) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      let names =
        match Vault.walk_files vault with
        | Error error -> Alcotest.fail (Vault.show_error error)
        | Ok files -> List.map Filename.basename files
      in
      Alcotest.(check (list string)) "gitignored files excluded"
        [ "visible.md" ] names

let test_vault_walker_gitignore_can_be_disabled () =
  let workspace = temp_dir "walk-gitignore-disabled" in
  mkdir_p (Filename.concat workspace ".nema");
  write_file (Filename.concat workspace ".gitignore") "ignored.md\n";
  write_file (Filename.concat workspace ".nema/config.toml")
    "[files]\nrespect_gitignore = false\n";
  write_file (Filename.concat workspace "visible.md") "ok";
  write_file (Filename.concat workspace "ignored.md") "included";
  match Vault.resolve (Explicit workspace) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      let names =
        match Vault.walk_files vault with
        | Error error -> Alcotest.fail (Vault.show_error error)
        | Ok files -> List.map Filename.basename files
      in
      Alcotest.(check (list string)) "gitignore disabled"
        [ "ignored.md"; "visible.md" ] names

let local_time year month day hour minute second =
  let tm =
    {
      Unix.tm_sec = second;
      tm_min = minute;
      tm_hour = hour;
      tm_mday = day;
      tm_mon = month - 1;
      tm_year = year - 1900;
      tm_wday = 0;
      tm_yday = 0;
      tm_isdst = false;
    }
  in
  fst (Unix.mktime tm)

let run_note_effect eff =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let rt = Eta_eio.Runtime.create ~sw ~clock:(Eio.Stdenv.clock env) () in
  match Eta.Runtime.run rt eff with
  | Eta.Exit.Ok value -> Ok value
  | Eta.Exit.Error error ->
      Error (Format.asprintf "%a" (Eta.Cause.pp Note.pp_error) error)

let test_note_slug () =
  Alcotest.(check string) "slug" "hello-ai-agents-2026"
    (Note.slug "Hello, AI Agents! 2026")

let test_note_parse_frontmatter_flag_scientific_notation () =
  (* Scientific notation without a decimal point like 1e10 must be classified as
     Number, not Bare, because it is a valid YAML float. *)
  match Note.parse_frontmatter_flag "value=1e10" with
  | Ok (_, Note.Number "1e10") -> ()
  | Ok (_, other) ->
      Alcotest.failf "expected Number 1e10, got %s"
        (Note.to_json other |> Output.Json.to_string)
  | Error error -> Alcotest.failf "parse failed: %s" (Note.show_error error)

let test_note_parse_frontmatter_flag_hex_literal () =
  (* Hexadecimal literals like 0x1A are not standard YAML numbers and must be
     classified as Bare, not Number. *)
  match Note.parse_frontmatter_flag "value=0x1A" with
  | Ok (_, Note.Bare "0x1A") -> ()
  | Ok (_, other) ->
      Alcotest.failf "expected Bare 0x1A, got %s"
        (Note.to_json other |> Output.Json.to_string)
  | Error error -> Alcotest.failf "parse failed: %s" (Note.show_error error)

let test_slug_policies () =
  Alcotest.(check string) "filename fallback" "note" (Private.Slug.filename "!!!");
  Alcotest.(check string) "empty heading slug" "" (Private.Slug.heading "!!!");
  Alcotest.(check string) "heading words" "hello-ai"
    (Private.Slug.heading "Hello AI");
  Alcotest.(check string) "Unicode heading slug" "zażółć-gęślą"
    (Private.Slug.heading "Zażółć gęślą");
  Alcotest.(check string) "Unicode heading lowercase" "école"
    (Private.Slug.heading "École");
  Alcotest.(check string) "Unicode heading lowercase stable" "école"
    (Private.Slug.heading "école");
  Alcotest.(check string) "Unicode heading punctuation as separator" "hello-world"
    (Private.Slug.heading "Hello—World 🙂")

let test_clean_stem_strips_zettel_timestamp () =
  Alcotest.(check string) "strips 12-digit timestamp prefix"
    "nbis" (Private.Slug.clean_stem "202606191451-nbis");
  Alcotest.(check string) "keeps disambiguation suffix"
    "nbis-2" (Private.Slug.clean_stem "202606191451-nbis-2");
  Alcotest.(check string) "untouched without timestamp"
    "citrini-let-there-be-light"
    (Private.Slug.clean_stem "citrini-let-there-be-light");
  Alcotest.(check string) "does not strip 11-digit prefix"
    "20260619145-nbis"
    (Private.Slug.clean_stem "20260619145-nbis");
  Alcotest.(check string) "does not strip digits inside the name"
    "202606191451"
    (Private.Slug.clean_stem "202606191451")

let test_vault_walker_skips_dotfiles () =
  (* walk_files must exclude files starting with '.' (dotfiles) at the vault
     root, consistent with how dot-directories are already excluded. *)
  let root = temp_dir "walk-dotfile" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root "visible.md") "ok";
  write_file (Filename.concat vault_root ".hidden.md") "should be skipped";
  write_file (Filename.concat vault_root ".nema/config.toml") "";
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      let names =
        match Vault.walk_files vault with
        | Error error -> Alcotest.fail (Vault.show_error error)
        | Ok files -> List.map Filename.basename files
      in
      Alcotest.(check (list string)) "dotfiles excluded" [ "visible.md" ] names

let test_vault_walker_fails_on_unreadable_dir () =
  (* An unreadable directory makes the listing incomplete. walk_files must fail
     loudly rather than return a partial list, which the indexer would treat as
     the full vault state and use to delete "missing" notes. *)
  if Unix.geteuid () = 0 then
    (* root ignores permission bits, so the directory stays readable. *)
    ()
  else begin
    let root = temp_dir "walk-unreadable" in
    let vault_root = Filename.concat root "vault" in
    mkdir_p (Filename.concat vault_root ".nema");
    let notes_dir = Filename.concat vault_root "notes" in
    mkdir_p notes_dir;
    write_file (Filename.concat notes_dir "a.md") "ok";
    write_file (Filename.concat vault_root ".nema/config.toml") "";
    match Vault.resolve (Explicit vault_root) with
    | Error error -> Alcotest.fail (Vault.show_error error)
    | Ok vault ->
        Unix.chmod notes_dir 0o000;
        let result = Vault.walk_files vault in
        Unix.chmod notes_dir 0o755;
        (match result with
        | Error (Vault.Scan_failed _) -> ()
        | Error other ->
            Alcotest.failf "unexpected error: %s" (Vault.show_error other)
        | Ok files ->
            Alcotest.failf "expected scan failure, got %d files"
              (List.length files))
  end

let test_vault_resolve_within_rejects_parent_escape () =
  (* A path that lexically starts with the vault root but escapes via '..' must
     be rejected; an in-vault path must be accepted. *)
  let root = temp_dir "resolve-within" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root "inside.md") "ok";
  write_file (Filename.concat root "outside.md") "nope";
  write_file (Filename.concat vault_root ".nema/config.toml") "";
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      (match
         Vault.resolve_within vault (Filename.concat vault_root "../outside.md")
       with
      | Ok p -> Alcotest.failf "expected '..' escape to be rejected, got %s" p
      | Error _ -> ());
      (match
         Vault.resolve_within vault (Filename.concat vault_root "inside.md")
       with
      | Ok _ -> ()
      | Error msg -> Alcotest.failf "in-vault path was rejected: %s" msg)

let test_embedding_payload_truncates_on_utf8_boundary () =
  Alcotest.(check string) "partial UTF-8 codepoint removed" "a"
    (Private.Indexer_embedding_queue.truncate_payload ~max_bytes:2
       ~section_id:"note#1" "aé")

let test_truncate_payload_rejects_negative_max_bytes () =
  Alcotest.check_raises "negative max_bytes"
    (Invalid_argument "max_bytes must be non-negative")
    (fun () ->
       ignore
         (Private.Indexer_embedding_queue.truncate_payload
            ~max_bytes:(-1) ~section_id:"s" ""))

let test_note_create_default_and_collision () =
  let root = temp_dir "note-default" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"zettelkasten\"";
         "extra_fields = true";
         "";
       ]);
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> (
      let now = local_time 2026 5 27 12 34 0 in
      match
        run_note_effect
          (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000"
             ~vault ~kind:"note" ~title:"My Title" ~edit:false ())
      with
      | Error error -> Alcotest.fail error
      | Ok first -> (
          Alcotest.(check string) "first basename" "202605271234-my-title.md"
            (Filename.basename first);
          let contents = In_channel.with_open_bin first In_channel.input_all in
          Alcotest.(check bool) "canonical frontmatter" true
            (String.starts_with
               ~prefix:
                 "---\nid: my-title\nkind: note\ncreated: 2026-05-27T12:34:00\naliases:\n  - \"My Title\"\n---\n# My Title\n"
               contents);
          match
            run_note_effect
              (Note.create ~now
                 ~uuid:"00000000-0000-4000-8000-000000000000" ~vault
                 ~kind:"note" ~title:"My Title" ~edit:false ())
          with
          | Error error -> Alcotest.fail error
          | Ok second ->
              Alcotest.(check string) "collision basename"
                "202605271234-my-title-2.md" (Filename.basename second)))


let test_note_create_rejects_newline_in_title () =
  (* Note titles containing newlines must be rejected because they would produce
     an invalid ATX heading that splits across lines, losing the title text. *)
  let root = temp_dir "note-newline-title" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"zettelkasten\"";
         "extra_fields = true";
         "";
       ]);
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> (
      let now = local_time 2026 5 27 12 34 0 in
      match
        run_note_effect
          (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000"
             ~vault ~kind:"note" ~title:"Line1\nLine2" ~edit:false ())
      with
      | Error _ -> ()
      | Ok path ->
          let contents = In_channel.with_open_bin path In_channel.input_all in
          Alcotest.failf
            "expected newline in title to be rejected; created file with contents:\n%s"
            contents)

let test_note_kind_folder_rejects_traversal () =
  let root = temp_dir "note-kind-folder-traversal" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [ "[note.kinds.note]"; "folder = \"../outside\""; "extra_fields = true"; "" ]);
  match Vault.resolve (Explicit vault_root) with
  | Ok _ -> Alcotest.fail "traversing note kind folder unexpectedly accepted"
  | Error error ->
      let message = Vault.show_error error in
      Alcotest.(check bool) "relative error" true
        (string_contains_substring
           "note.kinds.note.folder must be a vault-relative folder" message)

let test_note_create_requires_configured_folder () =
  let root = temp_dir "note-no-folder" in
  let vault_root = Filename.concat root "vault" in
  let putenv = Unix.putenv [@@alert "-unsafe_multidomain"] in
  putenv "XDG_CONFIG_HOME" (Filename.concat root "xdg");
  mkdir_p (Filename.concat vault_root ".nema");
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> (
      let now = local_time 2026 5 27 12 34 0 in
      match
        run_note_effect
          (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000"
             ~vault ~kind:"missing" ~title:"Missing Kind" ~edit:false ())
      with
      | Ok _ -> Alcotest.fail "note created with unknown kind"
      | Error error ->
          Alcotest.(check bool) "unknown kind error" true
            (string_contains_substring "unknown note kind: missing" error))

let test_note_create_routes_by_kind () =
  let root = temp_dir "note-kind-route" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.task]";
         "folder = \"tasks\"";
         "required = [\"status\"]";
         "extra_fields = false";
         "[note.kinds.task.fields.status]";
         "type = \"enum\"";
         "values = [\"open\", \"blocked\", \"done\", \"dropped\"]";
         "";
       ]);
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> (
      let now = local_time 2026 5 27 12 34 0 in
      match
        run_note_effect
          (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000"
             ~vault ~kind:"task" ~title:"Needs Folder"
             ~frontmatter:[ ("status", Note.String "open") ] ~edit:false ())
      with
      | Error error -> Alcotest.fail error
      | Ok path ->
          Alcotest.(check string) "kind folder" "tasks"
            (Filename.basename (Filename.dirname path)))

let test_note_create_uses_default_configured_vault () =
  let root = temp_dir "note-default-configured-vault" in
  let workspace = Filename.concat root "workspace" in
  mkdir_p (Filename.concat workspace ".nema");
  mkdir_p (Filename.concat workspace "docs");
  write_file (Filename.concat workspace ".nema/config.toml")
    (String.concat "\n"
       [
         "default_vault = \"docs\"";
         "";
         "[vaults.docs]";
         "path = \"docs\"";
         "";
         "[note.kinds.note]";
         "folder = \"zettelkasten\"";
         "extra_fields = true";
         "";
       ]);
  match Vault.resolve (Explicit workspace) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> (
      let now = local_time 2026 5 27 12 34 0 in
      match
        run_note_effect
          (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000"
             ~vault ~kind:"note" ~title:"In Docs" ~edit:false ())
      with
      | Error error -> Alcotest.fail error
      | Ok path ->
          Alcotest.(check string) "workspace parent" workspace
            (Filename.dirname (Filename.dirname (Filename.dirname path)));
          Alcotest.(check string) "default vault dir" "docs"
            (Filename.basename (Filename.dirname (Filename.dirname path)));
          Alcotest.(check string) "kind folder" "zettelkasten"
            (Filename.basename (Filename.dirname path)))

let test_note_create_validates_kind_fields () =
  let root = temp_dir "note-kind-fields" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.task]";
         "folder = \"tasks\"";
         "required = [\"status\"]";
         "extra_fields = false";
         "[note.kinds.task.fields.status]";
         "type = \"enum\"";
         "values = [\"open\", \"blocked\", \"done\", \"dropped\"]";
         "";
       ]);
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      let now = local_time 2026 5 27 12 34 0 in
      let create ?(frontmatter = []) () =
        run_note_effect
          (Note.create ~now
             ~uuid:"00000000-0000-4000-8000-000000000000" ~vault
             ~kind:"task" ~title:"Validate Fields" ~frontmatter ~edit:false ())
      in
      (match create () with
      | Ok _ -> Alcotest.fail "task created without required status"
      | Error error ->
          Alcotest.(check bool) "required status" true
            (string_contains_substring
               "required field \"status\" is missing" error));
      (match
         create
           ~frontmatter:
             [ ("status", Note.String "open"); ("surprise", Note.String "x") ]
           ()
       with
      | Ok _ -> Alcotest.fail "task created with undeclared field"
      | Error error ->
          Alcotest.(check bool) "undeclared field" true
            (string_contains_substring
               "field \"surprise\" is not declared for kind \"task\""
               error));
      (match create ~frontmatter:[ ("status", Note.String "working") ] () with
      | Ok _ -> Alcotest.fail "task created with invalid enum"
      | Error error ->
          Alcotest.(check bool) "enum error" true
            (string_contains_substring "status must be one of" error));
      Alcotest.(check bool) "no task file written" false
        (Sys.file_exists (Filename.concat vault_root "tasks"))

let test_note_template_substitution () =
  let root = temp_dir "note-template" in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema/templates");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"zettelkasten\"";
         "template = \"zettel\"";
         "extra_fields = true";
         "";
       ]);
  write_file (Filename.concat vault_root ".nema/templates/zettel.md")
    "Body {{title}} {{date:%Y-%m-%d}} {{time:%H:%M}} {{uuid}}\n";
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> (
      let now = local_time 2026 5 27 12 34 0 in
      match
        run_note_effect
          (Note.create ~now ~uuid:"11111111-1111-4111-8111-111111111111"
             ~vault ~kind:"note" ~title:"Templated Note" ~edit:false ())
      with
      | Error error -> Alcotest.fail error
      | Ok path ->
          let contents = In_channel.with_open_bin path In_channel.input_all in
          Alcotest.(check bool) "template body" true
            (string_contains_substring
               "Body Templated Note 2026-05-27 12:34 11111111-1111-4111-8111-111111111111"
               contents))

let note_vault name =
  let root = temp_dir name in
  let vault_root = Filename.concat root "vault" in
  mkdir_p (Filename.concat vault_root ".nema");
  write_file (Filename.concat vault_root ".nema/config.toml")
    (String.concat "\n"
       [
         "[note.kinds.note]";
         "folder = \"zettelkasten\"";
         "extra_fields = true";
         "";
         "[note.kinds.task]";
         "folder = \"tasks\"";
         "required = [\"status\"]";
         "extra_fields = false";
         "[note.kinds.task.fields.status]";
         "type = \"enum\"";
         "values = [\"open\", \"blocked\", \"done\", \"dropped\"]";
         "";
       ]);
  match Vault.resolve (Explicit vault_root) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault -> vault

let read_file path = In_channel.with_open_bin path In_channel.input_all

let frontmatter_id path =
  match Parser.parse (read_file path) with
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error
  | Ok { frontmatter = Some { Ast.fields; _ }; _ } -> (
      match List.assoc_opt "id" fields with
      | Some (Ast.Yaml_string id | Ast.Yaml_number id) -> id
      | Some _ | None -> Alcotest.fail "missing or non-scalar id")
  | Ok _ -> Alcotest.fail "expected frontmatter"

let test_note_create_distinct_ids_same_minute () =
  (* Two notes created in the same minute with different titles must receive
     distinct frontmatter ids, since Note.id is the graph primary key. *)
  let vault = note_vault "note-same-minute" in
  let now = local_time 2026 5 27 12 34 0 in
  let create title =
    match
      run_note_effect
        (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000" ~vault
           ~kind:"note" ~title ~edit:false ())
    with
    | Error error -> Alcotest.fail error
    | Ok path -> path
  in
  let alpha = create "Alpha" in
  let beta = create "Beta" in
  let alpha_id = frontmatter_id alpha in
  let beta_id = frontmatter_id beta in
  Alcotest.(check bool)
    (Printf.sprintf "ids differ (%s vs %s)" alpha_id beta_id)
    true (alpha_id <> beta_id)

let test_note_create_rejects_frontmatter_id_override () =
  let vault = note_vault "create-id-override" in
  match
    run_note_effect
      (Note.create ~vault ~kind:"note" ~title:"A"
         ~frontmatter:[ ("id", Note.Bare "fixed") ]
         ~edit:false ())
  with
  | Error error ->
      Alcotest.(check bool) "mentions id" true
        (string_contains_substring "id" error)
  | Ok _ -> Alcotest.fail "Note.create accepted caller-supplied id"

let test_note_create_frontmatter_flags () =
  let vault = note_vault "note-fm-flags" in
  let now = local_time 2026 5 27 12 34 0 in
  let fields =
    [
      "type=task";
      "status=open";
      "priority=1";
      "tags=a,b,c";
      "parent=[[202401150001]]";
      "description=hello: world";
    ]
    |> List.map (fun flag ->
           match Note.parse_frontmatter_flag flag with
           | Ok field -> field
           | Error error -> Alcotest.fail (Note.show_error error))
  in
  match
    run_note_effect
      (Note.create ~now ~uuid:"11111111-1111-4111-8111-111111111111"
         ~vault ~kind:"note" ~title:"Fix Parser" ~frontmatter:fields
         ~edit:false ())
  with
  | Error error -> Alcotest.fail error
  | Ok path ->
      let contents = read_file path in
      Alcotest.(check bool) "type" true
        (string_contains_substring "type: task" contents);
      Alcotest.(check bool) "priority" true
        (string_contains_substring "priority: 1" contents);
      Alcotest.(check bool) "list" true
        (string_contains_substring "tags:\n  - a\n  - b\n  - c" contents);
      Alcotest.(check bool) "wikilink string" true
        (string_contains_substring "parent: \"[[202401150001]]\"" contents);
      Alcotest.(check bool) "unsafe scalar quoted" true
        (string_contains_substring "description: \"hello: world\"" contents);
      (match Note.show ~vault ~ref:path with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record -> (
          match List.assoc_opt "description" record.Note.frontmatter with
          | Some (Note.String "hello: world") -> ()
          | Some other ->
              Alcotest.failf "description became %s"
                (Note.to_json other |> Output.Json.to_string)
          | None -> Alcotest.fail "description missing"))

let test_note_create_json_body () =
  let vault = note_vault "note-json-new" in
  let now = local_time 2026 5 27 12 34 0 in
  let kind, title, fields, body =
    match
      Note.parse_new_json
        "{\"kind\":\"note\",\"title\":\"Fix Parser\",\"frontmatter\":{\"type\":\"task\",\"priority\":1},\"body\":\"## Description\\nBody\\n\"}"
    with
    | Error error -> Alcotest.fail (Note.show_error error)
    | Ok value -> value
  in
  match
    run_note_effect
      (Note.create ~now ~uuid:"11111111-1111-4111-8111-111111111111"
         ~vault ~kind ~title ~frontmatter:fields ?body ~edit:false ())
  with
  | Error error -> Alcotest.fail error
  | Ok path ->
      let contents = read_file path in
      Alcotest.(check bool) "body replaced" true
        (String.ends_with ~suffix:"## Description\nBody\n" contents);
      Alcotest.(check bool) "json frontmatter" true
        (string_contains_substring "priority: 1" contents)

let test_note_update_and_show () =
  let vault = note_vault "note-update-show" in
  let now = local_time 2026 5 27 12 34 0 in
  match
    run_note_effect
      (Note.create ~now ~uuid:"11111111-1111-4111-8111-111111111111"
         ~vault ~kind:"note" ~title:"Fix Parser"
         ~frontmatter:[ ("status", String "open") ] ~body:"Body bytes\n"
         ~edit:false ())
  with
  | Error error -> Alcotest.fail error
  | Ok path -> (
      match
        Note.update ~vault ~ref:"202605271234-fix-parser"
          ~frontmatter:[ ("status", String "in_progress"); ("priority", Number "1") ]
          ~body:None
      with
      | Error error -> Alcotest.fail (Note.show_error error)
	      | Ok updated ->
	          Alcotest.(check string) "resolved path" path updated;
	          Alcotest.(check bool) "notes lock created" true
	            (Sys.file_exists
	               (Filename.concat (Vault.marker_dir vault.Vault.root) "notes-lock"));
	          let contents = read_file path in
          Alcotest.(check bool) "body preserved" true
            (String.ends_with ~suffix:"Body bytes\n" contents);
          match Note.show ~vault ~ref:path with
          | Error error -> Alcotest.fail (Note.show_error error)
          | Ok record ->
              Alcotest.(check string) "show path" path record.path;
              Alcotest.(check string) "show body" "Body bytes\n" record.body;
              Alcotest.(check bool) "show status" true
                (List.mem ("status", Note.String "in_progress") record.frontmatter))

let test_note_update_json_body_and_no_frontmatter () =
  let vault = note_vault "note-update-json" in
  let dir = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p dir;
  let path = Filename.concat dir "plain.md" in
  write_file path "Old body\n";
  let frontmatter, body =
    match
      Note.parse_update_json
        "{\"frontmatter\":{\"status\":\"done\"},\"body\":\"New body\\n\"}"
    with
    | Error error -> Alcotest.fail (Note.show_error error)
    | Ok value -> value
  in
  match Note.update ~vault ~ref:"plain" ~frontmatter ~body with
  | Error error -> Alcotest.fail (Note.show_error error)
  | Ok updated ->
      Alcotest.(check string) "updated path" path updated;
      Alcotest.(check string) "updated contents"
        "---\nstatus: \"done\"\n---\nNew body\n" (read_file path)

let test_note_update_preserves_unrelated_frontmatter_lines () =
  let vault = note_vault "note-update-preserve" in
  let dir = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p dir;
  let path = Filename.concat dir "raw.md" in
  write_file path "---\nid: raw\ncustom: [one, two]\nstatus: open\n---\nBody\n";
  match
    Note.update ~vault ~ref:"raw"
      ~frontmatter:[ ("status", Note.Bare "in_progress") ]
      ~body:None
  with
  | Error error -> Alcotest.fail (Note.show_error error)
  | Ok _ ->
      Alcotest.(check string) "preserved contents"
        "---\nid: raw\ncustom:\n  - one\n  - two\nstatus: in_progress\n---\nBody\n"
        (read_file path)

let test_note_frontmatter_block_style_lists () =
  (* Non-empty scalar lists render in block "- " style (Obsidian-native),
     empty lists stay "[]", and lists nested in objects indent correctly.
     A second (body-only) update must be a render->parse->render fixpoint. *)
  let vault = note_vault "note-block-lists" in
  let dir = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p dir;
  let path = Filename.concat dir "reg.md" in
  write_file path "---\nid: reg\nkind: note\n---\nBody\n";
  let updates =
    [
      ("depends_on", Note.List [ Note.String "[[a]]"; Note.String "[[b]]" ]);
      ("tags", Note.List [ Note.Bare "a"; Note.Bare "b" ]);
      ("one", Note.List [ Note.Bare "x" ]);
      ("empty", Note.List []);
      ("meta", Note.Object [ ("nested", Note.List [ Note.Bare "x"; Note.Bare "y" ]) ]);
    ]
  in
  (match Note.update ~vault ~ref:"reg" ~frontmatter:updates ~body:None with
  | Error error -> Alcotest.fail (Note.show_error error)
  | Ok _ -> ());
  let expected =
    "---\n\
     id: reg\n\
     kind: note\n\
     depends_on:\n  - \"[[a]]\"\n  - \"[[b]]\"\n\
     tags:\n  - a\n  - b\n\
     one:\n  - x\n\
     empty: []\n\
     meta:\n  nested:\n    - x\n    - y\n\
     ---\nBody\n"
  in
  Alcotest.(check string) "block-style frontmatter" expected (read_file path);
  (* Idempotency: re-rendering the parsed block-style frontmatter is a fixpoint. *)
  (match Note.update ~vault ~ref:"reg" ~frontmatter:[] ~body:(Some "Body\n") with
  | Error error -> Alcotest.fail (Note.show_error error)
  | Ok _ -> ());
  Alcotest.(check string) "fixpoint on re-render" expected (read_file path)

let test_note_update_preserves_quoted_string_types () =
  (* bare_safe_existing must not convert quoted strings that match YAML
     reserved words (true/false/null/numbers) to bare scalars; doing so
     changes the type on roundtrip (String "true" → Bool true). *)
  let vault = note_vault "note-update-types" in
  let dir = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p dir;
  let path = Filename.concat dir "types.md" in
  write_file path
    "---\nid: types\nbool_key: \"true\"\nnum_key: \"123\"\nnull_key: \"null\"\n---\nBody\n";
  match
    Note.update ~vault ~ref:"types"
      ~frontmatter:[ ("other", Note.Bool true) ]
      ~body:None
  with
  | Error error -> Alcotest.fail (Note.show_error error)
  | Ok _ -> (
      match Note.show ~vault ~ref:"types" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record ->
          let () =
            match List.assoc_opt "bool_key" record.Note.frontmatter with
            | Some (Note.String "true") -> ()
            | Some other ->
                Alcotest.failf "bool_key became %s"
                  (Note.to_json other |> Output.Json.to_string)
            | None -> Alcotest.fail "bool_key missing"
          in
          let () =
            match List.assoc_opt "num_key" record.Note.frontmatter with
            | Some (Note.String "123") -> ()
            | Some other ->
                Alcotest.failf "num_key became %s"
                  (Note.to_json other |> Output.Json.to_string)
            | None -> Alcotest.fail "num_key missing"
          in
          let () =
            match List.assoc_opt "null_key" record.Note.frontmatter with
            | Some (Note.String "null") -> ()
            | Some other ->
                Alcotest.failf "null_key became %s"
                  (Note.to_json other |> Output.Json.to_string)
            | None -> Alcotest.fail "null_key missing"
          in
          ())

let test_note_update_validates_config_fields_before_write () =
  let vault = note_vault "note-update-validate" in
  let dir = Filename.concat vault.Vault.root "tasks" in
  mkdir_p dir;
  let task_path = Filename.concat dir "task.md" in
  write_file task_path "---\nkind: task\nstatus: open\n---\n# Task\n";
  match
    Note.update ~vault ~ref:"task"
      ~frontmatter:[ ("status", Note.String "not-a-status") ]
      ~body:None
  with
  | Error (Note.Invalid_value _) -> ()
  | Error e -> Alcotest.failf "wrong error: %s" (Note.show_error e)
  | Ok _ -> Alcotest.fail "invalid task status update unexpectedly wrote file"

let test_note_render_escapes_key_colon () =
  (* render_frontmatter must quote keys containing colons so they roundtrip
     correctly; emitting 'a:b: value' makes the parser treat 'a' as the key. *)
  let vault = note_vault "note-key-colon" in
  let now = local_time 2026 5 27 12 34 0 in
  match
    run_note_effect
      (Note.create ~now ~uuid:"11111111-1111-4111-8111-111111111111"
         ~vault ~kind:"note" ~title:"Key Colon"
         ~frontmatter:[ ("a:b", Note.String "value") ]
         ~edit:false ())
  with
  | Error error -> Alcotest.fail error
  | Ok _ -> (
      match Note.show ~vault ~ref:"202605271234-key-colon" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record ->
          match List.assoc_opt "a:b" record.Note.frontmatter with
          | Some (Note.String "value") -> ()
          | Some other ->
              Alcotest.failf "key 'a:b' became %s"
                (Note.to_json other |> Output.Json.to_string)
          | None ->
              let keys = List.map fst record.Note.frontmatter |> String.concat ", " in
              Alcotest.failf "key 'a:b' not found; frontmatter keys: [%s]" keys)

let test_note_render_escapes_nested_key_colon () =
  let vault = note_vault "note-nested-key-colon" in
  let path = Filename.concat vault.Vault.root "nested.md" in
  write_file path "---\nkind: note\n---\nBody\n";
  match
    Note.update ~vault ~ref:"nested"
      ~frontmatter:[ ("meta", Note.Object [ ("a:b", Note.String "x") ]) ]
      ~body:None
  with
  | Error error -> Alcotest.fail (Note.show_error error)
  | Ok _ -> (
      Alcotest.(check string) "written YAML"
        "---\nkind: note\nmeta:\n  \"a:b\": \"x\"\n---\nBody\n"
        (read_file path);
      match Note.show ~vault ~ref:"nested" with
      | Error error -> Alcotest.fail (Note.show_error error)
      | Ok record -> (
          match List.assoc_opt "meta" record.Note.frontmatter with
          | Some (Note.Object [ ("a:b", Note.String "x") ]) -> ()
          | Some other ->
              Alcotest.failf "meta became %s"
                (Note.to_json other |> Output.Json.to_string)
          | None -> Alcotest.fail "meta missing"))

let test_note_body_only_update_does_not_add_frontmatter () =
  (* A body-only update on a note without frontmatter must not inject an empty
     '---\n\n---\n' block; the file should contain only the new body. *)
  let vault = note_vault "body-only-no-fm" in
  let path = Filename.concat vault.Vault.root "plain.md" in
  write_file path "Old body\n";
  match Note.update ~vault ~ref:path ~frontmatter:[] ~body:(Some "New body\n") with
  | Error e -> Alcotest.fail (Note.show_error e)
  | Ok _ -> Alcotest.(check string) "body only" "New body\n" (read_file path)

let test_note_show_lone_thematic_break_not_frontmatter () =
  let vault = note_vault "note-lone-break" in
  let path = Filename.concat vault.Vault.root "break.md" in
  write_file path "---\n";
  match Note.show ~vault ~ref:path with
  | Ok { Note.frontmatter = []; body; _ } ->
      Alcotest.(check string) "body" "---\n" body
  | Ok _ -> Alcotest.fail "expected empty frontmatter"
  | Error e -> Alcotest.failf "Note.show rejected valid markdown: %s" (Note.show_error e)

let test_note_update_refuses_path_outside_vault () =
  (* A ref naming an existing file outside the vault must be refused; the vault
     lock must never become a channel for editing arbitrary files. *)
  let vault = note_vault "update-outside" in
  let outside_dir = temp_dir "update-outside-target" in
  let outside = Filename.concat outside_dir "outside.md" in
  write_file outside "Outside body\n";
  match
    Note.update ~vault ~ref:outside
      ~frontmatter:[ ("x", Note.String "y") ]
      ~body:None
  with
  | Ok _ -> Alcotest.fail "expected refusal for path outside the vault"
  | Error (Note.Note_ref_outside_vault _) ->
      Alcotest.(check string) "outside file untouched" "Outside body\n"
        (read_file outside)
  | Error other -> Alcotest.failf "unexpected error: %s" (Note.show_error other)

let test_note_update_refuses_symlink_escape () =
  (* A symlink under the vault pointing outside is lexically "inside" but must
     still be refused; realpath-based containment resolves the link target. *)
  let vault = note_vault "update-symlink" in
  let outside_dir = temp_dir "update-symlink-target" in
  let outside = Filename.concat outside_dir "outside.md" in
  write_file outside "Outside body\n";
  let link = Filename.concat vault.Vault.root "link.md" in
  Unix.symlink outside link;
  match
    Note.update ~vault ~ref:link
      ~frontmatter:[ ("x", Note.String "y") ]
      ~body:None
  with
  | Ok _ -> Alcotest.fail "expected refusal for symlink escaping the vault"
  | Error (Note.Note_ref_outside_vault _) ->
      Alcotest.(check string) "symlink target untouched" "Outside body\n"
        (read_file outside)
  | Error other -> Alcotest.failf "unexpected error: %s" (Note.show_error other)

let test_highlight_nested_delimiters_not_skipped () =
  let document = parse_ok "==a ==b== c==\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Highlight [ { value = Text text; _ } ]; _ } ]; _ } ] ->
      Alcotest.(check string) "highlight text" "a ==b== c" text
  | _ -> Alcotest.fail "expected one paragraph"

let test_emphasis_triple_delimiter_preference () =
  let expect source =
    match (parse_ok source).blocks with
    | [
     {
       Ast.value =
         Paragraph
           [
             {
               value =
                 Emphasis
                   [ { value = Strong [ { value = Text "a"; _ } ]; _ } ];
               _;
             };
           ];
       _;
     };
    ] ->
        ()
    | _ -> Alcotest.failf "expected emphasis wrapping strong for %S" source
  in
  expect "***a***\n";
  expect "___a___\n"

let test_emphasis_commonmark_edge_cases () =
  (match (parse_ok "**a*b**\n").blocks with
  | [ { Ast.value = Paragraph [ { value = Strong [ { value = Text "a*b"; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected inner star to stay literal inside strong");
  (match (parse_ok "**foo*\n").blocks with
  | [ { Ast.value = Paragraph [ { value = Text "*"; _ }; { value = Emphasis [ { value = Text "foo"; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected unmatched strong opener to leave literal star");
  (match (parse_ok "**a*\n").blocks with
  | [ { Ast.value = Paragraph [ { value = Text "*"; _ }; { value = Emphasis [ { value = Text "a"; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected single closer to form emphasis after literal star");
  (match (parse_ok "_a__b__c_\n").blocks with
  | [ { Ast.value = Paragraph [ { value = Emphasis [ { value = Text "a__b__c"; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected intraword underscores to stay literal in emphasis");
  match (parse_ok "foo ^id *bar*\n").blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Text "foo ^id "; _ };
           { value = Emphasis [ { value = Text "bar"; _ } ]; _ };
         ];
     block_id = None;
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected non-trailing block id to stay literal"

let test_highlight_rejects_empty_or_space_padded_runs () =
  let text source =
    match (parse_ok source).blocks with
    | [ { Ast.value = Paragraph inlines; _ } ] ->
        inlines
        |> List.map (fun (inline : Ast.inline) ->
             match inline.value with
             | Text text -> text
             | Highlight children ->
                 "==" ^ String.concat "" (inline_texts children) ^ "=="
             | _ -> Alcotest.fail "unexpected inline")
        |> String.concat ""
    | _ -> Alcotest.failf "expected paragraph for %S" source
  in
  List.iter
    (fun source ->
      Alcotest.(check string) "literal highlight" (String.trim source) (text source))
    [ "====\n"; "== foo==\n"; "a====\n"; "====a\n" ];
  match (parse_ok "==a==b====\n").blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Highlight [ { value = Text "a"; _ } ]; _ };
           { value = Text "b===="; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected trailing empty highlight run to stay literal"

let test_emitter_escapes_dollar_and_equals () =
  (* Text nodes containing $x$ or ==x== must be escaped on emission so that
     re-parsing preserves them as plain Text rather than Math_span or Highlight. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Text "Price is $5 and ratio ==x==";
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      let all_text =
        List.for_all
          (fun (inline : Ast.inline) ->
            match inline.Ast.value with Text _ -> true | _ -> false)
          inlines
      in
      Alcotest.(check bool) "roundtrip preserves plain text" true all_text
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error

let test_frontmatter_unquote_escapes_before_closing_quote () =
  (* The unquote function must handle backslash escapes that appear immediately
     before the closing double-quote, e.g. \" -> ". *)
  let document = parse_ok "---\nkey: \"foo\\\"\"\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("key", Ast.Yaml_string "foo\"") ]; _ } -> ()
  | _ -> Alcotest.fail "expected escaped quote before closing delimiter to unescape"

let test_frontmatter_plain_indicator_text () =
  let document = parse_ok "---\nemphasis: *bold*\nentity: &copy;\n---\nbody\n" in
  match document.frontmatter with
  | Some
      {
        Ast.fields =
          [
            ("emphasis", Ast.Yaml_string "*bold*");
            ("entity", Ast.Yaml_string "&copy;");
          ];
        _;
      } ->
      ()
  | _ -> Alcotest.fail "expected non-feature indicator text to remain plain strings"

let test_frontmatter_double_quoted_extended_escapes () =
  let source =
    "---\nbackspace: \"a\\bc\"\nformfeed: \"a\\fc\"\nface1: \"\\U0001F600\"\nface2: \"\\uD83D\\uDE00\"\n---\nbody\n"
  in
  match (parse_ok source).frontmatter with
  | Some
      {
        Ast.fields =
          [
            ("backspace", Ast.Yaml_string backspace);
            ("formfeed", Ast.Yaml_string formfeed);
            ("face1", Ast.Yaml_string face1);
            ("face2", Ast.Yaml_string face2);
          ];
        _;
      } ->
      Alcotest.(check string) "backspace" ("a" ^ String.make 1 (Char.chr 8) ^ "c") backspace;
      Alcotest.(check string) "form feed" ("a" ^ String.make 1 (Char.chr 12) ^ "c") formfeed;
      Alcotest.(check string) "8 hex unicode" "\xF0\x9F\x98\x80" face1;
      Alcotest.(check string) "surrogate pair" "\xF0\x9F\x98\x80" face2
  | _ -> Alcotest.fail "expected decoded double-quoted scalar escapes"

let test_frontmatter_rejects_malformed_quoted_and_flow_scalars () =
  List.iter
    (fun source ->
      match Parser.parse source with
      | Error _ -> ()
      | Ok _ -> Alcotest.failf "expected frontmatter parse error for %S" source)
    [
      "---\nkey: \"\\u00GH\"\n---\nbody\n";
      "---\nkey: \"open\n---\nbody\n";
      "---\nkey: 'open\n---\nbody\n";
      "---\nkey: {a: 1\n---\nbody\n";
      "---\nkey: [a, b\n---\nbody\n";
    ]

let test_footnote_definition_empty_label () =
  (* A footnote definition with an empty label [^]: is malformed and should be
     parsed as a paragraph, not a footnote definition. *)
  let document = parse_ok "[^]: content\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[^]: content"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected empty-label footnote to be parsed as paragraph"

let test_footnote_definition_escaped_label () =
  let document = parse_ok "[^\\]]: content\n" in
  match document.blocks with
  | [ { Ast.value = Footnote_def { label = "]"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected escaped-bracket footnote label"

let test_footnote_definition_escaped_label_requires_close () =
  let document = parse_ok "[^\\]: content\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph _; _ } ] -> ()
  | _ -> Alcotest.fail "expected malformed escaped footnote label as paragraph"

let test_reference_definition_parenthesized_title_with_url_paren () =
  (* Parenthesized titles in reference definitions must still parse correctly
     when the destination URL itself contains parentheses. *)
  let document =
    parse_ok
      "[label]: https://example.com/a(b)c (title)\n"
  in
  Alcotest.(check int) "reference count" 1 (List.length document.references);
  match document.references with
  | [ { Ast.destination = "https://example.com/a(b)c"; title = Some "title"; _ } ] ->
      ()
  | [ ref ] ->
      Alcotest.failf "destination=%S title=%a"
        ref.Ast.destination
        (Fmt.option Fmt.string) ref.Ast.title
  | _ -> Alcotest.fail "expected one reference"

let test_emitter_escapes_bang_bracket () =
  (* Text containing an image-shaped "![alt](url)" must be escaped so it does
     not become an Image on re-parse; it must round-trip to a single Text node. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Text "Look ![alt](url)";
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      let text =
        List.map
          (fun (inline : Ast.inline) ->
            match inline.Ast.value with
            | Text text -> text
            | _ -> Alcotest.failf "expected only Text nodes, got a non-text inline")
          inlines
        |> String.concat ""
      in
      Alcotest.(check string) "round-trips without forming an image"
        "Look ![alt](url)" text
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error

let test_list_item_thematic_break_continuation () =
  (* A thematic break inside a list item should be parsed as a block,
     not appended to the item's inline content. *)
  let document = parse_ok "- item\n  ---\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content = [ { value = Text "item"; _ } ];
             blocks = [ { value = Thematic_break; _ } ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected thematic break as list item block continuation"

let test_paragraph_does_not_consume_footnote_definition () =
  (* A footnote definition line that follows a paragraph must start its own
     block, not be swallowed into the preceding paragraph. *)
  let document = parse_ok "Para\n[^1]: not a footnote\n" in
  match document.blocks with
  | [
   { Ast.value = Paragraph [ { value = Text "Para"; _ } ]; _ };
   { value = Footnote_def { label = "1"; _ }; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected paragraph and separate footnote definition"

let test_paragraph_does_not_consume_html_block_start () =
  (* An HTML block start line that follows a paragraph must start its own
     block, not be swallowed into the preceding paragraph. *)
  let document = parse_ok "Para\n<div>\ncontent\n</div>\n" in
  match document.blocks with
  | [
   { Ast.value = Paragraph [ { value = Text "Para"; _ } ]; _ };
   { value = Html_block _; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected paragraph and separate HTML block"

let test_emphasis_delimiter_skips_math_span () =
  (* Emphasis delimiters must skip over opaque math spans rather than
     matching the * inside them. *)
  let document = parse_ok "*text $math *with* asterisk$ more*\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           { value = Emphasis [ { value = Text "text "; _ }; { value = Math_span _; _ }; { value = Text " more"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected emphasis wrapping math span, not splitting on inner *"

let test_heading_inside_list_item_without_blank () =
  (* An ATX heading indented to the list item content column should be parsed
     as a nested block, not appended as literal text to the item content. *)
  let document = parse_ok "- item\n  # heading\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       List
         [
           {
             content = [ { value = Text "item"; _ } ];
             blocks = [ { value = Heading { level = 1; content = [ { value = Text "heading"; _ } ] }; _ } ];
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected heading as list item block continuation"

let test_wikilink_rejects_empty_heading () =
  (* A wikilink with an empty heading fragment like [[Note#]] is malformed;
     it should be treated as literal text rather than a wikilink. *)
  let document = parse_ok "[[Note#]]\n" in
  match document.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[[Note#]]"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected empty-heading wikilink to stay literal"

let test_wikilink_same_note_block_ref () =
  match (parse_ok "[[#^block-id]]\n").blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value =
               Wikilink
                 { target = ""; heading = None; block = Some "block-id"; alias = None };
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected same-note block reference wikilink"

let test_reference_definition_nested_paren_title () =
  (* Reference definitions must support nested parentheses inside parenthesized
     titles, e.g. (title (nested)). *)
  let document = parse_ok "[label]: https://example.com (title (nested))\n" in
  match document.references with
  | [ { Ast.destination = "https://example.com"; title = Some "title (nested)"; _ } ] ->
      ()
  | [ ref ] ->
      Alcotest.failf "destination=%S title=%a"
        ref.Ast.destination
        (Fmt.option Fmt.string) ref.Ast.title
  | _ -> Alcotest.fail "expected one reference with nested paren title"

let test_frontmatter_block_quoted_key_unquoted () =
  (* Block-style frontmatter keys that are quoted must have their quotes
     stripped, just like flow-style keys. *)
  let document = parse_ok "---\n\"a:b\": value\n---\nbody\n" in
  match document.frontmatter with
  | Some { Ast.fields = [ ("a:b", Ast.Yaml_string "value") ]; _ } -> ()
  | Some { Ast.fields = [ (key, _) ]; _ } ->
      Alcotest.failf "key was %S instead of a:b" key
  | _ -> Alcotest.fail "expected unquoted colon-containing key"

let test_wikilink_target_with_hash_roundtrip () =
  (* A wikilink with a heading fragment must round-trip faithfully. Per inv-p4dm
     a literal '#' inside a target is unsupported: the '#' separates the target
     from the heading, so it is modeled as target + heading, not an escaped
     target string. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Wikilink { target = "Note"; heading = Some "Part"; block = None; alias = None };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Wikilink { target = "Note"; heading = Some "Part"; _ }; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Wikilink link; _ } ]; _ } ]; _ } ->
      Alcotest.failf "roundtrip changed link to target=%S heading=%a" link.Ast.target
        (Fmt.option Fmt.string) link.Ast.heading
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_frontmatter_tab_indented_list () =
  match Parser.parse "---\nlist:\n\t- one\n\t- two\n---\nbody\n" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected tab-indented frontmatter list to be rejected"

let test_code_block_with_fence_in_contents_roundtrip () =
  (* A fenced code block whose contents contain the fence marker must roundtrip
     correctly; the emitter should use a longer fence to avoid premature closing. *)
  let fence = "```" in
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Ast.Code_block
                { fence; info = None; contents = "```\n"; kind = Ast.Generic };
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Code_block { contents = "```\n"; _ }; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Code_block { contents; _ }; _ } ]; _ } ->
      Alcotest.failf "roundtrip changed contents to %S" contents
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_code_span_backtick_roundtrip () =
  (* A code span whose contents are a single backtick must roundtrip correctly;
     the emitter must use enough backticks and padding so the inner backtick is
     not mistaken for the fence. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Code_span "`";
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Code_span contents; _ } ]; _ } ]; _ } when String.equal contents "`" ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Code_span contents; _ } ]; _ } ]; _ } ->
      Alcotest.failf "roundtrip changed contents to %S" contents
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_plain_text_with_escapable_characters_roundtrips () =
  (* Plain text containing characters that the emitter escapes must roundtrip
     without splitting into multiple inline Text nodes. *)
  let source = "a * b [c] $d\n" in
  let document = parse_ok source in
  let emitted = Emitter.emit document in
  let reparsed = parse_ok emitted in
  Alcotest.(check bool) "roundtrip stable" true
    (Ast.equal_document document reparsed)

let test_emitter_wikilink_alias_escapes_pipe () =
  (* Wikilink aliases containing '|' must be escaped on emission so the
     re-parser does not split the alias early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Wikilink
                        { target = "Note"; alias = Some [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a|b" } ]; heading = None; block = None };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Wikilink { alias = Some [ { value = Text "a|b"; _ } ]; _ }; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Wikilink link; _ } ]; _ } ]; _ } ->
      Alcotest.failf "reparsed alias to %d inlines"
        (match link.Ast.alias with Some xs -> List.length xs | None -> 0)
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_math_block_without_trailing_newline_roundtrips () =
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value = Ast.Math_block "x";
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { Ast.blocks = [ { value = Math_block "x\n"; _ } ]; _ }
  | Ok { Ast.blocks = [ { value = Math_block "x"; _ } ]; _ } -> ()
  | Ok _ -> Alcotest.failf "bad math block roundtrip: %S" emitted
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_math_block_with_inner_delimiter_roundtrips_or_is_rejected () =
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value = Ast.Math_block "x\n$$\ny\n";
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok reparsed ->
      Alcotest.(check bool) "math block stable" true
        (Ast.equal_document document reparsed)
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_math_block_with_fence_in_contents_roundtrip () =
  (* A math block whose contents contain '$$' must roundtrip correctly; the
     emitter should use a longer fence to avoid premature closing. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Ast.Math_block "x = $$ 1 $$\n";
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Math_block "x = $$ 1 $$\n"; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Math_block contents; _ } ]; _ } ->
      Alcotest.failf "roundtrip changed contents to %S" contents
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_math_block_with_long_inner_dollar_line_roundtrips () =
  (* A math block whose contents contain a longer all-dollar line (e.g. $$$$)
     must roundtrip; the emitter must choose a fence strictly longer than any
     inner all-dollar line. *)
  let document = {
    Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
    frontmatter = None; body_start = 0; references = [];
    blocks = [
      { position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
        block_id = None;
        value = Ast.Math_block "x\n$$$$\ny\n" };
    ];
  } in
  match Parser.parse (Emitter.emit document) with
  | Ok reparsed ->
      Alcotest.(check bool) "math block stable" true
        (Ast.equal_document document reparsed)
  | Error e -> Alcotest.failf "%a" Parse_error.pp e

let test_rrf_duplicate_rank () =
  (* RRF must assign ranks based on deduplicated position, not original
     position. With duplicates in the input, the second unique item should
     receive rank 2, not rank 3. *)
  let bm25 = [ ("a", 1.0); ("a", 0.9); ("b", 0.8) ] in
  let result = Search.rrf ~bm25 ~vector:[] ~top_k:10 () in
  match result with
  | [ ("a", score_a); ("b", score_b) ] ->
      Alcotest.(check (float 1e-6)) "a score" (1.0 /. 61.0) score_a;
      Alcotest.(check (float 1e-6)) "b score" (1.0 /. 62.0) score_b
  | _ -> Alcotest.fail "expected two results"

let test_search_rrf_rejects_negative_k () =
  (* RRF's k hyperparameter must be positive; non-positive values cannot
     produce meaningful reciprocal ranks, so the pure helper returns no
     fused results instead of raising at the boundary. *)
  Alcotest.(check (list string)) "negative k" []
    (Search.rrf ~bm25:[ ("a", 1.0) ] ~vector:[] ~top_k:1 ~k:(-1) ()
    |> List.map fst);
  Alcotest.(check (list string)) "zero k" []
    (Search.rrf ~bm25:[ ("a", 1.0) ] ~vector:[] ~top_k:1 ~k:0 ()
    |> List.map fst)

let test_emitter_link_title_escapes_quote () =
  (* Markdown link titles containing double quotes must be escaped on emission
     so the re-parser does not close the title early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Markdown_link
                        {
                          label = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "link" } ];
                          destination = "url";
                          title = Some "Say \"hello\"";
                        };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Markdown_link { title = Some "Say \"hello\""; _ }; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Markdown_link { title; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.failf "roundtrip changed title to %a" (Fmt.option Fmt.string) title
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_image_title_escapes_quote () =
  (* Image titles containing double quotes must be escaped on emission so the
     re-parser does not close the title early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Image
                        {
                          alt = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "img" } ];
                          destination = "url";
                          title = Some "Say \"hello\"";
                        };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Image { title = Some "Say \"hello\""; _ }; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Image { title; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.failf "image title changed to %a" (Fmt.option Fmt.string) title
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_reference_title_escapes_quote () =
  (* Reference definition titles containing double quotes must be escaped on
     emission so the re-parser does not close the title early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      blocks = [];
      references =
        [
          {
            Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            label = "ref";
            destination = "url";
            title = Some "Say \"hello\"";
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { references = [ { title = Some "Say \"hello\""; _ } ]; _ } -> ()
  | Ok { references = [ { title; _ } ]; _ } ->
      Alcotest.failf "ref title changed to %a" (Fmt.option Fmt.string) title
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | _ -> Alcotest.fail "unexpected reparsed shape"

let test_cypher_validate_read_only_backtick_identifier () =
  (* Backtick-escaped identifiers containing mutating keywords must not be
     rejected because the keyword is part of an identifier, not a statement. *)
  match Cypher.validate_read_only "RETURN `CREATE` AS x" with
  | Ok () -> ()
  | Error e -> Alcotest.failf "error: %s" (Cypher.show_error e)

let test_cypher_return_columns_backtick_keywords () =
  Alcotest.(check (list string)) "columns" [ "value" ]
    (Cypher.return_columns "MATCH (n) RETURN n.`ORDER` AS value"
     |> Result.fold ~ok:Fun.id
          ~error:(fun e -> Alcotest.failf "%s" (Cypher.show_error e)))

let test_note_show_rejects_indented_frontmatter () =
  (* Note.show must not treat indented --- as a frontmatter delimiter, because
     the parser requires --- at column 0. *)
  let vault = note_vault "note-indented-fm" in
  let dir = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p dir;
  let path = Filename.concat dir "indented.md" in
  write_file path "  ---\n  title: Test\n  ---\nbody\n";
  match Note.show ~vault ~ref:"indented" with
  | Ok { frontmatter = []; _ } -> ()
  | Ok { frontmatter; _ } ->
      Alcotest.failf "expected no frontmatter, got %d fields"
        (List.length frontmatter)
  | Error error -> Alcotest.fail (Note.show_error error)

let test_note_resolve_ref_markdown_extension () =
  (* Note.resolve_ref must find .markdown files when matching by stem, just as
     Vault.walk_files treats them as markdown. *)
  let vault = note_vault "note-markdown-ext" in
  let dir = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p dir;
  write_file (Filename.concat dir "note.markdown") "Body\n";
  match Note.resolve_ref ~vault ~ref:"note" with
  | Ok path ->
      Alcotest.(check string) "path" (Filename.concat dir "note.markdown") path
  | Error error -> Alcotest.fail (Note.show_error error)

let test_note_resolve_ref_vault_relative_path () =
  let vault = note_vault "note-vault-relative-ref" in
  let dir = Filename.concat vault.Vault.root "notes" in
  mkdir_p dir;
  let path = Filename.concat dir "foo.md" in
  write_file path "Body\n";
  match Note.resolve_ref ~vault ~ref:"notes/foo" with
  | Ok resolved -> Alcotest.(check string) "path" path resolved
  | Error error -> Alcotest.fail (Note.show_error error)

let test_note_resolve_ref_uses_configured_sources () =
  let root = temp_dir "note-ref-configured-sources" in
  let workspace = Filename.concat root "workspace" in
  mkdir_p (Filename.concat workspace ".nema");
  mkdir_p (Filename.concat workspace "docs");
  mkdir_p (Filename.concat workspace "plans");
  let docs_path = Filename.concat workspace "docs/foo.md" in
  let ignored_path = Filename.concat workspace "plans/ignored.md" in
  write_file docs_path "Docs\n";
  write_file ignored_path "Ignored\n";
  write_file (Filename.concat workspace ".nema/config.toml")
    (String.concat "\n"
       [
         "default_vault = \"docs\"";
         "";
         "[vaults.docs]";
         "path = \"docs\"";
         "";
       ]);
  match Vault.resolve (Explicit workspace) with
  | Error error -> Alcotest.fail (Vault.show_error error)
  | Ok vault ->
      (match Note.resolve_ref ~vault ~ref:"docs/foo" with
      | Ok resolved -> Alcotest.(check string) "configured path" docs_path resolved
      | Error error -> Alcotest.fail (Note.show_error error));
      (match Note.resolve_ref ~vault ~ref:"plans/ignored" with
      | Error (Note.Note_ref_not_found "plans/ignored") -> ()
      | Error error -> Alcotest.failf "unexpected error: %s" (Note.show_error error)
      | Ok path -> Alcotest.failf "resolved unconfigured path: %s" path)

let test_note_resolve_ref_skips_symlinked_directories () =
  let vault = note_vault "note-symlink-loop-ref" in
  Unix.symlink vault.Vault.root (Filename.concat vault.root "loop");
  match Note.resolve_ref ~vault ~ref:"missing" with
  | Error (Note.Note_ref_not_found "missing") -> ()
  | Error error -> Alcotest.failf "unexpected error: %s" (Note.show_error error)
  | Ok path -> Alcotest.failf "unexpected path: %s" path

let test_reference_definition_escaped_quote_in_title () =
  (* Reference definitions with escaped quotes inside parenthesised titles must
     parse the title boundaries correctly and unescape the content. *)
  let document = parse_ok "[label]: url \"say \\\"hello\\\"\"\n" in
  match document.references with
  | [ { Ast.destination = "url"; title = Some "say \"hello\""; _ } ] -> ()
  | [ { destination; title; _ } ] ->
      Alcotest.failf "destination=%S title=%a" destination
        (Fmt.option Fmt.string) title
  | _ -> Alcotest.fail "expected one reference"

let test_reference_label_collapses_internal_whitespace () =
  let source = "[foo bar][]\n\n[foo   bar]: https://example.com\n" in
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "https://example.com" destination
  | Ok _ -> Alcotest.fail "reference link did not resolve"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_reference_definition_escaped_bracket_label () =
  let source = "[a\\]b][]\n\n[a\\]b]: https://example.com\n" in
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "https://example.com" destination
  | Ok _ -> Alcotest.fail "escaped-bracket reference label did not resolve"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_reference_definition_unescapes_label_and_destination () =
  let document = parse_ok "[foo\\]bar]: a\\)b\\ c\n" in
  match document.references with
  | [ { Ast.label = "foo]bar"; destination = "a)b c"; _ } ] -> ()
  | [ { label; destination; _ } ] ->
      Alcotest.failf "label=%S destination=%S" label destination
  | _ -> Alcotest.fail "expected one reference"

let test_reference_definition_balanced_bracket_label () =
  let source = "[a [b] c]: https://example.com\n\n[a [b] c]\n" in
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "https://example.com" destination
  | Ok _ -> Alcotest.fail "balanced-bracket reference label did not resolve"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_reference_shortcut_link_resolves () =
  let source = "[ref]: https://example.com\n\nSee [ref].\n" in
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Text "See "; _ }; { value = Markdown_link { destination; _ }; _ }; { value = Text "."; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "https://example.com" destination
  | Ok _ -> Alcotest.fail "shortcut reference link did not resolve"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_image_reference_link_resolves () =
  let source = "[img]: /image.png\n\n![alt][img] ![img][] ![img]\n" in
  match Parser.parse source with
  | Ok
      {
        Ast.blocks =
          [
            {
              value =
                Paragraph
                  [
                    { value = Image { destination = "/image.png"; _ }; _ };
                    { value = Text " "; _ };
                    { value = Image { destination = "/image.png"; _ }; _ };
                    { value = Text " "; _ };
                    { value = Image { destination = "/image.png"; _ }; _ };
                  ];
              _;
            };
          ];
        _;
      } ->
      ()
  | Ok _ -> Alcotest.fail "image reference links did not resolve"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_reference_definition_title_on_next_line () =
  let source = "[ref][]\n\n[ref]: https://example.com\n  \"Title\"\n" in
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Markdown_link { title = Some "Title"; _ }; _ } ]; _ } ]; _ } -> ()
  | Ok _ -> Alcotest.fail "reference title on next line not parsed"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_reference_definition_trailing_garbage_not_silently_dropped () =
  let doc = parse_ok "[x]: /url \"title\" garbage\n" in
  Alcotest.(check int) "no accepted malformed reference" 0
    (List.length doc.references);
  match doc.blocks with
  | [ { Ast.value = Paragraph [ { value = Text text; _ } ]; _ } ] ->
      Alcotest.(check string) "line preserved" "[x]: /url \"title\" garbage" text
  | _ -> Alcotest.fail "malformed reference was not preserved"

let test_inline_link_escaped_quote_in_title () =
  (* Inline markdown links with escaped quotes inside titles must preserve the
     title through parsing. *)
  let document = parse_ok "[label](url \"say \\\"hello\\\"\")\n" in
  match document.blocks with
  | [
   {
     Ast.value =
       Paragraph
         [
           {
             value =
               Markdown_link { destination = "url"; title = Some "say \"hello\""; _ };
             _;
           };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected inline link with escaped quote in title"

let test_angle_link_destination_allows_paren () =
  match Parser.parse "[x](<foo)bar>)\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "foo)bar" destination
  | Ok _ -> Alcotest.fail "expected markdown link"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_angle_link_destination_rejects_newline () =
  match Parser.parse "[x](<a\nb>)\n" with
  | Ok
      {
        Ast.blocks =
          [
            {
              value =
                Paragraph
                  [
                    { value = Text "[x]("; _ };
                    { value = Html_inline "<a\nb>"; _ };
                    { value = Text ")"; _ };
                  ];
              _;
            };
          ];
        _;
      } ->
      ()
  | Ok _ -> Alcotest.fail "expected literal paragraph"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_inline_link_destination_unescapes_backslashes () =
  match Parser.parse "[x](a\\)b\\ c)\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "a)b c" destination
  | Ok _ -> Alcotest.fail "expected markdown link"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_autolink_keeps_backslashes_literal () =
  match Parser.parse "<http://example.com/\\>>\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Autolink destination; _ }; { value = Text ">"; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "http://example.com/\\" destination
  | Ok _ -> Alcotest.fail "expected autolink followed by literal >"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let paragraph_inlines source =
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph inlines; _ } ]; _ } -> inlines
  | Ok _ -> Alcotest.fail "expected single paragraph"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let check_single_autolink expected source =
  match paragraph_inlines source with
  | [ { value = Autolink actual; _ } ] ->
      Alcotest.(check string) "destination" expected actual
  | _ -> Alcotest.fail "expected single autolink"

let test_autolink_accepts_absolute_uri_without_payload () =
  match Parser.parse "<http://>\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Autolink destination; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "http://" destination
  | Ok _ -> Alcotest.fail "expected CommonMark absolute URI autolink"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_autolink_accepts_commonmark_absolute_uri_schemes () =
  check_single_autolink "irc://foo.bar:2233/baz" "<irc://foo.bar:2233/baz>\n";
  check_single_autolink "file:///etc/hosts" "<file:///etc/hosts>\n";
  check_single_autolink "SSH://git@example.com/repo" "<SSH://git@example.com/repo>\n"

let test_autolink_accepts_commonmark_email_addresses () =
  check_single_autolink "foo+special@Bar.baz-bar0.com"
    "<foo+special@Bar.baz-bar0.com>\n"

let test_autolink_rejects_angle_whitespace () =
  match paragraph_inlines "<https://example.com/foo bar>\n" with
  | [ { value = Text "<https://example.com/foo bar>"; _ } ] -> ()
  | _ -> Alcotest.fail "expected literal text for autolink containing whitespace"

let test_bare_url_autolink_excludes_trailing_punctuation () =
  match paragraph_inlines "Read https://example.com/path.\n" with
  | [ { value = Text "Read "; _ };
      { value = Autolink "https://example.com/path"; _ };
      { value = Text "."; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected bare URL autolink without trailing period"

let test_bare_domain_url_autolink_excludes_trailing_period () =
  match paragraph_inlines "Read https://example.com.\n" with
  | [ { value = Text "Read "; _ };
      { value = Autolink "https://example.com"; _ };
      { value = Text "."; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected bare domain URL autolink without trailing period"

let test_bare_email_autolink () =
  match paragraph_inlines "Contact foo+tag@bar.baz\n" with
  | [ { value = Text "Contact "; _ }; { value = Autolink "foo+tag@bar.baz"; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected bare email autolink"

let test_angle_autolink_followed_by_tag () =
  match paragraph_inlines "<ftp://example.com>#tag\n" with
  | [ { value = Autolink "ftp://example.com"; _ }; { value = Tag "tag"; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected angle autolink followed by tag"

let test_bare_url_fragment_then_tag () =
  match paragraph_inlines "Look at https://example.com#section #tag.\n" with
  | [ { value = Text "Look at "; _ };
      { value = Autolink "https://example.com#section"; _ };
      { value = Text " "; _ };
      { value = Tag "tag"; _ };
      { value = Text "."; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected bare URL fragment and separate tag"

let test_obsidian_tag_format_rules () =
  List.iter
    (fun source ->
      match paragraph_inlines (source ^ "\n") with
      | [ { value = Text text; _ } ] -> Alcotest.(check string) source source text
      | _ -> Alcotest.failf "expected %S to stay literal text" source)
    [ "#123"; "#0"; "#/hello"; "#//"; "#//a" ];
  List.iter
    (fun (source, tag, trailing) ->
      match paragraph_inlines (source ^ "\n") with
      | [ { value = Tag actual; _ }; { value = Text actual_trailing; _ } ] ->
          Alcotest.(check string) (source ^ " tag") tag actual;
          Alcotest.(check string) (source ^ " trailing") trailing actual_trailing
      | _ -> Alcotest.failf "expected %S to stop before invalid slash segment" source)
    [
      ("#hello/", "hello", "/");
      ("#a/b/", "a/b", "/");
      ("#a//b", "a", "//b");
      ("#a/b//c", "a/b", "//c");
    ]

let test_obsidian_tag_unicode_and_escapes () =
  let describe inlines =
    inlines
    |> List.map (fun (inline : Ast.inline) ->
           match inline.value with
           | Text text -> Printf.sprintf "Text %S" text
           | Tag tag -> Printf.sprintf "Tag %S" tag
           | _ -> "Other")
    |> String.concat "; "
  in
  let inlines =
    paragraph_inlines "#täg é#tag 字#tag #a#b #tag\\/sub #tag\\_sub #tag\\-sub\n"
  in
  match inlines with
  | [
   { value = Tag "täg"; _ };
   { value = Text " é#tag 字#tag "; _ };
   { value = Tag "a"; _ };
   { value = Tag "b"; _ };
   { value = Text " "; _ };
   { value = Tag "tag/sub"; _ };
   { value = Text " "; _ };
   { value = Tag "tag_sub"; _ };
   { value = Text " "; _ };
   { value = Tag "tag-sub"; _ };
  ] ->
      ()
  | _ ->
      Alcotest.failf "expected Obsidian tag Unicode, boundary, and escape behavior; got %s"
        (describe inlines)

let test_obsidian_tag_hyphen_is_allowed () =
  match paragraph_inlines "#-hello #--- #kebab-case\n" with
  | [
   { value = Tag "-hello"; _ };
   { value = Text " "; _ };
   { value = Tag "---"; _ };
   { value = Text " "; _ };
   { value = Tag "kebab-case"; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected hyphen to be an allowed Obsidian tag character"

let test_embed_alias_keeps_block_id_text () =
  match paragraph_inlines "![[Note|alias ^id]]\n" with
  | [ { value = Embed { target = "Note"; alias = Some [ { value = Text "alias ^id"; _ } ]; _ }; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected block id syntax to stay inside embed alias"

let test_embed_like_image_alt_stays_text () =
  match paragraph_inlines "![![[Note]]](image.png)\n" with
  | [ { value = Image { destination = "image.png"; alt = [ { value = Text "![[Note]]"; _ } ]; _ }; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected embed-like image alt text"

let test_link_destination_gt_roundtrip () =
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Markdown_link
                        {
                          label = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "x" } ];
                          destination = "a>b c";
                          title = None;
                        };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value =
          Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "destination" "a>b c" destination
  | _ -> Alcotest.failf "link destination with > did not roundtrip: %S" emitted

let test_markdown_link_title_trailing_garbage_not_dropped () =
  match Parser.parse "[x](url \"title\" garbage)\n" with
  | Ok { Ast.blocks = [ { value = Paragraph [ { value = Text text; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "literal preserved" "[x](url \"title\" garbage)" text
  | Ok _ -> Alcotest.fail "malformed link should not silently drop trailing text"
  | Error error -> Alcotest.failf "%a" Parse_error.pp error

let test_note_create_directory_collision_tries_suffix () =
  (* If a directory exists with the same stem as the generated note filename,
     Note.create should try suffixes rather than crashing on EISDIR. *)
  let vault = note_vault "note-dir-collision" in
  let zettel = Filename.concat vault.Vault.root "zettelkasten" in
  mkdir_p zettel;
  let collision = Filename.concat zettel "202605271234-my-title.md" in
  Unix.mkdir collision 0o755;
  let now = local_time 2026 5 27 12 34 0 in
  match
    run_note_effect
      (Note.create ~now ~uuid:"00000000-0000-4000-8000-000000000000"
         ~vault ~kind:"note" ~title:"My Title" ~edit:false ())
  with
  | Ok path ->
      Alcotest.(check bool) "used suffix" true
        (String.ends_with ~suffix:"-2.md" path)
  | Error error -> Alcotest.failf "directory collision raised error: %s" error

let test_emitter_highlight_escapes_equals () =
  (* Highlight contents containing '==' must be escaped on emission so the
     re-parser does not close the highlight early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Highlight [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a ==b== c" } ];
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Highlight contents; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "highlight text roundtrips" "a ==b== c"
        (String.concat "" (inline_texts contents))
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_html_inline_escapes_bracket () =
  (* Inline HTML can contain '[' in a valid quoted attribute value without the
     re-parser treating it as the start of a markdown link or image. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
	              Paragraph
	                [
	                  {
	                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
	                    value = Ast.Text "x ";
	                  };
	                  {
	                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
	                    value = Ast.Html_inline "<span data-x=\"[attr]\">";
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
	  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Text "x "; _ }; { value = Html_inline "<span data-x=\"[attr]\">"; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_strong_escapes_asterisk () =
  (* Strong contents containing '**' must be escaped on emission so the
     re-parser does not close the strong span early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Strong [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a **b** c" } ];
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Strong contents; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "strong text roundtrips" "a **b** c"
        (String.concat "" (inline_texts contents))
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_markdown_link_label_escapes_bracket () =
  (* Markdown link labels containing ']' must be escaped on emission so the
     re-parser does not close the label early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value =
                      Ast.Markdown_link
                        {
                          label = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a]b" } ];
                          destination = "url";
                          title = None;
                        };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Markdown_link { label; _ }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "link label roundtrips" "a]b"
        (String.concat "" (inline_texts label))
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_dataview_value_escapes_colons () =
  (* Dataview field values containing '::' must be escaped on emission so the
     re-parser does not treat them as a nested dataview separator. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Dataview_field { key = "field"; value = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a :: b" } ] };
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Dataview_field { key = "field"; value }; _ } ]; _ } ]; _ } ->
      Alcotest.(check string) "dataview value roundtrips" "a :: b"
        (String.concat "" (inline_texts value))
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_callout_title_escapes_bracket () =
  (* Callout titles containing ']' must be escaped on emission so the re-parser
     does not close the callout marker early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Ast.Callout
                {
                  kind = "note";
                  title = [ { position = Position.unsafe_make ~start_offset:0 ~end_offset:0; value = Ast.Text "a]b" } ];
                  contents = [];
                };
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Callout { title; _ }; _ } ]; _ } ->
      Alcotest.(check string) "callout title roundtrips" "a]b"
        (String.concat "" (inline_texts title))
  | Ok { blocks = blocks; _ } ->
      Alcotest.failf "reparsed as %d blocks" (List.length blocks)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error

let test_emitter_footnote_ref_escapes_bracket () =
  (* Footnote labels containing ']' must be escaped on emission so the
     re-parser does not close the footnote ref early. *)
  let document =
    {
      Ast.position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
      frontmatter = None;
      body_start = 0;
      references = [];
      blocks =
        [
          {
            position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
            block_id = None;
            value =
              Paragraph
                [
                  {
                    position = Position.unsafe_make ~start_offset:0 ~end_offset:0;
                    value = Ast.Footnote_ref "a]b";
                  };
                ];
          };
        ];
    }
  in
  let emitted = Emitter.emit document in
  match Parser.parse emitted with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Footnote_ref "a]b"; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_emitter_autolink_escapes_gt () =
  (* CommonMark autolinks close at the first '>'; backslash escapes are not
     active inside the autolink body. *)
  match Parser.parse "<https://example.com/a\\>b>\n" with
  | Ok { blocks = [ { Ast.value = Paragraph [ { value = Autolink "https://example.com/a\\"; _ }; { value = Text "b>"; _ } ]; _ } ]; _ } ->
      ()
  | Ok { blocks = [ { Ast.value = Paragraph inlines; _ } ]; _ } ->
      Alcotest.failf "reparsed as %d inlines" (List.length inlines)
  | Error error -> Alcotest.failf "reparse failed: %a" Parse_error.pp error
  | Ok _ -> Alcotest.fail "unexpected reparsed shape"

let test_cypher_validate_read_only_allows_create_in_rel_type () =
  (* CREATE as a relationship type in a MATCH pattern is not a mutating
     statement and must not be rejected by validate_read_only. *)
  match Cypher.validate_read_only "MATCH ()-[:CREATE]->() RETURN 1 AS value" with
  | Ok () -> ()
  | Error e -> Alcotest.failf "error: %s" (Cypher.show_error e)

let test_cypher_validate_read_only_nested_comment () =
  (* Cypher block comments do not nest: LadybugDB/Kuzu's lexer
     ('/*' ( ~[*] | '*' ~'/' )* '*/') ends the comment at the FIRST '*/'. So in
     this query the engine sees "CREATE still comment */ RETURN 1" as live code.
     The read-only guard must therefore REJECT it; treating the comments as
     nested would let a mutating statement bypass validation. *)
  match
    Cypher.validate_read_only
      "/* outer /* inner */ CREATE still comment */ RETURN 1"
  with
  | Error (Cypher.Mutating_keyword "CREATE") -> ()
  | Error e -> Alcotest.failf "unexpected error: %s" (Cypher.show_error e)
  | Ok () ->
      Alcotest.fail
        "expected CREATE exposed by the first '*/' to be rejected (comments do not nest)"

let test_note_resolve_ambiguous_and_missing_mode () =
  let vault = note_vault "note-errors" in
  let left = Filename.concat vault.Vault.root "a" in
  let right = Filename.concat vault.root "b" in
  mkdir_p left;
  mkdir_p right;
  write_file (Filename.concat left "same.md") "A\n";
  write_file (Filename.concat right "same.md") "B\n";
  (match Note.resolve_ref ~vault ~ref:"same" with
  | Ok _ -> Alcotest.fail "expected ambiguous ref"
  | Error error ->
      let message = Note.show_error error in
      Alcotest.(check bool) "ambiguous" true
        (string_contains_substring "ambiguous" message));
  match Note.parse_update_json "{}" with
  | Ok _ -> Alcotest.fail "expected missing update input"
  | Error error ->
      let message = Note.show_error error in
      Alcotest.(check bool) "missing input" true
        (string_contains_substring "requires" message)

let () =
  Alcotest.run "nema"
    [
      ( "parser",
        [
          Alcotest.test_case "frontmatter and heading" `Quick
            test_frontmatter_and_heading;
          Alcotest.test_case "crlf inline positions" `Quick
            test_crlf_inline_positions;
          Alcotest.test_case "two marker line is not thematic break" `Quick
            test_two_marker_line_is_not_thematic_break;
          Alcotest.test_case "blocks and obsidian inlines" `Quick
            test_blocks_and_obsidian_inlines;
          Alcotest.test_case "footnote definition continuation" `Quick
            test_footnote_definition_continuation;
          Alcotest.test_case "footnote continuation roundtrip" `Quick
            test_footnote_definition_continuation_roundtrip;
          Alcotest.test_case "footnote definition trimmed content position" `Quick
            test_footnote_definition_trimmed_content_position;
          Alcotest.test_case "footnote reference label normalization" `Quick
            test_footnote_reference_label_normalization;
          Alcotest.test_case "footnote definition label and block id normalization" `Quick
            test_footnote_definition_label_and_block_id_normalization;
          Alcotest.test_case "footnote definition inside list item" `Quick
            test_footnote_definition_inside_list_item;
          Alcotest.test_case "footnote definition lazy and blank continuations" `Quick
            test_footnote_definition_lazy_and_blank_continuations;
          Alcotest.test_case "footnote definition CommonMark edge cases" `Quick
            test_footnote_definition_commonmark_edge_cases;
          Alcotest.test_case "obsidian embeds and block ids" `Quick
            test_obsidian_embed_and_block_ids;
          Alcotest.test_case "wikilink alias inline AST and block id" `Quick
            test_wikilink_alias_inline_ast_and_block_id;
          Alcotest.test_case "wikilink empty target alias literal" `Quick
            test_wikilink_empty_target_with_alias_is_literal;
          Alcotest.test_case "wikilink escaped delimiters" `Quick
            test_wikilink_escaped_delimiters;
          Alcotest.test_case "wikilink delimiter edge cases" `Quick
            test_wikilink_delimiter_edge_cases;
          Alcotest.test_case "wikilink rejects nested target delimiters" `Quick
            test_wikilink_rejects_nested_target_delimiters;
          Alcotest.test_case "nested wikilink in alias" `Quick
            test_nested_wikilink_in_alias;
          Alcotest.test_case "trailing block ids inside inline containers" `Quick
            test_trailing_block_ids_inside_inline_containers;
          Alcotest.test_case "setext and ordered lists" `Quick
            test_setext_and_ordered_lists;
          Alcotest.test_case "setext non-paragraph false positives" `Quick
            test_setext_does_not_steal_non_paragraph_blocks;
          Alcotest.test_case "pipe tables unsupported as paragraph" `Quick
            test_pipe_tables_are_plain_paragraphs;
          Alcotest.test_case "nested lists and indented code" `Quick
            test_nested_lists_and_indented_code;
          Alcotest.test_case "list item continuation paragraph" `Quick
            test_list_item_continuation_paragraph;
          Alcotest.test_case "list item continuation blocks" `Quick
            test_list_item_continuation_blocks;
          Alcotest.test_case "loose list item continuation block" `Quick
            test_loose_list_item_continuation_block;
          Alcotest.test_case "list marker accepts tab after marker" `Quick
            test_list_marker_accepts_tab_after_marker;
          Alcotest.test_case "list marker boundaries" `Quick
            test_list_marker_boundaries;
          Alcotest.test_case "ordered non-1 does not interrupt paragraph" `Quick
            test_ordered_non_one_does_not_interrupt_paragraph;
          Alcotest.test_case "task list marker edge cases" `Quick
            test_task_list_marker_edge_cases;
          Alcotest.test_case "list lazy blank and hard break continuations" `Quick
            test_list_lazy_blank_and_hard_break_continuations;
          Alcotest.test_case "frontmatter errors" `Quick test_frontmatter_errors;
          Alcotest.test_case "frontmatter error position" `Quick
            test_frontmatter_error_position;
          Alcotest.test_case "frontmatter rejects YAML features" `Quick
            test_frontmatter_rejects_yaml_features;
          Alcotest.test_case "frontmatter multiline list" `Quick
            test_frontmatter_multiline_list;
          Alcotest.test_case "frontmatter nested object" `Quick
            test_frontmatter_nested_object;
          Alcotest.test_case "frontmatter list objects and escapes" `Quick
            test_frontmatter_list_objects_and_escapes;
          Alcotest.test_case "frontmatter unicode escape decoding" `Quick
            test_frontmatter_unicode_escape_decoding;
          Alcotest.test_case "frontmatter list object empty key nested value"
            `Quick test_frontmatter_list_object_empty_key_nested_value;
          Alcotest.test_case "frontmatter colon scalars and punctuation" `Quick
            test_frontmatter_list_colon_scalars_and_plain_punctuation;
          Alcotest.test_case "frontmatter plain scalar inline comment" `Quick
            test_frontmatter_plain_scalar_strips_inline_comment;
          Alcotest.test_case "frontmatter single quoted string unescapes quote"
            `Quick test_frontmatter_single_quoted_string_unescapes_quote;
          Alcotest.test_case "frontmatter feature error row position" `Quick
            test_frontmatter_yaml_feature_error_uses_row_position;
          Alcotest.test_case "frontmatter flow object empty key" `Quick
            test_frontmatter_flow_object_rejects_empty_key;
          Alcotest.test_case "frontmatter ISO date" `Quick
            test_frontmatter_iso_date;
          Alcotest.test_case "frontmatter invalid dates are strings" `Quick
            test_frontmatter_invalid_dates_are_strings;
          Alcotest.test_case "frontmatter rejects malformed number" `Quick
            test_frontmatter_rejects_malformed_number;
          Alcotest.test_case "frontmatter accepts dot prefixed number" `Quick
            test_frontmatter_accepts_dot_prefixed_number;
          Alcotest.test_case "frontmatter accepts minus dot prefixed number" `Quick
            test_frontmatter_accepts_minus_dot_prefixed_number;
          Alcotest.test_case "frontmatter accepts scientific notation" `Quick
            test_frontmatter_accepts_scientific_notation;
          Alcotest.test_case "frontmatter accepts trailing comma in flow list" `Quick
            test_frontmatter_accepts_trailing_comma_in_flow_list;
          Alcotest.test_case "frontmatter accepts trailing comma in flow object" `Quick
            test_frontmatter_accepts_trailing_comma_in_flow_object;
          Alcotest.test_case "frontmatter rejects malformed object keys" `Quick
            test_frontmatter_rejects_malformed_object_keys;
          Alcotest.test_case "frontmatter multiline scalars and flow collections" `Quick
            test_frontmatter_multiline_scalars_and_flow_collections;
          Alcotest.test_case "commonmark extra inlines" `Quick
            test_commonmark_extra_inlines;
          Alcotest.test_case "nested emphasis and strong" `Quick
            test_nested_emphasis_and_strong;
          Alcotest.test_case "inline escapes and delimiter flanking" `Quick
            test_inline_escapes_and_delimiter_flanking;
          Alcotest.test_case "inline delimiters skip opaque constructs" `Quick
            test_inline_delimiters_skip_opaque_constructs;
          Alcotest.test_case "trailing block id ignores trailing spaces" `Quick
            test_trailing_block_id_ignores_trailing_spaces;
          Alcotest.test_case "block id requires whitespace and block end" `Quick
            test_block_id_requires_whitespace_and_block_end;
          Alcotest.test_case "list item continuation trailing block id" `Quick
            test_list_item_continuation_trailing_block_id;
          Alcotest.test_case "heading block id before content hashes" `Quick
            test_heading_block_id_requires_space_before_closing_hashes;
          Alcotest.test_case "caret inside word is text not block id" `Quick
            test_caret_inside_word_is_text_not_block_id;
          Alcotest.test_case "url fragment is not tag" `Quick
            test_url_fragment_is_not_tag;
          Alcotest.test_case "multi-line setext heading" `Quick
            test_multiline_setext_heading;
          Alcotest.test_case "setext CommonMark marker rules" `Quick
            test_setext_commonmark_marker_rules;
          Alcotest.test_case "indented footnote definition" `Quick
            test_indented_footnote_definition;
          Alcotest.test_case "malformed reference title continuation is not dropped" `Quick
            test_malformed_reference_title_continuation_is_not_dropped;
          Alcotest.test_case "math span delimiter rules" `Quick
            test_math_span_delimiter_rules;
          Alcotest.test_case "math block list continuations" `Quick
            test_math_block_list_continuations;
          Alcotest.test_case "first-line thematic break" `Quick
            test_first_line_thematic_break_not_frontmatter_error;
          Alcotest.test_case "thematic break tabs and indented code" `Quick
            test_thematic_break_tabs_and_indented_code;
          Alcotest.test_case "unterminated YAML frontmatter errors" `Quick
            test_unterminated_yaml_frontmatter_errors;
          Alcotest.test_case "reference links" `Quick test_reference_links;
          Alcotest.test_case "indented reference definition" `Quick
            test_indented_reference_definition;
          Alcotest.test_case "paragraph stops before reference definition" `Quick
            test_paragraph_stops_before_reference_definition;
          Alcotest.test_case "html block termination" `Quick
            test_html_block_termination;
          Alcotest.test_case "html block CommonMark rules" `Quick
            test_html_block_commonmark_rules;
          Alcotest.test_case "autolink and inline HTML at line start" `Quick
            test_autolink_and_inline_html_at_line_start;
          Alcotest.test_case "inline HTML preserves gt in quoted attribute" `Quick
            test_inline_html_preserves_gt_in_quoted_attribute;
          Alcotest.test_case "inline HTML special delimiters" `Quick
            test_inline_html_special_delimiters;
          Alcotest.test_case "inline HTML is opaque for emphasis" `Quick
            test_inline_html_is_opaque_for_emphasis;
          Alcotest.test_case "code precedence and opaque extensions" `Quick
            test_code_precedence_and_opaque_extensions;
          Alcotest.test_case "inferred excalidraw code block roundtrip" `Quick
            test_inferred_excalidraw_code_block_roundtrip;
          Alcotest.test_case "fenced code precedes setext" `Quick
            test_fenced_code_precedes_setext;
          Alcotest.test_case "code span normalizes line endings" `Quick
            test_code_span_normalizes_line_endings;
          Alcotest.test_case "fenced code normalizes content indent and newlines" `Quick
            test_fenced_code_normalizes_content_indent_and_newlines;
          Alcotest.test_case "variable length fenced code" `Quick
            test_variable_length_fenced_code;
          Alcotest.test_case "code span runs and link delimiters" `Quick
            test_code_span_backtick_runs_and_link_delimiters;
          Alcotest.test_case "code span emit backtick roundtrip" `Quick
            test_code_span_emit_backtick_roundtrip;
          Alcotest.test_case "ATX headings and unclosed positions" `Quick
            test_atx_heading_normalization_and_unclosed_positions;
          Alcotest.test_case "ATX heading multiple spaces position" `Quick
            test_atx_heading_multiple_spaces_position;
          Alcotest.test_case "fenced code rejects invalid closer" `Quick
            test_fenced_code_rejects_invalid_closer;
          Alcotest.test_case "nested block positions use original source" `Quick
            test_nested_block_positions_use_original_source;
          Alcotest.test_case "block quote lazy continuations" `Quick
            test_block_quote_lazy_continuations;
          Alcotest.test_case "callout marker and block id rules" `Quick
            test_callout_marker_and_block_id_rules;
          Alcotest.test_case "indented blockquote and code emit newline" `Quick
            test_indented_blockquote_and_code_emit_newline;
          Alcotest.test_case "bracketed Dataview field" `Quick
            test_bracketed_dataview_field;
          Alcotest.test_case "Dataview empty key stays literal" `Quick
            test_dataview_empty_key_stays_literal;
          Alcotest.test_case "Dataview value does not recurse" `Quick
            test_dataview_value_does_not_recurse;
          Alcotest.test_case "Dataview does not preempt markdown links" `Quick
            test_dataview_does_not_preempt_markdown_links;
          Alcotest.test_case "Dataview value code span with bracket" `Quick
            test_dataview_value_code_span_with_bracket;
          Alcotest.test_case "Dataview unmatched nested bracket stays literal" `Quick
            test_dataview_unmatched_nested_bracket_stays_literal;
          Alcotest.test_case "frontmatter flow commas and block scalars" `Quick
            test_frontmatter_flow_commas_and_block_scalars;
          Alcotest.test_case "frontmatter rejects malformed flow and keys" `Quick
            test_frontmatter_rejects_malformed_flow_and_keys;
          Alcotest.test_case "highlight nested delimiters not skipped" `Quick
            test_highlight_nested_delimiters_not_skipped;
          Alcotest.test_case "emphasis triple delimiter preference" `Quick
            test_emphasis_triple_delimiter_preference;
          Alcotest.test_case "emphasis CommonMark edge cases" `Quick
            test_emphasis_commonmark_edge_cases;
          Alcotest.test_case "highlight rejects empty or space padded runs" `Quick
            test_highlight_rejects_empty_or_space_padded_runs;
          Alcotest.test_case "emitter escapes dollar and equals" `Quick
            test_emitter_escapes_dollar_and_equals;
          Alcotest.test_case "frontmatter unquote escapes before closing quote" `Quick
            test_frontmatter_unquote_escapes_before_closing_quote;
          Alcotest.test_case "frontmatter plain indicator text" `Quick
            test_frontmatter_plain_indicator_text;
          Alcotest.test_case "frontmatter double quoted extended escapes" `Quick
            test_frontmatter_double_quoted_extended_escapes;
          Alcotest.test_case "frontmatter rejects malformed quoted and flow scalars" `Quick
            test_frontmatter_rejects_malformed_quoted_and_flow_scalars;
          Alcotest.test_case "footnote definition empty label" `Quick
            test_footnote_definition_empty_label;
          Alcotest.test_case "footnote definition escaped label" `Quick
            test_footnote_definition_escaped_label;
          Alcotest.test_case "footnote definition escaped label requires close" `Quick
            test_footnote_definition_escaped_label_requires_close;
          Alcotest.test_case "reference definition parenthesized title with url paren" `Quick
            test_reference_definition_parenthesized_title_with_url_paren;
          Alcotest.test_case "emitter escapes bang bracket" `Quick
            test_emitter_escapes_bang_bracket;
          Alcotest.test_case "list item thematic break continuation" `Quick
            test_list_item_thematic_break_continuation;
          Alcotest.test_case "paragraph does not consume footnote definition" `Quick
            test_paragraph_does_not_consume_footnote_definition;
          Alcotest.test_case "paragraph does not consume HTML block start" `Quick
            test_paragraph_does_not_consume_html_block_start;
          Alcotest.test_case "emphasis delimiter skips math span" `Quick
            test_emphasis_delimiter_skips_math_span;
          Alcotest.test_case "heading inside list item without blank" `Quick
            test_heading_inside_list_item_without_blank;
          Alcotest.test_case "wikilink rejects empty heading" `Quick
            test_wikilink_rejects_empty_heading;
          Alcotest.test_case "wikilink same-note block ref" `Quick
            test_wikilink_same_note_block_ref;
          Alcotest.test_case "reference definition nested paren title" `Quick
            test_reference_definition_nested_paren_title;
          Alcotest.test_case "frontmatter block quoted key unquoted" `Quick
            test_frontmatter_block_quoted_key_unquoted;
          Alcotest.test_case "wikilink target with hash roundtrip" `Quick
            test_wikilink_target_with_hash_roundtrip;
          Alcotest.test_case "frontmatter tab indented list" `Quick
            test_frontmatter_tab_indented_list;
          Alcotest.test_case "code block with fence in contents roundtrip" `Quick
            test_code_block_with_fence_in_contents_roundtrip;
          Alcotest.test_case "emitter code span backtick roundtrip" `Quick
            test_emitter_code_span_backtick_roundtrip;
          Alcotest.test_case "plain text with escapable characters roundtrips" `Quick
            test_plain_text_with_escapable_characters_roundtrips;
           Alcotest.test_case "math block without trailing newline roundtrips" `Quick
            test_math_block_without_trailing_newline_roundtrips;
           Alcotest.test_case "math block with inner delimiter roundtrips" `Quick
            test_math_block_with_inner_delimiter_roundtrips_or_is_rejected;
           Alcotest.test_case "math block with fence in contents roundtrip" `Quick
            test_math_block_with_fence_in_contents_roundtrip;
          Alcotest.test_case "math block with long inner dollar line roundtrips" `Quick
            test_math_block_with_long_inner_dollar_line_roundtrips;
          Alcotest.test_case "reference definition escaped quote in title" `Quick
            test_reference_definition_escaped_quote_in_title;
          Alcotest.test_case "reference label collapses internal whitespace" `Quick
            test_reference_label_collapses_internal_whitespace;
          Alcotest.test_case "reference definition escaped bracket label" `Quick
            test_reference_definition_escaped_bracket_label;
          Alcotest.test_case "reference definition unescapes label and destination" `Quick
            test_reference_definition_unescapes_label_and_destination;
          Alcotest.test_case "reference definition balanced bracket label" `Quick
            test_reference_definition_balanced_bracket_label;
          Alcotest.test_case "reference shortcut link resolves" `Quick
            test_reference_shortcut_link_resolves;
          Alcotest.test_case "image reference link resolves" `Quick
            test_image_reference_link_resolves;
          Alcotest.test_case "reference definition title on next line" `Quick
            test_reference_definition_title_on_next_line;
          Alcotest.test_case "reference definition trailing garbage not dropped" `Quick
            test_reference_definition_trailing_garbage_not_silently_dropped;
          Alcotest.test_case "inline link escaped quote in title" `Quick
            test_inline_link_escaped_quote_in_title;
          Alcotest.test_case "angle link destination allows paren" `Quick
            test_angle_link_destination_allows_paren;
          Alcotest.test_case "angle link destination rejects newline" `Quick
            test_angle_link_destination_rejects_newline;
          Alcotest.test_case "inline link destination unescapes backslashes" `Quick
            test_inline_link_destination_unescapes_backslashes;
          Alcotest.test_case "autolink keeps backslashes literal" `Quick
            test_autolink_keeps_backslashes_literal;
          Alcotest.test_case "autolink accepts absolute URI without payload"
            `Quick test_autolink_accepts_absolute_uri_without_payload;
          Alcotest.test_case "autolink accepts CommonMark URI schemes" `Quick
            test_autolink_accepts_commonmark_absolute_uri_schemes;
          Alcotest.test_case "autolink accepts CommonMark email addresses" `Quick
            test_autolink_accepts_commonmark_email_addresses;
          Alcotest.test_case "autolink rejects angle whitespace" `Quick
            test_autolink_rejects_angle_whitespace;
          Alcotest.test_case "bare URL autolink excludes trailing punctuation"
            `Quick test_bare_url_autolink_excludes_trailing_punctuation;
          Alcotest.test_case
            "bare domain URL autolink excludes trailing period" `Quick
            test_bare_domain_url_autolink_excludes_trailing_period;
          Alcotest.test_case "bare email autolink" `Quick test_bare_email_autolink;
          Alcotest.test_case "angle autolink followed by tag" `Quick
            test_angle_autolink_followed_by_tag;
          Alcotest.test_case "bare URL fragment then tag" `Quick
            test_bare_url_fragment_then_tag;
          Alcotest.test_case "Obsidian tag format rules" `Quick
            test_obsidian_tag_format_rules;
          Alcotest.test_case "Obsidian tag Unicode and escapes" `Quick
            test_obsidian_tag_unicode_and_escapes;
          Alcotest.test_case "Obsidian tag hyphen is allowed" `Quick
            test_obsidian_tag_hyphen_is_allowed;
          Alcotest.test_case "embed alias keeps block id text" `Quick
            test_embed_alias_keeps_block_id_text;
          Alcotest.test_case "embed-like image alt stays text" `Quick
            test_embed_like_image_alt_stays_text;
          Alcotest.test_case "link destination gt roundtrip" `Quick
            test_link_destination_gt_roundtrip;
          Alcotest.test_case "markdown link title trailing garbage not dropped" `Quick
            test_markdown_link_title_trailing_garbage_not_dropped;
          Alcotest.test_case "emitter math span escapes dollar" `Quick
            test_emitter_math_span_escapes_dollar;
          Alcotest.test_case "emitter markdown link destination escapes paren" `Quick
            test_emitter_markdown_link_destination_escapes_paren;
          Alcotest.test_case "markdown link destination unbalanced paren roundtrips" `Quick
            test_markdown_link_destination_unbalanced_paren_roundtrips;
          Alcotest.test_case "markdown note links are collected for graph" `Quick
            test_markdown_note_links_are_collected_for_graph;
          Alcotest.test_case
            "markdown link angle destination with title roundtrip" `Quick
            test_markdown_link_angle_destination_with_title_roundtrip;
          Alcotest.test_case "emitter image alt escapes bracket" `Quick
            test_emitter_image_alt_escapes_bracket;
          Alcotest.test_case "emitter autolink escapes gt" `Quick
            test_emitter_autolink_escapes_gt;
          Alcotest.test_case "emitter highlight escapes equals" `Quick
            test_emitter_highlight_escapes_equals;
          Alcotest.test_case "emitter footnote ref escapes bracket" `Quick
            test_emitter_footnote_ref_escapes_bracket;
          Alcotest.test_case "emitter callout title escapes bracket" `Quick
            test_emitter_callout_title_escapes_bracket;
          Alcotest.test_case "emitter strong escapes asterisk" `Quick
            test_emitter_strong_escapes_asterisk;
          Alcotest.test_case "emitter markdown link label escapes bracket" `Quick
            test_emitter_markdown_link_label_escapes_bracket;
          Alcotest.test_case "emitter dataview value escapes colons" `Quick
            test_emitter_dataview_value_escapes_colons;
          Alcotest.test_case "emitter wikilink alias escapes pipe" `Quick
            test_emitter_wikilink_alias_escapes_pipe;
          Alcotest.test_case "emitter html inline escapes bracket" `Quick
            test_emitter_html_inline_escapes_bracket;
          Alcotest.test_case "emitter link title escapes quote" `Quick
            test_emitter_link_title_escapes_quote;
          Alcotest.test_case "emitter image title escapes quote" `Quick
            test_emitter_image_title_escapes_quote;
          Alcotest.test_case "emitter reference title escapes quote" `Quick
            test_emitter_reference_title_escapes_quote;
          Alcotest.test_case "fixture roundtrip" `Quick test_fixture_roundtrip;
          Alcotest.test_case "fixture positions are bounded" `Quick
            test_fixture_positions_are_bounded;
        ] );
      ( "output",
        [
          Alcotest.test_case "json compact and pretty" `Quick
            test_output_json_compact_and_pretty;
          Alcotest.test_case "mode flags" `Quick
            test_output_mode_tty_and_forced_flags;
          Alcotest.test_case "stderr modes" `Quick test_output_stderr_modes;
          Alcotest.test_case "exit codes" `Quick test_output_exit_codes;
        ] );
      ( "json view",
        [
          Alcotest.test_case "document shape" `Quick test_json_view_document;
          Alcotest.test_case "indexer frontmatter preserves raw" `Quick
            test_indexer_frontmatter_json_preserves_raw;
          Alcotest.test_case "indexer section heading ids are unique" `Quick
            test_indexer_sections_unique_heading_ids;
          Alcotest.test_case "indexer preserves whitespace-only synthetic section"
            `Quick test_indexer_sections_preserve_whitespace_only_text;
          Alcotest.test_case "synthetic section preserves leading body bytes" `Quick
            test_synthetic_section_preserves_leading_body_bytes;
          Alcotest.test_case "indexer heading id excludes block id" `Quick
            test_indexer_sections_heading_id_excludes_block_id;
          Alcotest.test_case "indexer indexes nested headings" `Quick
            test_nested_headings_are_indexed_as_sections;
          Alcotest.test_case "indexer resolves Unicode case-insensitively"
            `Quick test_indexer_resolves_unicode_case_insensitively;
            Alcotest.test_case "resolves zettel timestamp stem" `Quick
              test_indexer_resolves_zettel_timestamp_stem;
          Alcotest.test_case "display width counts cells not bytes" `Quick
            test_display_width_counts_cells_not_bytes;
          Alcotest.test_case "link resolution normalizes unicode" `Quick
            test_link_resolution_normalizes_unicode;
          Alcotest.test_case "read snapshot stable read returns ok" `Quick
            test_read_snapshot_stable_read_returns_ok;
          Alcotest.test_case "embedding truncates on UTF-8 boundary" `Quick
            test_embedding_payload_truncates_on_utf8_boundary;
          Alcotest.test_case "truncate payload rejects negative max bytes" `Quick
            test_truncate_payload_rejects_negative_max_bytes;
          Alcotest.test_case "yaml number scientific notation" `Quick
            test_json_view_yaml_number_scientific_notation;
          Alcotest.test_case "yaml number positive sign" `Quick
            test_json_view_yaml_number_positive_sign;
        ] );
      ( "search",
        [
          Alcotest.test_case "rrf duplicate rank" `Quick
            test_rrf_duplicate_rank;
          Alcotest.test_case "rrf rejects negative k" `Quick
            test_search_rrf_rejects_negative_k;
        ] );
      ( "cypher",
        [
          Alcotest.test_case "validate read only backtick identifier" `Quick
            test_cypher_validate_read_only_backtick_identifier;
          Alcotest.test_case "return columns backtick keywords" `Quick
            test_cypher_return_columns_backtick_keywords;
          Alcotest.test_case "validate read only allows create in rel type" `Quick
            test_cypher_validate_read_only_allows_create_in_rel_type;
          Alcotest.test_case "validate read only nested comment" `Quick
            test_cypher_validate_read_only_nested_comment;
        ] );
      ( "health",
        [
          Alcotest.test_case "check json" `Quick test_health_check_json;
        ] );
      ( "vault",
        [
          Alcotest.test_case "config context isolation" `Quick
            test_config_context_isolation;
          Alcotest.test_case "global workspace resolution" `Quick
            test_global_workspace_resolution;
          Alcotest.test_case "global workspace requires configured root" `Quick
            test_global_workspace_requires_configured_root;
          Alcotest.test_case "discovery falls back to global config" `Quick
            test_vault_discovery_falls_back_to_global_config;
          Alcotest.test_case "auto workspace error mentions initialization"
            `Quick test_auto_workspace_error_mentions_initialization;
          Alcotest.test_case "rejects malformed TOML" `Quick
            test_config_rejects_bad_toml;
	          Alcotest.test_case "rejects unknown and wrong type config" `Quick
	            test_config_rejects_unknown_and_wrong_type;
          Alcotest.test_case "kindless kind config" `Quick
            test_config_kindless_kind;
          Alcotest.test_case "embedding provider config" `Quick
            test_config_embedding_provider;
          Alcotest.test_case "embeddings default disabled" `Quick
            test_config_embeddings_default_disabled;
          Alcotest.test_case "embedding runtime settings" `Quick
            test_config_embedding_runtime_settings;
          Alcotest.test_case "rejects invalid embedding runtime settings"
            `Quick test_config_rejects_invalid_embedding_runtime_settings;
          Alcotest.test_case "embedding config hash" `Quick
            test_embedding_config_hash;
          Alcotest.test_case "search backlinks cap config" `Quick
            test_config_search_backlinks_cap;
          Alcotest.test_case "rejects negative max file size" `Quick
            test_config_rejects_negative_max_file_size;
          Alcotest.test_case "rejects source path traversal" `Quick
            test_config_rejects_source_path_traversal;
          Alcotest.test_case "rejects values on non-enum field" `Quick
            test_config_rejects_values_on_non_enum_field;
          Alcotest.test_case "default config is kindless starter" `Quick
            test_default_config_is_kindless_starter;
          Alcotest.test_case "rejects global field type conflict" `Quick
            test_config_rejects_global_field_type_conflict;
          Alcotest.test_case "rejects global relation shape conflict" `Quick
            test_config_rejects_global_relation_shape_conflict;
          Alcotest.test_case "rejects structural Note column field" `Quick
            test_config_rejects_structural_note_column_field;
          Alcotest.test_case "accepts universal title field" `Quick
            test_config_accepts_universal_title_field;
          Alcotest.test_case "rejects negative embedding dimensions" `Quick
            test_config_rejects_negative_embedding_dimensions;
          Alcotest.test_case "rejects zero embedding dimensions" `Quick
            test_config_rejects_zero_embedding_dimensions;
          Alcotest.test_case "rejects empty embedding model" `Quick
            test_config_rejects_empty_embedding_model;
          Alcotest.test_case "discovery and repo-root config" `Quick
            test_vault_discovery_and_repo_root_config;
          Alcotest.test_case "walker skips dotfiles" `Quick
            test_vault_walker_skips_dotfiles;
          Alcotest.test_case "walker respects gitignore" `Quick
            test_vault_walker_respects_gitignore;
          Alcotest.test_case "walker gitignore can be disabled" `Quick
            test_vault_walker_gitignore_can_be_disabled;
          Alcotest.test_case "walker fails on unreadable dir" `Quick
            test_vault_walker_fails_on_unreadable_dir;
          Alcotest.test_case "resolve within rejects parent escape" `Quick
            test_vault_resolve_within_rejects_parent_escape;
          Alcotest.test_case "walker scope" `Quick test_vault_walker_scope;
          Alcotest.test_case "workspace sources include vault and file" `Quick
            test_workspace_sources_include_vault_and_file;
        ] );
      ( "note",
        [
          Alcotest.test_case "slug" `Quick test_note_slug;
          Alcotest.test_case "parse frontmatter flag scientific notation" `Quick
            test_note_parse_frontmatter_flag_scientific_notation;
          Alcotest.test_case "parse frontmatter flag hex literal" `Quick
            test_note_parse_frontmatter_flag_hex_literal;
          Alcotest.test_case "slug policies" `Quick test_slug_policies;
          Alcotest.test_case "clean stem strips zettel timestamp" `Quick
            test_clean_stem_strips_zettel_timestamp;
          Alcotest.test_case "create default and collision" `Quick
            test_note_create_default_and_collision;
          Alcotest.test_case "frontmatter block-style lists" `Quick
            test_note_frontmatter_block_style_lists;
          Alcotest.test_case "create distinct ids same minute" `Quick
            test_note_create_distinct_ids_same_minute;
          Alcotest.test_case "create rejects frontmatter id override" `Quick
            test_note_create_rejects_frontmatter_id_override;
          Alcotest.test_case "create directory collision tries suffix" `Quick
            test_note_create_directory_collision_tries_suffix;
          Alcotest.test_case "create rejects newline in title" `Quick
            test_note_create_rejects_newline_in_title;
          Alcotest.test_case "kind folder rejects traversal" `Quick
            test_note_kind_folder_rejects_traversal;
          Alcotest.test_case "create rejects unknown kind" `Quick
            test_note_create_requires_configured_folder;
          Alcotest.test_case "kind routes folder" `Quick
            test_note_create_routes_by_kind;
          Alcotest.test_case "create uses default configured vault" `Quick
            test_note_create_uses_default_configured_vault;
          Alcotest.test_case "create validates kind fields" `Quick
            test_note_create_validates_kind_fields;
          Alcotest.test_case "template substitution" `Quick
            test_note_template_substitution;
          Alcotest.test_case "create frontmatter flags" `Quick
            test_note_create_frontmatter_flags;
          Alcotest.test_case "create json body" `Quick
            test_note_create_json_body;
          Alcotest.test_case "update and show" `Quick test_note_update_and_show;
          Alcotest.test_case "update json body and no frontmatter" `Quick
            test_note_update_json_body_and_no_frontmatter;
          Alcotest.test_case "update preserves unrelated frontmatter" `Quick
            test_note_update_preserves_unrelated_frontmatter_lines;
          Alcotest.test_case "update preserves quoted string types" `Quick
            test_note_update_preserves_quoted_string_types;
          Alcotest.test_case "update validates config fields before write" `Quick
            test_note_update_validates_config_fields_before_write;
          Alcotest.test_case "render escapes key colon" `Quick
            test_note_render_escapes_key_colon;
          Alcotest.test_case "render escapes nested key colon" `Quick
            test_note_render_escapes_nested_key_colon;
          Alcotest.test_case "body only update does not add frontmatter" `Quick
            test_note_body_only_update_does_not_add_frontmatter;
          Alcotest.test_case "lone thematic break is not frontmatter" `Quick
            test_note_show_lone_thematic_break_not_frontmatter;
          Alcotest.test_case "update refuses path outside vault" `Quick
            test_note_update_refuses_path_outside_vault;
          Alcotest.test_case "update refuses symlink escape" `Quick
            test_note_update_refuses_symlink_escape;
          Alcotest.test_case "resolve errors and missing mode" `Quick
            test_note_resolve_ambiguous_and_missing_mode;
          Alcotest.test_case "show rejects indented frontmatter" `Quick
            test_note_show_rejects_indented_frontmatter;
          Alcotest.test_case "resolve ref markdown extension" `Quick
            test_note_resolve_ref_markdown_extension;
          Alcotest.test_case "resolve ref vault-relative path" `Quick
            test_note_resolve_ref_vault_relative_path;
          Alcotest.test_case "resolve ref uses configured sources" `Quick
            test_note_resolve_ref_uses_configured_sources;
          Alcotest.test_case "resolve ref skips symlinked directories" `Quick
            test_note_resolve_ref_skips_symlinked_directories;
        ] );
    ]
