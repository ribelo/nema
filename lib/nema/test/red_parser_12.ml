open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let item_text (item : Ast.list_item) =
  match item.Ast.content with
  | [ { Ast.value = Text t; _ } ] -> t
  | _ -> Alcotest.fail "expected single Text content"

let test_bullet_marker_mixing_is_separate_lists () =
  (* CommonMark: a list is a sequence of list items with the same marker.
     '- a' followed by '+ b' must be two adjacent lists, not one. *)
  let document = parse_ok "- a\n+ b\n" in
  match document.Ast.blocks with
  | [
      { Ast.value = List [ a ]; _ };
      { Ast.value = List [ b ]; _ };
    ] ->
      Alcotest.(check string) "first marker" "-" a.Ast.marker;
      Alcotest.(check string) "second marker" "+" b.Ast.marker
  | _ -> Alcotest.fail "expected two separate lists for mixed bullet markers"

let test_ordered_marker_mixing_is_separate_lists () =
  (* CommonMark: ordered list items must share the same delimiter.
     '1.' and '2)' cannot coexist in one list. *)
  let document = parse_ok "1. a\n2) b\n" in
  match document.Ast.blocks with
  | [
      { Ast.value = List [ a ]; _ };
      { Ast.value = List [ b ]; _ };
    ] ->
      Alcotest.(check string) "first marker" "1." a.Ast.marker;
      Alcotest.(check string) "second marker" "2)" b.Ast.marker
  | _ -> Alcotest.fail "expected two separate lists for mixed ordered delimiters"

let test_ordered_non_one_marker_does_not_interrupt_paragraph () =
  (* CommonMark: an ordered list with marker != 1 cannot interrupt a paragraph. *)
  let document = parse_ok "Paragraph\n2. not a list item\n" in
  match document.Ast.blocks with
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      let text =
        inlines
        |> List.map (fun (i : Ast.inline) ->
             match i.Ast.value with Text t -> t | _ -> Alcotest.fail "expected Text")
        |> String.concat ""
      in
      Alcotest.(check bool) "contains non-one marker" true
        (String.contains text '2')
  | _ -> Alcotest.fail "expected paragraph, ordered list must not interrupt"

let test_list_item_code_block_needs_content_column_plus_four () =
  (* For '- foo' the content column is 2, so an indented code block must start
     at column 6, not column 4. *)
  let document = parse_ok "- foo\n      code\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content = [ { Ast.value = Text "foo"; _ } ];
                blocks = [ { Ast.value = Indented_code_block "code"; _ } ];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected code block requiring content-column + 4 indentation"

let test_list_item_four_space_line_is_continuation_not_code () =
  (* For '- foo' a line indented 4 spaces is at column 4, which is only two
     spaces past the content column; it should continue the paragraph. *)
  let document = parse_ok "- foo\n    bar\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "foo"; _ };
                    { Ast.value = Soft_break; _ };
                    { Ast.value = Text "bar"; _ };
                  ];
                blocks = [];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected 4-space line to continue list paragraph"

let test_ordered_list_continuation_indent_respects_marker_width () =
  (* For '100. a' the content column is 5. A 6-space indented 'b' is only one
     space past the content column and must continue the paragraph, not become
     indented code. *)
  let document = parse_ok "100. a\n      b\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "a"; _ };
                    { Ast.value = Soft_break; _ };
                    { Ast.value = Text "b"; _ };
                  ];
                blocks = [];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected continuation to respect ordered marker width"

let test_empty_task_list_item () =
  (* '- [ ]' with no trailing space is still an empty task list item. *)
  let document = parse_ok "- [ ]\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value = List [ { Ast.checked = Some false; content = []; _ } ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected empty task list item"

let test_task_marker_empty_content_with_continuation () =
  (* '- [x] \n  task' has a task marker with only whitespace on its line; the
     continuation line should provide the content without a leading soft break. *)
  let document = parse_ok "- [x] \n  task\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.checked = Some true;
                Ast.content = [ { Ast.value = Text "task"; _ } ];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected task marker with empty first line to take continuation as content"

let test_task_marker_accepts_tab_after_bracket () =
  (* A tab between the task marker and content should be accepted, just like
     a space is accepted after a normal list marker. *)
  let document = parse_ok "- [x]\ttask\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List [ { Ast.checked = Some true; content = [ { Ast.value = Text "task"; _ } ]; _ } ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected task marker to accept tab after closing bracket"

let test_list_item_hard_break () =
  (* Two trailing spaces in a list item should create a Hard_break inline. *)
  let document = parse_ok "- a  \n  b\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "a"; _ };
                    { Ast.value = Hard_break; _ };
                    { Ast.value = Text "b"; _ };
                  ];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected hard break inside list item"

let test_list_item_leading_blank_then_content () =
  (* A list item marker followed by a blank line, then indented content, is
     still a single loose list item with the content as a nested paragraph. *)
  let document = parse_ok "- \n  foo\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content = [];
                blocks = [ { Ast.value = Paragraph [ { Ast.value = Text "foo"; _ } ]; _ } ];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected blank first line to produce nested paragraph"

let test_list_tight_vs_loose_blank_line_between_items () =
  (* A blank line between list items makes the list loose; the items should
     still be siblings in one list, not wrapped in separate one-item lists. *)
  let document = parse_ok "- a\n\n- b\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value = List [ a; b ];
        _;
      };
    ] ->
      Alcotest.(check string) "first" "a" (item_text a);
      Alcotest.(check string) "second" "b" (item_text b)
  | _ -> Alcotest.fail "expected loose list with two sibling items"

let test_sublist_needs_content_column_indent () =
  (* ' - a\n   - b' has parent content column 3; the nested marker at column 2
     is too shallow and must become a lazy continuation line. *)
  let document = parse_ok " - a\n  - b\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "a"; _ };
                    { Ast.value = Soft_break; _ };
                    { Ast.value = Text "b"; _ };
                  ];
                children = [];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected nested marker below content column to continue item"

let test_bullet_sublist_needs_two_spaces () =
  (* '- a\n - b' has parent content column 2; the nested marker at column 1
     is too shallow and must become a continuation line. *)
  let document = parse_ok "- a\n - b\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "a"; _ };
                    { Ast.value = Soft_break; _ };
                    { Ast.value = Text "b"; _ };
                  ];
                children = [];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected one-space sublist to continue parent item"

let test_lazy_continuation_line_after_list_item () =
  (* A non-blank continuation line with no indentation is a lazy continuation
     of the preceding list item. *)
  let document = parse_ok "- foo\nbar\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "foo"; _ };
                    { Ast.value = Soft_break; _ };
                    { Ast.value = Text "bar"; _ };
                  ];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected lazy continuation line inside list item"

let test_ordered_sublist_needs_content_column_indent () =
  (* '1) a\n  2. b' has parent content column 3; the nested ordered marker at
     column 2 is too shallow and must become a continuation line. *)
  let document = parse_ok "1) a\n  2. b\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content =
                  [
                    { Ast.value = Text "a"; _ };
                    { Ast.value = Soft_break; _ };
                    { Ast.value = Text "2. b"; _ };
                  ];
                children = [];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected shallow ordered marker to continue parent item"

let test_empty_bullet_item_with_continuation () =
  (* '- \n  foo' is a list item whose first line is empty; the continuation
     should provide the content without a leading soft break. *)
  let document = parse_ok "- \n  foo\n" in
  match document.Ast.blocks with
  | [
      {
        Ast.value =
          List
            [
              {
                Ast.content = [ { Ast.value = Text "foo"; _ } ];
                blocks = [];
                _;
              };
            ];
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected empty bullet item to take continuation as content"

let () =
  Alcotest.run "red_parser_12"
    [
      ( "lists",
        [
          Alcotest.test_case "bullet marker mixing is separate lists" `Quick
            test_bullet_marker_mixing_is_separate_lists;
          Alcotest.test_case "ordered marker mixing is separate lists" `Quick
            test_ordered_marker_mixing_is_separate_lists;
          Alcotest.test_case "ordered non-one marker does not interrupt paragraph"
            `Quick test_ordered_non_one_marker_does_not_interrupt_paragraph;
          Alcotest.test_case "list item code block needs content column plus four"
            `Quick test_list_item_code_block_needs_content_column_plus_four;
          Alcotest.test_case "list item four space line is continuation not code"
            `Quick test_list_item_four_space_line_is_continuation_not_code;
          Alcotest.test_case "ordered list continuation indent respects marker width"
            `Quick test_ordered_list_continuation_indent_respects_marker_width;
          Alcotest.test_case "empty task list item" `Quick test_empty_task_list_item;
          Alcotest.test_case "task marker empty content with continuation" `Quick
            test_task_marker_empty_content_with_continuation;
          Alcotest.test_case "task marker accepts tab after bracket" `Quick
            test_task_marker_accepts_tab_after_bracket;
          Alcotest.test_case "list item hard break" `Quick test_list_item_hard_break;
          Alcotest.test_case "list item leading blank then content" `Quick
            test_list_item_leading_blank_then_content;
          Alcotest.test_case "list tight vs loose blank line between items" `Quick
            test_list_tight_vs_loose_blank_line_between_items;
          Alcotest.test_case "sublist needs content column indent" `Quick
            test_sublist_needs_content_column_indent;
          Alcotest.test_case "bullet sublist needs two spaces" `Quick
            test_bullet_sublist_needs_two_spaces;
          Alcotest.test_case "lazy continuation line after list item" `Quick
            test_lazy_continuation_line_after_list_item;
          Alcotest.test_case "ordered sublist needs content column indent" `Quick
            test_ordered_sublist_needs_content_column_indent;
          Alcotest.test_case "empty bullet item with continuation" `Quick
            test_empty_bullet_item_with_continuation;
        ] );
    ]
