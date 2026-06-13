open Nema
module R = Nema.Rich_ast

let parse source =
  match Parser.Rich.parse source with
  | Ok doc -> doc
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let test_frontmatter_offsets_body_parse () =
  let source = "---\ntitle: Rich\n---\n# Heading\n" in
  let doc = parse source in
  Alcotest.(check int) "body start" 20 doc.R.body_start;
  match doc.blocks with
  | [ { R.value = Heading { level; content = [ { value = Text "Heading"; _ } ] }; span; _ } ] ->
      Alcotest.(check int) "heading starts after frontmatter" 20
        (Position.start_offset span);
      Alcotest.(check int) "heading level" 1 level
  | _ -> Alcotest.fail "expected rich heading after frontmatter"

let test_reference_link_resolves_definition () =
  let doc = parse "[label][ref]\n\n[ref]: https://example.com \"Title\"\n" in
  match doc.blocks with
  | [
   {
     R.value =
       Paragraph
         [
           {
             value =
               Link
                 {
                   label = [ { value = Text "label"; _ } ];
                   destination = Some "https://example.com";
                   title = Some "Title";
                   reference_label = Some "ref";
                 };
             _;
           };
         ];
     _;
   };
   { value = Link_reference_definition { label = Some "ref"; destination = Some "https://example.com"; title = Some "Title" }; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected resolved reference link and preserved definition"

let test_cmarkit_extensions_are_rich_nodes () =
  let doc =
    parse
      (String.concat "\n"
         [
           "- [x] done";
           "";
           "| A | B |";
           "|---|---|";
           "| 1 | 2 |";
           "";
           "~~~math";
           "x";
           "~~~";
           "";
         ])
  in
  let has_task =
    List.exists
      (function
        | { R.value = List { items = [ { task = Some Checked; _ } ]; _ }; _ } -> true
        | _ -> false)
      doc.blocks
  in
  let has_table =
    List.exists
      (function { R.value = Table _; _ } -> true | _ -> false)
      doc.blocks
  in
  let has_math =
    List.exists
      (function
        | { R.value = Math_block { contents = "x"; _ }; _ } -> true
        | _ -> false)
      doc.blocks
  in
  Alcotest.(check bool) "task" true has_task;
  Alcotest.(check bool) "table" true has_table;
  Alcotest.(check bool) "math" true has_math

let test_obsidian_inline_extensions_in_text_nodes () =
  let doc = parse "See [[Target#Heading|Alias]] #tag ==mark==\n" in
  match doc.blocks with
  | [
   {
     R.value =
       Paragraph
         [
           { value = Text "See "; _ };
           {
             value =
               Wikilink
                 {
                   target = "Target";
                   heading = Some "Heading";
                   alias = Some [ { value = Text "Alias"; _ } ];
                   _;
                 };
             _;
           };
           { value = Text " "; _ };
           { value = Tag "tag"; _ };
           { value = Text " "; _ };
           { value = Highlight [ { value = Text "mark"; _ } ]; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected Obsidian inline extensions in rich paragraph"

let test_obsidian_wikilink_uses_raw_source_escapes () =
  let doc = parse "[[A\\|B]] [[A\\#B]] [[A#B\\|C]]\n" in
  match doc.blocks with
  | [
   {
     R.value =
       Paragraph
         [
           { value = Wikilink { target = "A|B"; alias = None; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A#B"; heading = None; _ }; _ };
           { value = Text " "; _ };
           { value = Wikilink { target = "A"; heading = Some "B|C"; _ }; _ };
         ];
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected escaped delimiters to stay inside wikilink fields"

let test_obsidian_extensions_do_not_enter_code_spans () =
  let tick = String.make 1 (Char.chr 96) in
  let doc = parse (tick ^ "[[Not a link]] #tag ==mark==" ^ tick ^ "\n") in
  match doc.blocks with
  | [ { R.value = Paragraph [ { value = Code_span "[[Not a link]] #tag ==mark=="; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected code span to stay opaque"

let test_obsidian_block_id_and_callout () =
  let doc = parse "Paragraph ^p\n\n> [!warning] Careful\n> Body [[Note]]\n" in
  match doc.blocks with
  | [
   { R.value = Paragraph [ { value = Text "Paragraph"; _ } ]; block_id = Some "p"; _ };
   {
     value =
       Callout
         {
           kind = "warning";
           title = [ { value = Text "Careful"; _ } ];
           contents =
             [
               {
                 value =
                   Paragraph
                     [
                       { value = Text "Body "; _ };
                       { value = Wikilink { target = "Note"; _ }; _ };
                     ];
                 _;
               };
             ];
         };
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected block id annotation and callout"

let () =
  Alcotest.run "parser_rich"
    [
      ( "commonmark_core",
        [
          Alcotest.test_case "frontmatter offsets body parse" `Quick
            test_frontmatter_offsets_body_parse;
          Alcotest.test_case "reference link resolves definition" `Quick
            test_reference_link_resolves_definition;
          Alcotest.test_case "cmarkit extensions are rich nodes" `Quick
            test_cmarkit_extensions_are_rich_nodes;
          Alcotest.test_case "obsidian inline extensions in text nodes" `Quick
            test_obsidian_inline_extensions_in_text_nodes;
          Alcotest.test_case "obsidian wikilink uses raw source escapes" `Quick
            test_obsidian_wikilink_uses_raw_source_escapes;
          Alcotest.test_case "obsidian extensions do not enter code spans" `Quick
            test_obsidian_extensions_do_not_enter_code_spans;
          Alcotest.test_case "obsidian block id and callout" `Quick
            test_obsidian_block_id_and_callout;
        ] );
    ]
