open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let test_block_quote_lazy_continuation () =
  (* CommonMark allows lazy continuation lines inside block quotes: the second
     line does not need its own '>' marker. *)
  let doc = parse_ok "> foo\nbar\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph inlines; _ } ]; _ } ] ->
      let texts =
        List.filter_map
          (fun (i : Ast.inline) -> match i.Ast.value with Text t -> Some t | _ -> None)
          inlines
      in
      Alcotest.(check (list string)) "lazy continuation joins paragraph" [ "foo"; "bar" ] texts
  | _ -> Alcotest.fail "expected one block quote with lazy continuation paragraph"

let test_block_quote_lazy_continuation_with_blank () =
  (* A blank lazy line should still continue the block quote and create a
     paragraph break inside it, not terminate the quote. *)
  let doc = parse_ok "> foo\n\n> bar\n" in
  match doc.Ast.blocks with
  | [
   { Ast.value = Block_quote [ { value = Paragraph [ { value = Text "foo"; _ } ]; _ }; { value = Paragraph [ { value = Text "bar"; _ } ]; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected one block quote with two paragraphs"

let test_block_quote_multiple_lazy_lines () =
  (* Multiple lazy continuation lines should all belong to the block quote. *)
  let doc = parse_ok "> foo\nbar\nbaz\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph inlines; _ } ]; _ } ] ->
      let texts =
        List.filter_map
          (fun (i : Ast.inline) -> match i.Ast.value with Text t -> Some t | _ -> None)
          inlines
      in
      Alcotest.(check (list string)) "multiple lazy lines joined" [ "foo"; "bar"; "baz" ] texts
  | _ -> Alcotest.fail "expected one block quote spanning lazy lines"

let test_block_quote_lazy_continuation_with_code_span () =
  (* A lazy continuation line that begins with backtick content should stay
     inside the block quote, not become a separate paragraph. *)
  let doc = parse_ok "> foo\n`>` bar\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph inlines; _ } ]; _ } ] ->
      (match inlines with
      | [ { Ast.value = Text "foo"; _ }; { Ast.value = Soft_break; _ }; { Ast.value = Code_span ">"; _ }; { Ast.value = Text " bar"; _ } ] ->
          ()
      | _ -> Alcotest.fail "expected lazy code-span continuation inside block quote")
  | _ -> Alcotest.fail "expected one block quote with lazy code-span continuation"

let test_block_quote_with_list_lazy_continuation () =
  (* A lazy continuation line after a list item inside a block quote should
     continue the list item, not start a new top-level paragraph. *)
  let doc = parse_ok "> - foo\nbar\n" in
  match doc.Ast.blocks with
  | [
   { Ast.value = Block_quote [ { value = List [ { Ast.content = [ { value = Text "foo"; _ }; { value = Soft_break; _ }; { value = Text "bar"; _ } ]; _ } ]; _ } ]; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected list item to absorb lazy continuation inside block quote"

let test_block_quote_tab_indent_before_marker () =
  (* A tab-indented '>' is not a valid block quote marker. *)
  match Parser.parse "\t> foo\n" with
  | Ok { Ast.blocks = [ { Ast.value = Block_quote _; _ } ]; _ } ->
      Alcotest.fail "tab-indented '>' must not start a block quote"
  | Ok _ -> ()
  | Error e -> Alcotest.failf "parse error: %a" Parse_error.pp e

let test_block_quote_marker_followed_by_tab () =
  (* CommonMark permits a tab as the optional space after the '>' marker; the
     tab should be stripped from the content. *)
  let doc = parse_ok ">\tfoo\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph [ { value = Text "foo"; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected tab after '>' to be stripped from content"

let test_callout_empty_kind_is_block_quote () =
  (* Obsidian callouts require a kind after the '!'; '[!]' is malformed and
     should fall back to a regular block quote. *)
  let doc = parse_ok "> [!] Title\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph [ { value = Text "[!] Title"; _ } ]; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected malformed '[!]' to become a plain block quote"

let test_callout_kind_case_preserved () =
  (* Callout kinds are identifiers; the original case should be preserved so
     callers can match 'WARNING' or 'Warning' if they choose. *)
  let doc = parse_ok "> [!WARNING] Title\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { kind; _ }; _ } ] ->
      Alcotest.(check string) "callout kind preserves case" "WARNING" kind
  | _ -> Alcotest.fail "expected callout"

let test_callout_kind_leading_space_trimmed () =
  (* '[! info]' has a stray space before the kind; the kind should be 'info'. *)
  let doc = parse_ok "> [! info] Title\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { kind; title; _ }; _ } ] ->
      Alcotest.(check string) "callout kind trimmed" "info" kind;
      (match title with
      | [ { Ast.value = Text "Title"; _ } ] -> ()
      | _ -> Alcotest.fail "expected title 'Title'")
  | _ -> Alcotest.fail "expected callout"

let test_callout_collapsible_minus_marker () =
  (* Obsidian uses '[!info]-' for a collapsed callout; the '-' is part of the
     marker and the title should be empty. *)
  let doc = parse_ok "> [!info]-\n> body\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { kind; title; contents; _ }; _ } ] ->
      Alcotest.(check string) "callout kind" "info" kind;
      Alcotest.(check int) "callout title empty" 0 (List.length title);
      (match contents with
      | [ { Ast.value = Paragraph [ { value = Text "body"; _ } ]; _ } ] -> ()
      | _ -> Alcotest.fail "expected body paragraph")
  | _ -> Alcotest.fail "expected collapsed callout"

let test_callout_collapsible_plus_marker () =
  (* Obsidian uses '[!info]+' for an expanded callout. *)
  let doc = parse_ok "> [!info]+\n> body\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { kind; title; contents; _ }; _ } ] ->
      Alcotest.(check string) "callout kind" "info" kind;
      Alcotest.(check int) "callout title empty" 0 (List.length title);
      (match contents with
      | [ { Ast.value = Paragraph [ { value = Text "body"; _ } ]; _ } ] -> ()
      | _ -> Alcotest.fail "expected body paragraph")
  | _ -> Alcotest.fail "expected expanded callout"

let test_callout_collapsible_with_title () =
  (* Collapsible marker followed by a space and a title should leave only the
     title text in the callout title. *)
  let doc = parse_ok "> [!info]+ Title\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { kind; title; _ }; _ } ] ->
      Alcotest.(check string) "callout kind" "info" kind;
      (match title with
      | [ { Ast.value = Text "Title"; _ } ] -> ()
      | _ -> Alcotest.fail "expected title 'Title' without collapsible marker")
  | _ -> Alcotest.fail "expected callout with collapsible marker and title"

let test_callout_title_trailing_block_id_extracted () =
  (* A trailing block id in the callout title should be extracted to the
     callout block, leaving the title without the id. *)
  let doc = parse_ok "> [!info] Title ^callout-id\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { title; contents; _ }; block_id; _ } ] ->
      Alcotest.(check (option string)) "callout block id" (Some "callout-id") block_id;
      (match title with
      | [ { Ast.value = Text "Title"; _ } ] -> ()
      | _ -> Alcotest.fail "expected title 'Title' without block id");
      Alcotest.(check int) "callout contents empty" 0 (List.length contents)
  | _ -> Alcotest.fail "expected callout with extracted block id"

let test_block_quote_trailing_block_id_extracted () =
  (* A trailing block id in a block quote's paragraph should be extracted to
     the block quote block. *)
  let doc = parse_ok "> quote text ^quote-id\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph [ { value = Text "quote text"; _ } ]; _ } ]; block_id; _ } ] ->
      Alcotest.(check (option string)) "block quote block id" (Some "quote-id") block_id
  | _ -> Alcotest.fail "expected block quote with extracted block id"

let test_block_quote_id_inside_emphasis_extracted () =
  (* Trailing ids inside inline emphasis containers should still be extracted
     to the block quote block. *)
  let doc = parse_ok "> *emphasis quote ^emph-id*\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Block_quote [ { value = Paragraph [ { value = Emphasis [ { value = Text "emphasis quote"; _ } ]; _ } ]; _ } ]; block_id; _ } ] ->
      Alcotest.(check (option string)) "block quote id from emphasis" (Some "emph-id") block_id
  | _ -> Alcotest.fail "expected block quote id extracted through emphasis"

let test_callout_id_inside_emphasis_title_extracted () =
  (* Trailing ids inside an emphasised callout title should be extracted to
     the callout block. *)
  let doc = parse_ok "> [!info] **bold title ^bold-id**\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { title; _ }; block_id; _ } ] ->
      Alcotest.(check (option string)) "callout id from emphasis title" (Some "bold-id") block_id;
      (match title with
      | [ { Ast.value = Strong [ { value = Text "bold title"; _ } ]; _ } ] -> ()
      | _ -> Alcotest.fail "expected bold title without id")
  | _ -> Alcotest.fail "expected callout with id extracted from title emphasis"

let test_callout_content_with_lazy_continuation () =
  (* Lazy continuation lines should continue content inside a callout. *)
  let doc = parse_ok "> [!info]\n> body\ncontinuation\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Callout { contents = [ { value = Paragraph inlines; _ } ]; _ }; _ } ] ->
      let texts =
        List.filter_map
          (fun (i : Ast.inline) -> match i.Ast.value with Text t -> Some t | _ -> None)
          inlines
      in
      Alcotest.(check (list string)) "lazy continuation inside callout" [ "body"; "continuation" ] texts
  | _ -> Alcotest.fail "expected callout content to absorb lazy continuation"

let test_callout_content_list_with_lazy_continuation () =
  (* A lazy continuation line after a list item inside a callout should
     continue the list item content. *)
  let doc = parse_ok "> [!todo]\n> - task\ncontinuation\n" in
  match doc.Ast.blocks with
  | [
   { Ast.value = Callout { contents = [ { value = List [ { Ast.content = [ { value = Text "task"; _ }; { value = Soft_break; _ }; { value = Text "continuation"; _ } ]; _ } ]; _ } ]; _ }; _ };
  ] ->
      ()
  | _ -> Alcotest.fail "expected callout list item to absorb lazy continuation"

let () =
  Alcotest.run "red_parser_13"
    [
      ( "block_quotes_callouts",
        [
          Alcotest.test_case "lazy continuation" `Quick test_block_quote_lazy_continuation;
          Alcotest.test_case "lazy blank continuation" `Quick
            test_block_quote_lazy_continuation_with_blank;
          Alcotest.test_case "multiple lazy lines" `Quick test_block_quote_multiple_lazy_lines;
          Alcotest.test_case "lazy continuation with code span" `Quick
            test_block_quote_lazy_continuation_with_code_span;
          Alcotest.test_case "list with lazy continuation" `Quick
            test_block_quote_with_list_lazy_continuation;
          Alcotest.test_case "tab indent before marker" `Quick
            test_block_quote_tab_indent_before_marker;
          Alcotest.test_case "marker followed by tab" `Quick
            test_block_quote_marker_followed_by_tab;
          Alcotest.test_case "empty callout kind is block quote" `Quick
            test_callout_empty_kind_is_block_quote;
          Alcotest.test_case "callout kind case preserved" `Quick
            test_callout_kind_case_preserved;
          Alcotest.test_case "callout kind leading space trimmed" `Quick
            test_callout_kind_leading_space_trimmed;
          Alcotest.test_case "callout collapsed minus marker" `Quick
            test_callout_collapsible_minus_marker;
          Alcotest.test_case "callout expanded plus marker" `Quick
            test_callout_collapsible_plus_marker;
          Alcotest.test_case "callout collapsible with title" `Quick
            test_callout_collapsible_with_title;
          Alcotest.test_case "callout title trailing block id" `Quick
            test_callout_title_trailing_block_id_extracted;
          Alcotest.test_case "block quote trailing block id" `Quick
            test_block_quote_trailing_block_id_extracted;
          Alcotest.test_case "block quote id inside emphasis" `Quick
            test_block_quote_id_inside_emphasis_extracted;
          Alcotest.test_case "callout id inside emphasis title" `Quick
            test_callout_id_inside_emphasis_title_extracted;
          Alcotest.test_case "callout content lazy continuation" `Quick
            test_callout_content_with_lazy_continuation;
          Alcotest.test_case "callout content list lazy continuation" `Quick
            test_callout_content_list_with_lazy_continuation;
        ] );
    ]
