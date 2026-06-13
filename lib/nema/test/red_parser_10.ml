open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let first_block source =
  match (parse_ok source).Ast.blocks with
  | [ block ] -> block
  | bs -> Alcotest.failf "expected one block, got %d" (List.length bs)

let paragraph_inlines source =
  match first_block source with
  | { Ast.value = Ast.Paragraph inlines; _ } -> inlines
  | _ -> Alcotest.fail "expected paragraph block"

let rec has_block_id_inline inlines =
  List.exists
    (fun (i : Ast.inline) ->
      match i.Ast.value with
      | Ast.Block_id _ -> true
      | Ast.Emphasis children | Ast.Strong children | Ast.Highlight children ->
          has_block_id_inline children
      | Ast.Markdown_link { label; _ } | Ast.Image { alt = label; _ } ->
          has_block_id_inline label
      | Ast.Wikilink { alias = Some children; _ }
      | Ast.Embed { alias = Some children; _ } ->
          has_block_id_inline children
      | Ast.Dataview_field { value; _ } -> has_block_id_inline value
      | _ -> false)
    inlines

let check_block_id label expected block =
  Alcotest.(check (option string)) label expected block.Ast.block_id

(* Caret after punctuation / non-whitespace should stay literal. *)
let test_caret_after_dot_is_literal () =
  check_block_id "after_dot: no block id" None (first_block "text.^id\n")

let test_caret_after_exclamation_is_literal () =
  check_block_id "after_exclamation: no block id" None (first_block "!^id\n")

let test_caret_after_closing_bracket_is_literal () =
  check_block_id "after_closing_bracket: no block id" None (first_block "]]^id\n")

let test_caret_after_closing_paren_is_literal () =
  check_block_id "after_closing_paren: no block id" None (first_block ")^id\n")

let test_caret_after_digit_and_dot_is_literal () =
  check_block_id "after_digit_and_dot: no block id" None (first_block "2.^id\n")

let test_caret_after_unicode_word_char_is_literal () =
  check_block_id "after_unicode_word: no block id" None (first_block "é^id\n")

let test_double_caret_is_literal () =
  check_block_id "double_caret: no block id" None (first_block "^^id\n")

(* A block id that is not the final inline of a block must stay literal. *)
let test_block_id_in_middle_of_paragraph_is_literal () =
  let inlines = paragraph_inlines "before ^id after\n" in
  Alcotest.(check bool)
    "in_middle: no Block_id inline"
    false
    (has_block_id_inline inlines)

(* Block ids must be preceded by whitespace, even after inline constructs. *)
let test_caret_after_code_span_no_space_is_literal () =
  check_block_id "after_code_span: no block id" None (first_block "`code`^id\n")

let test_caret_after_emphasis_no_space_is_literal () =
  let source = "*em*^id\n" in
  check_block_id "after_emphasis: no block id" None (first_block source);
  Alcotest.(check bool)
    "after_emphasis: no Blockid inline"
    false
    (has_block_id_inline (paragraph_inlines source))

let test_caret_after_strong_no_space_is_literal () =
  let source = "**bold**^id\n" in
  check_block_id "after_strong: no block id" None (first_block source);
  Alcotest.(check bool)
    "after_strong: no Blockid inline"
    false
    (has_block_id_inline (paragraph_inlines source))

let test_caret_after_highlight_no_space_is_literal () =
  let source = "==mark==^id\n" in
  check_block_id "after_highlight: no block id" None (first_block source);
  Alcotest.(check bool)
    "after_highlight: no Blockid inline"
    false
    (has_block_id_inline (paragraph_inlines source))

let test_caret_after_wikilink_no_space_is_literal () =
  check_block_id "after_wikilink: no block id" None (first_block "[[A]]^id\n")

let test_caret_after_markdown_link_no_space_is_literal () =
  check_block_id "after_markdown_link: no block id" None (first_block "[text](url)^id\n")

let test_caret_after_image_no_space_is_literal () =
  check_block_id "after_image: no block id" None (first_block "![alt](img.png)^id\n")

let test_caret_after_embed_no_space_is_literal () =
  check_block_id "after_embed: no block id" None (first_block "![[Note]]^id\n")

let test_caret_after_autolink_no_space_is_literal () =
  check_block_id "after_autolink: no block id" None (first_block "<https://x.com>^id\n")

let test_caret_after_html_inline_no_space_is_literal () =
  check_block_id "after_html_inline: no block id" None (first_block "<br>^id\n")

let test_caret_after_footnote_ref_no_space_is_literal () =
  check_block_id "after_footnote_ref: no block id" None (first_block "[^n]^id\n")

(* Block ids on footnote definitions should be extracted. *)
let test_footnote_definition_trailing_block_id () =
  match first_block "[^n]: text ^id\n" with
  | { Ast.value = Ast.Footnote_def { label; content; _ }; block_id; _ } ->
      Alcotest.(check string) "footnote label" "n" label;
      Alcotest.(check (option string))
        "footnote block id"
        (Some "id")
        block_id;
      Alcotest.(check bool)
        "footnote: no Blockid inline"
        false
        (has_block_id_inline content)
  | _ -> Alcotest.fail "expected footnote definition"

(* Block ids at the end of a list item (including continuations) should be
   extracted onto the item. *)
let test_list_item_continuation_trailing_block_id () =
  match first_block "- item\n  cont ^id\n" with
  | { Ast.value = Ast.List [ item ]; _ } ->
      Alcotest.(check (option string))
        "list item block id"
        (Some "id")
        item.Ast.block_id;
      Alcotest.(check bool)
        "list item: no Blockid inline"
        false
        (has_block_id_inline item.Ast.content)
  | _ -> Alcotest.fail "expected single list item"

(* Wikilink block refs need a non-empty target and a well-formed identifier. *)
let test_empty_target_wikilink_block_ref_is_literal () =
  match first_block "[[#^block]]\n" with
  | { Ast.value = Ast.Paragraph [ { Ast.value = Ast.Text "[[#^block]]"; _ } ]; _ } -> ()
  | _ -> Alcotest.fail "expected empty-target wikilink block ref to stay literal"

let test_wikilink_block_ref_with_space_is_literal () =
  match first_block "[[Note#^block id]]\n" with
  | { Ast.value = Ast.Paragraph [ { Ast.value = Ast.Text "[[Note#^block id]]"; _ } ]; _ } -> ()
  | _ -> Alcotest.fail "expected block ref with space to stay literal"

let test_wikilink_block_ref_with_caret_is_literal () =
  match first_block "[[Note#^block^extra]]\n" with
  | { Ast.value = Ast.Paragraph [ { Ast.value = Ast.Text "[[Note#^block^extra]]"; _ } ]; _ } -> ()
  | _ -> Alcotest.fail "expected block ref containing caret to stay literal"

(* Closing hashes without a preceding space are content, so the caret is not
   trailing and should stay literal. *)
let test_heading_block_id_without_space_before_closing_hashes () =
  match first_block "# Hi ^id###\n" with
  | { Ast.value = Ast.Heading { level = 1; content }; block_id = None; _ } ->
      Alcotest.(check bool)
        "heading: no Blockid inline"
        false
        (has_block_id_inline content)
  | _ -> Alcotest.fail "expected heading with literal closing hashes"

let () =
  Alcotest.run "red_parser_10"
    [
      ( "caret_after_punctuation",
        [
          Alcotest.test_case "after_dot" `Quick test_caret_after_dot_is_literal;
          Alcotest.test_case "after_exclamation" `Quick test_caret_after_exclamation_is_literal;
          Alcotest.test_case "after_closing_bracket" `Quick test_caret_after_closing_bracket_is_literal;
          Alcotest.test_case "after_closing_paren" `Quick test_caret_after_closing_paren_is_literal;
          Alcotest.test_case "after_digit_and_dot" `Quick test_caret_after_digit_and_dot_is_literal;
          Alcotest.test_case "after_unicode_word" `Quick test_caret_after_unicode_word_char_is_literal;
          Alcotest.test_case "double_caret" `Quick test_double_caret_is_literal;
        ] );
      ( "caret_position",
        [
          Alcotest.test_case "in_middle" `Quick test_block_id_in_middle_of_paragraph_is_literal;
        ] );
      ( "caret_after_inline",
        [
          Alcotest.test_case "after_code_span" `Quick test_caret_after_code_span_no_space_is_literal;
          Alcotest.test_case "after_emphasis" `Quick test_caret_after_emphasis_no_space_is_literal;
          Alcotest.test_case "after_strong" `Quick test_caret_after_strong_no_space_is_literal;
          Alcotest.test_case "after_highlight" `Quick test_caret_after_highlight_no_space_is_literal;
          Alcotest.test_case "after_wikilink" `Quick test_caret_after_wikilink_no_space_is_literal;
          Alcotest.test_case "after_markdown_link" `Quick test_caret_after_markdown_link_no_space_is_literal;
          Alcotest.test_case "after_image" `Quick test_caret_after_image_no_space_is_literal;
          Alcotest.test_case "after_embed" `Quick test_caret_after_embed_no_space_is_literal;
          Alcotest.test_case "after_autolink" `Quick test_caret_after_autolink_no_space_is_literal;
          Alcotest.test_case "after_html_inline" `Quick test_caret_after_html_inline_no_space_is_literal;
          Alcotest.test_case "after_footnote_ref" `Quick test_caret_after_footnote_ref_no_space_is_literal;
        ] );
      ( "block_ids_in_containers",
        [
          Alcotest.test_case "footnote_definition" `Quick test_footnote_definition_trailing_block_id;
          Alcotest.test_case "list_item_continuation" `Quick test_list_item_continuation_trailing_block_id;
        ] );
      ( "wikilink_block_refs",
        [
          Alcotest.test_case "empty_target" `Quick test_empty_target_wikilink_block_ref_is_literal;
          Alcotest.test_case "space_in_id" `Quick test_wikilink_block_ref_with_space_is_literal;
          Alcotest.test_case "caret_in_id" `Quick test_wikilink_block_ref_with_caret_is_literal;
        ] );
      ( "heading_closing_hashes",
        [
          Alcotest.test_case "no_space_before_hashes" `Quick test_heading_block_id_without_space_before_closing_hashes;
        ] );
    ]
