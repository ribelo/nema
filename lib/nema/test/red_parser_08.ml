open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

(* --------------------------------------------------------------------------
   Footnote references
   -------------------------------------------------------------------------- *)

let test_ref_label_is_normalized () =
  (* Footnote reference labels should be normalized like link labels:
     case-insensitive and with whitespace collapsed. *)
  let doc = parse_ok "[^A  B] [^a b]\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph [ { value = Footnote_ref "A B"; _ }; { value = Text " "; _ }; { value = Footnote_ref "A B"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected normalized footnote reference labels"

let test_ref_after_unescaped_opening_bracket_stays_literal () =
  (* A single [ followed by a space and ^ should stay literal text. *)
  let doc = parse_ok "[ ^n]\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[ ^n]"; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected space between [ and ^ to prevent footnote ref"

let test_ref_with_bracket_in_label_roundtrips_through_def () =
  (* The same label syntax should work for both reference and definition. *)
  let doc = parse_ok "[^a\\]b]: text [^a\\]b]\n" in
  let has_def =
    List.exists
      (fun (b : Ast.block) ->
        match b.Ast.value with Ast.Footnote_def { label = "a]b"; _ } -> true | _ -> false)
      doc.blocks
  in
  let has_ref =
    List.exists
      (fun (b : Ast.block) ->
        match b.Ast.value with
        | Ast.Paragraph inlines ->
            List.exists
              (fun (i : Ast.inline) ->
                match i.Ast.value with Ast.Footnote_ref "a]b" -> true | _ -> false)
              inlines
        | _ -> false)
      doc.blocks
  in
  Alcotest.(check bool) "definition with bracket label" true has_def;
  Alcotest.(check bool) "reference with bracket label" true has_ref

(* --------------------------------------------------------------------------
   Footnote definitions
   -------------------------------------------------------------------------- *)

let test_def_with_escaped_closing_bracket () =
  (* A footnote definition label may contain an escaped ']', matching the
     reference syntax. *)
  let doc = parse_ok "[^a\\]]: text\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { label = "a]"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected footnote definition with escaped closing bracket in label"

let test_def_inside_list_item () =
  (* A footnote definition line as the content of a list item should be
     recognized as a Footnote_def block, not inlined as a reference. *)
  let doc = parse_ok "- [^n]: text\n" in
  match doc.blocks with
  | [ { Ast.value = List [ { content = []; blocks = [ { value = Footnote_def { label = "n"; _ }; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected footnote definition inside list item"

let test_def_inside_list_item_with_preceding_content () =
  (* A footnote definition line continuing a list item should become a block
     inside the item, not lazy paragraph text. *)
  let doc = parse_ok "- item\n  [^n]: text\n" in
  match doc.blocks with
  | [ { Ast.value = List [ { content = [ { value = Text "item"; _ } ]; blocks = [ { value = Footnote_def { label = "n"; _ }; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected footnote definition as continuation block inside list item"

let test_def_empty_content_is_paragraph () =
  (* [^n]: with no content is not a valid footnote definition. *)
  let doc = parse_ok "[^n]:\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph _; _ } ] -> ()
  | _ -> Alcotest.fail "expected empty footnote definition to be a paragraph"

let test_def_whitespace_only_content_is_paragraph () =
  (* [^n]:    \n has only whitespace content and should not become a def. *)
  let doc = parse_ok "[^n]:   \n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph _; _ } ] -> ()
  | _ -> Alcotest.fail "expected whitespace-only footnote definition to be a paragraph"

let test_def_empty_first_line_continuation_is_paragraph () =
  (* A definition whose first line ends right after the colon and whose content
     only appears on a later indented line is not a valid footnote definition. *)
  let doc = parse_ok "[^n]:\n    second\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph _; _ } ] -> ()
  | _ -> Alcotest.fail "expected footnote definition with empty first line to be a paragraph"

let test_def_trailing_block_id_extracted () =
  (* A trailing block ID on a footnote definition belongs to the block. *)
  let doc = parse_ok "[^n]: text ^fn-id\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content; _ }; block_id = Some "fn-id"; _ } ] -> (
      match content with
      | [ { Ast.value = Text "text"; _ } ] -> ()
      | _ -> Alcotest.fail "expected content without trailing block id")
  | _ -> Alcotest.fail "expected footnote definition block id to be extracted"

let test_def_emphasis_content_trailing_block_id_extracted () =
  (* Trailing block IDs should be extracted even when the content contains
     other inline formatting. *)
  let doc = parse_ok "[^n]: *text* ^fn-id\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content = [ { value = Emphasis [ { value = Text "text"; _ } ]; _ } ]; _ }; block_id = Some "fn-id"; _ } ] -> ()
  | _ -> Alcotest.fail "expected footnote definition with emphasis content and extracted block id"

let test_def_blank_line_then_indented_continuation () =
  (* A blank line followed by an indented line should continue the footnote
     definition, not start a separate code block. *)
  let doc = parse_ok "[^n]: first\n\n    second\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content; _ }; _ } ] -> (
      match content with
      | [ { Ast.value = Text "first"; _ }; { Ast.value = Soft_break; _ }; { Ast.value = Text "second"; _ } ] -> ()
      | _ -> Alcotest.fail "expected blank-line continuation to remain in footnote")
  | _ -> Alcotest.fail "expected footnote definition to span blank line with indented continuation"

let test_def_lazy_continuation_three_spaces () =
  (* A line indented three spaces after a footnote definition should be a lazy
     continuation of the definition paragraph. *)
  let doc = parse_ok "[^n]: first\n   second\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content; _ }; _ } ] -> (
      match content with
      | [ { Ast.value = Text "first"; _ }; { Ast.value = Soft_break; _ }; { Ast.value = Text "second"; _ } ] -> ()
      | _ -> Alcotest.fail "expected lazy continuation to remain in footnote")
  | _ -> Alcotest.fail "expected three-space continuation to continue footnote definition"

let test_def_lazy_continuation_inside_block_quote () =
  (* Lazy continuation lines inside a block quote should continue a footnote
     definition rather than starting a new paragraph. *)
  let doc = parse_ok "> [^n]: first\n> second\n" in
  match doc.blocks with
  | [ { Ast.value = Block_quote [ { value = Footnote_def { content; _ }; _ } ]; _ } ] -> (
      match content with
      | [ { Ast.value = Text "first"; _ }; { Ast.value = Soft_break; _ }; { Ast.value = Text "second"; _ } ] -> ()
      | _ -> Alcotest.fail "expected lazy continuation inside block quote")
  | _ -> Alcotest.fail "expected single footnote definition inside block quote"

let test_def_tab_indented_continuation () =
  (* A tab-indented line should continue a footnote definition just like a
     four-space indent does. *)
  let doc = parse_ok "[^n]: first\n\tsecond\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content; _ }; _ } ] -> (
      match content with
      | [ { Ast.value = Text "first"; _ }; { Ast.value = Soft_break; _ }; { Ast.value = Text "second"; _ } ] -> ()
      | _ -> Alcotest.fail "expected tab-indented continuation to remain in footnote")
  | _ -> Alcotest.fail "expected tab-indented line to continue footnote definition"

let test_def_preserves_leading_whitespace_in_content () =
  (* Significant leading whitespace after the colon should be preserved in the
     inline content. *)
  let doc = parse_ok "[^n]:   pre text\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content; _ }; _ } ] -> (
      match content with
      | [ { Ast.value = Text "  pre text"; _ } ] -> ()
      | _ -> Alcotest.fail "expected leading spaces in footnote content to be preserved")
  | _ -> Alcotest.fail "expected footnote definition"

let test_def_with_multiple_paragraphs_via_blank_line () =
  (* A footnote definition may contain multiple paragraphs separated by a blank
     line when the second paragraph is indented. *)
  let doc = parse_ok "[^n]: first para\n\n    second para\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content; _ }; _ } ] -> (
      let texts =
        List.filter_map
          (fun (i : Ast.inline) ->
            match i.Ast.value with Ast.Text t -> Some t | _ -> None)
          content
      in
      Alcotest.(check (list string)) "footnote paragraphs" [ "first para"; "second para" ] texts)
  | _ -> Alcotest.fail "expected footnote definition with two paragraphs"

let test_def_duplicate_labels_deduplicated () =
  (* When two footnote definitions share a label, only the last one should be
     kept as a definition. *)
  let doc = parse_ok "[^n]: one\n[^n]: two\n" in
  match doc.blocks with
  | [ { Ast.value = Footnote_def { content = [ { value = Text "two"; _ } ]; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected duplicate footnote definitions to be deduplicated to the last"

(* --------------------------------------------------------------------------
   Interaction between references and definitions
   -------------------------------------------------------------------------- *)

let test_def_label_matches_ref_after_normalization () =
  (* A reference [^A B] should match a definition [^a  b]: when labels are
     normalized. *)
  let doc = parse_ok "[^a  b]: text\n\n[^A B]\n" in
  let has_def =
    List.exists
      (fun (b : Ast.block) ->
        match b.Ast.value with Ast.Footnote_def { label = "a  b"; _ } -> true | _ -> false)
      doc.blocks
  in
  let has_ref =
    List.exists
      (fun (b : Ast.block) ->
        match b.Ast.value with
        | Ast.Paragraph inlines ->
            List.exists
              (fun (i : Ast.inline) ->
                match i.Ast.value with Ast.Footnote_ref "a b" -> true | _ -> false)
              inlines
        | _ -> false)
      doc.blocks
  in
  Alcotest.(check bool) "definition preserved" true has_def;
  Alcotest.(check bool) "reference normalized" true has_ref

let test_def_reference_style_link_does_not_steal_footnote_syntax () =
  (* In CommonMark [^n]: /url is a link reference definition with label "^n".
     Nema currently treats it as a footnote definition; this tests that edge. *)
  let doc = parse_ok "[^n]: /url\n" in
  match doc.blocks with
  | [] -> ()
  | [ { Ast.value = Paragraph []; _ } ] -> ()
  | _ -> Alcotest.fail "expected link reference definition, not footnote definition"

let () =
  Alcotest.run "red_parser_08"
    [
      ( "footnote_refs",
        [
          Alcotest.test_case "label is normalized" `Quick test_ref_label_is_normalized;
          Alcotest.test_case "space after open bracket stays literal" `Quick test_ref_after_unescaped_opening_bracket_stays_literal;
          Alcotest.test_case "bracket label works for def and ref" `Quick test_ref_with_bracket_in_label_roundtrips_through_def;
        ] );
      ( "footnote_defs",
        [
          Alcotest.test_case "escaped closing bracket in label" `Quick test_def_with_escaped_closing_bracket;
          Alcotest.test_case "inside list item" `Quick test_def_inside_list_item;
          Alcotest.test_case "inside list item with preceding content" `Quick test_def_inside_list_item_with_preceding_content;
          Alcotest.test_case "empty content is paragraph" `Quick test_def_empty_content_is_paragraph;
          Alcotest.test_case "whitespace-only content is paragraph" `Quick test_def_whitespace_only_content_is_paragraph;
          Alcotest.test_case "empty first line is paragraph" `Quick test_def_empty_first_line_continuation_is_paragraph;
          Alcotest.test_case "trailing block id extracted" `Quick test_def_trailing_block_id_extracted;
          Alcotest.test_case "emphasis content trailing block id extracted" `Quick test_def_emphasis_content_trailing_block_id_extracted;
          Alcotest.test_case "blank line then indented continuation" `Quick test_def_blank_line_then_indented_continuation;
          Alcotest.test_case "lazy three-space continuation" `Quick test_def_lazy_continuation_three_spaces;
          Alcotest.test_case "lazy continuation inside block quote" `Quick test_def_lazy_continuation_inside_block_quote;
          Alcotest.test_case "tab-indented continuation" `Quick test_def_tab_indented_continuation;
          Alcotest.test_case "preserves leading whitespace" `Quick test_def_preserves_leading_whitespace_in_content;
          Alcotest.test_case "multiple paragraphs via blank line" `Quick test_def_with_multiple_paragraphs_via_blank_line;
          Alcotest.test_case "duplicate labels deduplicated" `Quick test_def_duplicate_labels_deduplicated;
        ] );
      ( "footnote_interaction",
        [
          Alcotest.test_case "label matches ref after normalization" `Quick test_def_label_matches_ref_after_normalization;
          Alcotest.test_case "reference-style link does not steal syntax" `Quick test_def_reference_style_link_does_not_steal_footnote_syntax;
        ] );
    ]
