open Nema

let parse source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let expect_thematic source =
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Thematic_break; _ } ]; _ } -> ()
  | Ok doc ->
      Alcotest.failf "expected thematic break, got %d blocks" (List.length doc.Ast.blocks)
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let expect_indented_code source =
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Indented_code_block _; _ } ]; _ } -> ()
  | Ok doc ->
      Alcotest.failf "expected indented code block, got %d blocks"
        (List.length doc.Ast.blocks)
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let test_dashes_with_tabs_between () =
  (* CommonMark allows tabs between markers, not only spaces. *)
  expect_thematic "-\t-\t-\n"

let test_asterisks_with_tabs_between () = expect_thematic "*\t*\t*\n"
let test_underscores_with_tabs_between () = expect_thematic "_\t_\t_\n"

let test_mixed_space_tab_between () =
  expect_thematic "- \t- \t-\n"

let test_four_space_indent_is_code () =
  (* Four spaces of indentation make an indented code block, not a thematic break. *)
  expect_indented_code "    ---\n"

let test_four_space_indent_with_spaces_between_is_code () =
  expect_indented_code "    - - -\n"

let test_five_space_indent_is_code () = expect_indented_code "     ---\n"

let test_thematic_inside_indented_code_stays_literal () =
  (* Four-space-indented '---' is code content, not a thematic break. *)
  let doc = parse "    ---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Indented_code_block "---"; _ } ] -> ()
  | _ -> Alcotest.fail "expected indented code block containing ---"

let test_thematic_with_tab_indent_is_code () =
  (* A leading tab expands to four spaces of indentation in CommonMark, so a
     tab-indented '---' is an indented code block. *)
  expect_indented_code "\t---\n"

let test_thematic_with_two_tab_indent_is_code () =
  expect_indented_code "\t\t---\n"

let test_thematic_with_tab_then_space_indent_is_code () =
  expect_indented_code "\t ---\n"

let test_thematic_break_inside_list_with_four_space_indent_is_code () =
  (* Inside a list item, four spaces beyond the marker is a subblock code indent. *)
  let doc = parse "- item\n\n      ---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = List [ { blocks = [ { value = Indented_code_block "---"; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected indented code block inside list item"

let test_thematic_break_with_trailing_tab_between_markers () =
  (* A trailing tab after each marker should still form a thematic break. *)
  expect_thematic "-\t-\t-\t\n"

let () =
  Alcotest.run "red_parser_15"
    [
      ( "thematic_breaks",
        [
          Alcotest.test_case "dashes with tabs between" `Quick
            test_dashes_with_tabs_between;
          Alcotest.test_case "asterisks with tabs between" `Quick
            test_asterisks_with_tabs_between;
          Alcotest.test_case "underscores with tabs between" `Quick
            test_underscores_with_tabs_between;
          Alcotest.test_case "mixed space tab between" `Quick test_mixed_space_tab_between;
          Alcotest.test_case "four space indent is code" `Quick
            test_four_space_indent_is_code;
          Alcotest.test_case "four space indent with spaces between is code" `Quick
            test_four_space_indent_with_spaces_between_is_code;
          Alcotest.test_case "five space indent is code" `Quick test_five_space_indent_is_code;
          Alcotest.test_case "thematic inside indented code stays literal" `Quick
            test_thematic_inside_indented_code_stays_literal;
          Alcotest.test_case "thematic with tab indent is code" `Quick
            test_thematic_with_tab_indent_is_code;
          Alcotest.test_case "thematic with two tab indent is code" `Quick
            test_thematic_with_two_tab_indent_is_code;
          Alcotest.test_case "thematic with tab then space indent is code" `Quick
            test_thematic_with_tab_then_space_indent_is_code;
          Alcotest.test_case "thematic inside list with four space indent is code" `Quick
            test_thematic_break_inside_list_with_four_space_indent_is_code;
          Alcotest.test_case "thematic with trailing tab between markers" `Quick
            test_thematic_break_with_trailing_tab_between_markers;
        ] );
    ]
