open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let rec ast_to_string inline =
  let fmt children = String.concat "; " (List.map ast_to_string children) in
  match (inline : Ast.inline).Ast.value with
  | Text t -> "Text(" ^ t ^ ")"
  | Emphasis children -> "Emphasis[" ^ fmt children ^ "]"
  | Strong children -> "Strong[" ^ fmt children ^ "]"
  | Highlight children -> "Highlight[" ^ fmt children ^ "]"
  | Code_span c -> "Code(" ^ c ^ ")"
  | Soft_break -> "SoftBreak"
  | Hard_break -> "HardBreak"
  | Tag s -> "Tag(" ^ s ^ ")"
  | Block_id s -> "BlockId(" ^ s ^ ")"
  | Markdown_link { destination; _ } -> "Link(" ^ destination ^ ")"
  | Wikilink { target; _ } -> "Wiki(" ^ target ^ ")"
  | Embed { target; _ } -> "Embed(" ^ target ^ ")"
  | Image { destination; _ } -> "Image(" ^ destination ^ ")"
  | Autolink s -> "Auto(" ^ s ^ ")"
  | Html_inline s -> "Html(" ^ s ^ ")"
  | Math_span s -> "Math(" ^ s ^ ")"
  | Dataview_field { key; _ } -> "Field(" ^ key ^ ")"
  | Footnote_ref s -> "Footnote(" ^ s ^ ")"

let paragraph_inlines source =
  match (parse_ok source).Ast.blocks with
  | [ { Ast.value = Paragraph inlines; _ } ] -> inlines
  | blocks ->
      let desc =
        String.concat " | "
          (List.map
             (fun (b : Ast.block) ->
               match b.Ast.value with
               | Paragraph _ -> "Paragraph"
               | Heading _ -> "Heading"
               | Thematic_break -> "Thematic"
               | Code_block _ -> "CodeBlock"
               | _ -> "OtherBlock")
             blocks)
      in
      Alcotest.failf "expected single paragraph, got: %s" desc

let check_single source expected =
  match paragraph_inlines source with
  | [ inline ] -> Alcotest.(check string) "AST" expected (ast_to_string inline)
  | inlines ->
      Alcotest.failf "expected single inline, got %d: %s"
        (List.length inlines)
        (String.concat "; " (List.map ast_to_string inlines))

let inline_texts inlines =
  List.map
    (fun (i : Ast.inline) ->
      match i.Ast.value with Text t -> t | _ -> Alcotest.fail "expected Text")
    inlines

let check_text source expected =
  Alcotest.(check string) "text" expected
    (String.concat "" (inline_texts (paragraph_inlines source)))

(* Asterisk delimiter edge cases *)

let test_asterisk_strong_with_inner_emphasis () =
  (* CommonMark: **a*b** -> <strong>a<em>b</em></strong> *)
  check_single "**a*b**\n" "Strong[Text(a); Emphasis[Text(b)]]"

let test_asterisk_triple_preference () =
  (* CommonMark rule 14: ***a*** -> <em><strong>a</strong></em> *)
  check_single "***a***\n" "Emphasis[Strong[Text(a)]]"

let test_asterisk_unmatched_opener_is_literal () =
  (* CommonMark: **foo* -> literal because lengths sum to 3. *)
  check_text "**foo*\n" "**foo*"

let test_asterisk_strong_opener_with_single_closer_is_literal () =
  (* CommonMark: **a* -> literal because a single star cannot close strong. *)
  check_text "**a*\n" "**a*"

(* Underscore delimiter edge cases *)

let test_underscore_triple_preference () =
  (* CommonMark rule 14: ___a___ -> <em><strong>a</strong></em> *)
  check_single "___a___\n" "Emphasis[Strong[Text(a)]]"

let test_underscore_emphasis_with_inner_strong () =
  (* CommonMark: _a__b__c_ -> <em>a<strong>b</strong>c</em> *)
  check_single "_a__b__c_\n" "Emphasis[Text(a); Strong[Text(b)]; Text(c)]"

(* Highlight delimiter edge cases *)

let test_highlight_empty_run_is_literal () =
  (* ==== should be literal, not an empty highlight. *)
  check_text "====\n" "===="

let test_highlight_space_after_open_is_literal () =
  (* == foo== -> literal because opener is followed by whitespace. *)
  check_text "== foo==\n" "== foo=="

let test_highlight_outer_wraps_inner_invalid_open () =
  (* ==a ==b== c== -> outer highlight contains the literal inner ==b==. *)
  check_single "==a ==b== c==\n" "Highlight[Text(a ==b== c)]"

let test_highlight_leading_empty_adjacent_to_text () =
  (* a==== should be literal text, not Text "a" + empty Highlight. *)
  check_text "a====\n" "a===="

let test_highlight_trailing_empty_adjacent_to_text () =
  (* ====a should be literal text, not empty Highlight + Text "a". *)
  check_text "====a\n" "====a"

let test_highlight_text_between_empty_runs () =
  (* ==a==b==== -> the trailing ==== should not produce an empty highlight. *)
  let inlines = paragraph_inlines "==a==b====\n" in
  match inlines with
  | [ h; t ] ->
      Alcotest.(check string) "highlight" "Highlight[Text(a)]" (ast_to_string h);
      Alcotest.(check string) "tail" "Text(b====)" (ast_to_string t)
  | _ ->
      Alcotest.failf "expected highlight then text, got %s"
        (String.concat "; " (List.map ast_to_string inlines))

(* Block ID extraction through inline containers *)

let test_emphasis_after_block_id_in_paragraph () =
  let doc = parse_ok "foo ^id *bar*\n" in
  match doc.blocks with
  | [
   {
     Ast.value = Paragraph [ { value = Text "foo "; _ }; { value = Emphasis [ { value = Text "bar"; _ } ]; _ } ];
     block_id = Some "id";
     _;
   };
  ] ->
      ()
  | _ -> Alcotest.fail "expected block id extracted and trailing emphasis parsed"

let () =
  Alcotest.run "red_parser_07"
    [
      ( "emphasis_strong_highlight",
        [
          Alcotest.test_case "asterisk strong with inner emphasis" `Quick
            test_asterisk_strong_with_inner_emphasis;
          Alcotest.test_case "asterisk triple preference" `Quick
            test_asterisk_triple_preference;
          Alcotest.test_case "asterisk unmatched opener is literal" `Quick
            test_asterisk_unmatched_opener_is_literal;
          Alcotest.test_case "asterisk strong opener with single closer is literal"
            `Quick test_asterisk_strong_opener_with_single_closer_is_literal;
          Alcotest.test_case "underscore triple preference" `Quick
            test_underscore_triple_preference;
          Alcotest.test_case "underscore emphasis with inner strong" `Quick
            test_underscore_emphasis_with_inner_strong;
          Alcotest.test_case "highlight empty run is literal" `Quick
            test_highlight_empty_run_is_literal;
          Alcotest.test_case "highlight space after open is literal" `Quick
            test_highlight_space_after_open_is_literal;
          Alcotest.test_case "highlight outer wraps inner invalid open" `Quick
            test_highlight_outer_wraps_inner_invalid_open;
          Alcotest.test_case "highlight leading empty adjacent to text" `Quick
            test_highlight_leading_empty_adjacent_to_text;
          Alcotest.test_case "highlight trailing empty adjacent to text" `Quick
            test_highlight_trailing_empty_adjacent_to_text;
          Alcotest.test_case "highlight text between empty runs" `Quick
            test_highlight_text_between_empty_runs;
          Alcotest.test_case "emphasis after block id in paragraph" `Quick
            test_emphasis_after_block_id_in_paragraph;
        ] );
    ]
