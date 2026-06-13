open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let expect_text source =
  match parse_ok source with
  | { Ast.blocks = [ { value = Paragraph [ { value = Text text; _ } ]; _ } ]; _ } -> text
  | _ -> Alcotest.failf "expected single text paragraph for %S" source

let single_paragraph source =
  match parse_ok source with
  | { Ast.blocks = [ { value = Paragraph inlines; _ } ]; _ } -> inlines
  | _ -> Alcotest.failf "expected single paragraph for %S" source

let inline_text (i : Ast.inline) =
  match i.Ast.value with
  | Ast.Text t -> t
  | _ -> Alcotest.fail "expected Text inline"

let with_link source f =
  match single_paragraph source with
  | [ { Ast.value = Markdown_link { label; destination; title }; _ } ] ->
      f label destination title
  | inlines ->
      Alcotest.failf "expected single markdown link in %S, got %d inlines"
        source (List.length inlines)

let with_image source f =
  match single_paragraph source with
  | [ { Ast.value = Image { alt; destination; title }; _ } ] ->
      f alt destination title
  | inlines ->
      Alcotest.failf "expected single image in %S, got %d inlines"
        source (List.length inlines)

(* Inline links: backslash escapes in destinations are not unescaped. *)
let test_inline_link_escaped_paren_destination () =
  with_link "[text](foo\\(and\\)bar)\n" (fun _ destination _ ->
      Alcotest.(check string) "escaped paren destination"
        "foo(and)bar" destination)

let test_inline_link_escaped_slash_destination () =
  with_link "[x](\\/url)\n" (fun _ destination _ ->
      Alcotest.(check string) "escaped slash destination" "/url" destination)

let test_inline_link_escaped_space_destination () =
  with_link "[x](foo\\ bar)\n" (fun _ destination _ ->
      Alcotest.(check string) "escaped space destination" "foo bar" destination)

(* Inline link labels: backslash escapes inside the label are not handled. *)
let test_inline_link_escaped_brackets_label () =
  with_link "[te\\[xt\\]](url)\n" (fun label _ _ ->
      Alcotest.(check (list string)) "escaped brackets label"
        ["te[x]"] (List.map inline_text label))

(* Inline links with only a title and no destination should stay literal. *)
let test_inline_link_title_only_falls_back () =
  let text = expect_text "[text](\"title\")\n" in
  Alcotest.(check string) "title-only stays literal"
    "[text](\"title\")" text

(* Code spans containing a closing bracket inside a link label. *)
let test_inline_link_label_code_span_with_bracket () =
  with_link "[`a]b`](url)\n" (fun label _ _ ->
      match label with
      | [ { Ast.value = Code_span "a]b"; _ } ] -> ()
      | _ -> Alcotest.fail "expected code span containing ] in link label")

(* Images with code spans containing a closing bracket in alt text. *)
let test_image_alt_code_span_with_bracket () =
  with_image "![`a]b`](url)\n" (fun alt _ _ ->
      match alt with
      | [ { Ast.value = Code_span "a]b"; _ } ] -> ()
      | _ -> Alcotest.fail "expected code span containing ] in image alt")

(* Newlines inside angle-bracket destinations should be allowed. *)
let test_inline_link_newline_in_angle_destination () =
  let text = expect_text "[text](</a\nb>)\n" in
  Alcotest.(check string) "newline in angle dest stays literal"
    "[text](</a\nb>)" text

(* Newlines inside link labels make the construct literal. *)
let test_inline_link_newline_in_label_literal () =
  let text = expect_text "[text\n](url)\n" in
  Alcotest.(check string) "newline in label literal" "[text\n](url)" text

(* A link label containing another link must stay literal (CommonMark). *)
let test_link_label_with_nested_link_stays_literal () =
  let text = expect_text "[[a](b)](url)\n" in
  Alcotest.(check string) "nested link label stays literal"
    "[[a](b)](url)" text

(* Shortcut reference links: [text] alone should resolve. *)
let test_reference_shortcut_resolves () =
  let doc = parse_ok "[text]\n\n[text]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected shortcut reference link"

(* Empty-label reference links. *)
let test_reference_empty_label_resolves () =
  let doc = parse_ok "[]\n\n[]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected empty reference label to resolve"

(* Reference labels are matched case-insensitively. *)
let test_reference_case_insensitive () =
  let doc = parse_ok "[FOO]\n\n[foo]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected case-insensitive reference matching"

(* Reference labels have internal whitespace collapsed. *)
let test_reference_whitespace_collapsed () =
  let doc = parse_ok "[a  b]\n\n[a b]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected whitespace collapse in reference labels"

(* Reference labels should be Unicode-normalized before matching. *)
let test_reference_unicode_normalized () =
  let doc = parse_ok "[Café]\n\n[cafe\xCC\x81]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected unicode-normalized reference matching"

(* Escaped brackets in the reference label must participate in normalization. *)
let test_reference_escaped_bracket_label () =
  let doc = parse_ok "[a\\[b\\]]\n\n[a[b]]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected escaped bracket label to match"

(* Reference matching should treat a code span label as plain text. *)
let test_reference_code_span_label_matches_plain () =
  let doc = parse_ok "[`code`]\n\n[code]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected code-span reference label to match plain label"

(* Shortcut reference links can have trailing block IDs extracted. *)
let test_reference_link_block_id_extracted () =
  let doc = parse_ok "[text] ^ref-id\n\n[text]: /url\n" in
  match doc.Ast.blocks with
  | [ { Ast.block_id = Some "ref-id";
        value = Paragraph [ { value = Markdown_link _; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected block id extracted from reference link paragraph"

(* Image shortcut references: ![alt] should resolve. *)
let test_image_shortcut_reference () =
  let doc = parse_ok "![alt]\n\n[alt]: /img.png\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Image { destination = "/img.png"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected shortcut image reference"

(* Image collapsed references: ![alt][] should resolve. *)
let test_image_collapsed_reference () =
  let doc = parse_ok "![alt][]\n\n[alt]: /img.png\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph [ { value = Image { destination = "/img.png"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected collapsed image reference"

(* Reference shortcut inside emphasis must still resolve. *)
let test_reference_shortcut_inside_emphasis () =
  let doc = parse_ok "*[ref]*\n\n[ref]: /url\n" in
  match doc.Ast.blocks with
  | [ { value = Paragraph
          [ { value = Emphasis [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected shortcut reference link inside emphasis"

(* Reference definitions with a title but no destination are rejected. *)
let test_reference_definition_title_only_rejected () =
  let doc = parse_ok "[x]: \"title\"\n\n[x]\n" in
  Alcotest.(check int) "no references collected" 0 (List.length doc.Ast.references);
  let text = expect_text "[x]\n" in
  Alcotest.(check string) "link stays literal" "[x]" text

(* A link label that overlaps Dataview inline-field syntax. *)
let test_link_label_dataview_overlap () =
  with_link "[key:: value](url)\n" (fun label _ _ ->
      Alcotest.(check int) "label inlines" 3 (List.length label))

let () =
  Alcotest.run "red_parser_04"
    [
      ("inline_link_escapes",
       [
         Alcotest.test_case "escaped paren destination" `Quick test_inline_link_escaped_paren_destination;
         Alcotest.test_case "escaped slash destination" `Quick test_inline_link_escaped_slash_destination;
         Alcotest.test_case "escaped space destination" `Quick test_inline_link_escaped_space_destination;
         Alcotest.test_case "escaped brackets label" `Quick test_inline_link_escaped_brackets_label;
       ]);
      ("inline_link_fallbacks",
       [
         Alcotest.test_case "title-only fallback" `Quick test_inline_link_title_only_falls_back;
         Alcotest.test_case "newline in angle dest" `Quick test_inline_link_newline_in_angle_destination;
         Alcotest.test_case "newline in label" `Quick test_inline_link_newline_in_label_literal;
         Alcotest.test_case "nested link in label" `Quick test_link_label_with_nested_link_stays_literal;
       ]);
      ("inline_link_labels",
       [
         Alcotest.test_case "code span with bracket" `Quick test_inline_link_label_code_span_with_bracket;
         Alcotest.test_case "image alt code span with bracket" `Quick test_image_alt_code_span_with_bracket;
         Alcotest.test_case "dataview overlap" `Quick test_link_label_dataview_overlap;
       ]);
      ("reference_shortcut_and_collapsed",
       [
         Alcotest.test_case "shortcut resolves" `Quick test_reference_shortcut_resolves;
         Alcotest.test_case "empty label resolves" `Quick test_reference_empty_label_resolves;
         Alcotest.test_case "case insensitive" `Quick test_reference_case_insensitive;
         Alcotest.test_case "whitespace collapsed" `Quick test_reference_whitespace_collapsed;
         Alcotest.test_case "unicode normalized" `Quick test_reference_unicode_normalized;
         Alcotest.test_case "escaped bracket label" `Quick test_reference_escaped_bracket_label;
         Alcotest.test_case "code span label matches plain" `Quick test_reference_code_span_label_matches_plain;
         Alcotest.test_case "block id on shortcut" `Quick test_reference_link_block_id_extracted;
         Alcotest.test_case "image shortcut" `Quick test_image_shortcut_reference;
         Alcotest.test_case "image collapsed" `Quick test_image_collapsed_reference;
         Alcotest.test_case "shortcut inside emphasis" `Quick test_reference_shortcut_inside_emphasis;
       ]);
      ("reference_definitions",
       [
         Alcotest.test_case "title-only rejected" `Quick test_reference_definition_title_only_rejected;
       ]);
    ]
