open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let is_heading = function
  | { Ast.value = Heading _; _ } -> true
  | _ -> false

let heading_text content =
  List.fold_left
    (fun acc (i : Ast.inline) ->
      match i.Ast.value with
      | Text t -> acc ^ t
      | Soft_break -> acc ^ "\n"
      | Hard_break -> acc ^ "\n"
      | _ -> acc)
    ""
    content

(* ATX headings ------------------------------------------------------------- *)

let test_atx_leading_tab_is_indented_code () =
  (* A leading tab counts as four spaces of indentation, so the line is an
     indented code block, not an ATX heading. *)
  let doc = parse_ok "\t# foo\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Indented_code_block "# foo"; _ } ] -> ()
  | [ { value = Heading _; _ } ] ->
      Alcotest.fail "tab-indented line must not be parsed as an ATX heading"
  | _ -> Alcotest.fail "expected an indented code block"

let test_atx_three_spaces_tab_is_indented_code () =
  (* Three spaces plus a tab exceeds 3 spaces of indentation. *)
  let doc = parse_ok "   \t# foo\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Indented_code_block "# foo"; _ } ] -> ()
  | [ { value = Heading _; _ } ] ->
      Alcotest.fail "3-spaces+tab indentation must not be parsed as an ATX heading"
  | _ -> Alcotest.fail "expected an indented code block"

(* Setext headings ---------------------------------------------------------- *)

let test_setext_content_leading_tab_invalid () =
  let doc = parse_ok "\tFoo\n---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "tab-indented content must not form a setext heading"
  | _ -> ()

let test_setext_underline_leading_tab_invalid () =
  let doc = parse_ok "Foo\n\t---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "tab-indented underline must not form a setext heading"
  | _ -> ()

let test_setext_content_four_spaces_invalid () =
  let doc = parse_ok "    Foo\n---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "4-space indented content must not form a setext heading"
  | _ -> ()

let test_setext_underline_four_spaces_invalid () =
  let doc = parse_ok "Foo\n    ---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "4-space indented underline must not form a setext heading"
  | _ -> ()

let test_setext_underline_internal_space_invalid () =
  (* A setext underline cannot contain internal spaces. *)
  let doc = parse_ok "Foo\n= =\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "'=' '=' is not a valid setext underline"
  | _ -> ()

let test_setext_underline_internal_dash_space_invalid () =
  (* Internal spaces make the underline invalid as setext; the line is a
     thematic break instead. *)
  let doc = parse_ok "Foo\n--- -\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "'--- -' is not a valid setext underline"
  | _ -> ()

let test_setext_dash_pair_is_list_not_heading () =
  (* "- -" is a list item containing "-", not a setext h2 underline. *)
  let doc = parse_ok "Foo\n- -\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph _; _ }; { value = List _; _ } ] -> ()
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "'- -' must be parsed as a list item, not a setext heading"
  | _ -> Alcotest.fail "expected paragraph followed by a list"

let test_setext_triple_dash_separated_is_thematic_break () =
  (* "- - -" is a thematic break; internal spaces disqualify it as setext. *)
  let doc = parse_ok "Foo\n- - -\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph _; _ }; { value = Thematic_break; _ } ] -> ()
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "'- - -' must be a thematic break, not a setext heading"
  | _ -> Alcotest.fail "expected paragraph followed by a thematic break"

let test_setext_single_dash_is_empty_list_not_heading () =
  (* A lone "-" line is an empty list item, not a setext h2 underline. *)
  let doc = parse_ok "Foo\n-\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph _; _ }; { value = List _; _ } ] -> ()
  | [ { Ast.value = Heading _; _ } ] ->
      Alcotest.fail "lone '-' must be an empty list item, not a setext heading"
  | _ -> Alcotest.fail "expected paragraph followed by an empty list item"

let test_setext_leading_spaces_stripped_from_content () =
  (* The raw setext heading content must have initial spaces removed. *)
  let doc = parse_ok "  Foo\n---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading { level = 2; content }; _ } ]
    when heading_text content = "Foo" ->
      ()
  | _ -> Alcotest.fail "leading spaces must be stripped from setext content"

let test_setext_trailing_spaces_stripped_from_content () =
  (* The raw setext heading content must have final spaces removed. *)
  let doc = parse_ok "Foo   \n---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading { level = 2; content }; _ } ]
    when heading_text content = "Foo" ->
      ()
  | _ -> Alcotest.fail "trailing spaces must be stripped from setext content"

let test_setext_trailing_tab_stripped_from_content () =
  let doc = parse_ok "Foo\t\n---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading { level = 2; content }; _ } ]
    when heading_text content = "Foo" ->
      ()
  | _ -> Alcotest.fail "trailing tab must be stripped from setext content"

let test_setext_multi_line_leading_spaces_stripped () =
  let doc = parse_ok "  Foo\n  bar\n---\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Heading { level = 2; content }; _ } ] ->
      Alcotest.(check string) "multi-line content"
        "Foo\nbar"
        (heading_text content)
  | _ -> Alcotest.fail "initial spaces must be stripped from multi-line content"

let () =
  Alcotest.run "red_parser_11"
    [
      ( "atx",
        [
          Alcotest.test_case "leading tab is indented code" `Quick
            test_atx_leading_tab_is_indented_code;
          Alcotest.test_case "three spaces + tab is indented code" `Quick
            test_atx_three_spaces_tab_is_indented_code;
        ] );
      ( "setext",
        [
          Alcotest.test_case "content leading tab invalid" `Quick
            test_setext_content_leading_tab_invalid;
          Alcotest.test_case "underline leading tab invalid" `Quick
            test_setext_underline_leading_tab_invalid;
          Alcotest.test_case "content four spaces invalid" `Quick
            test_setext_content_four_spaces_invalid;
          Alcotest.test_case "underline four spaces invalid" `Quick
            test_setext_underline_four_spaces_invalid;
          Alcotest.test_case "underline internal space invalid" `Quick
            test_setext_underline_internal_space_invalid;
          Alcotest.test_case "underline internal dash space invalid" `Quick
            test_setext_underline_internal_dash_space_invalid;
          Alcotest.test_case "dash pair is list" `Quick
            test_setext_dash_pair_is_list_not_heading;
          Alcotest.test_case "triple dash separated is thematic" `Quick
            test_setext_triple_dash_separated_is_thematic_break;
          Alcotest.test_case "single dash is empty list" `Quick
            test_setext_single_dash_is_empty_list_not_heading;
          Alcotest.test_case "leading spaces stripped" `Quick
            test_setext_leading_spaces_stripped_from_content;
          Alcotest.test_case "trailing spaces stripped" `Quick
            test_setext_trailing_spaces_stripped_from_content;
          Alcotest.test_case "trailing tab stripped" `Quick
            test_setext_trailing_tab_stripped_from_content;
          Alcotest.test_case "multi-line leading spaces stripped" `Quick
            test_setext_multi_line_leading_spaces_stripped;
        ] );
    ]
