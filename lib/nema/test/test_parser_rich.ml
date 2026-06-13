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
        ] );
    ]
