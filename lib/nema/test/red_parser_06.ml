open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let rec inline_math_count inlines =
  List.fold_left
    (fun count (inline : Ast.inline) ->
      match inline.Ast.value with
      | Ast.Math_span _ -> count + 1
      | Ast.Emphasis xs | Ast.Strong xs | Ast.Highlight xs -> count + inline_math_count xs
      | Ast.Markdown_link { label; _ } -> count + inline_math_count label
      | Ast.Image { alt; _ } -> count + inline_math_count alt
      | Ast.Wikilink { alias = Some alias; _ } | Ast.Embed { alias = Some alias; _ } ->
          count + inline_math_count alias
      | Ast.Wikilink _ | Ast.Embed _ -> count
      | Ast.Dataview_field { value; _ } -> count + inline_math_count value
      | _ -> count)
    0 inlines

let rec item_math_count (item : Ast.list_item) =
  inline_math_count item.content + block_math_count item.blocks
  + List.fold_left (fun acc child -> acc + item_math_count child) 0 item.children

and block_math_count blocks =
  List.fold_left
    (fun count (block : Ast.block) ->
      match block.Ast.value with
      | Ast.Math_block _ -> count + 1
      | Ast.Paragraph inlines -> count + inline_math_count inlines
      | Ast.Heading { content; _ } -> count + inline_math_count content
      | Ast.Block_quote bs | Ast.Callout { contents = bs; _ } -> count + block_math_count bs
      | Ast.List items -> count + List.fold_left (fun acc item -> acc + item_math_count item) 0 items
      | _ -> count)
    0 blocks

(* Math spans should not span line breaks. A soft break inside a single
   paragraph must terminate the math span, not be treated as math content. *)
let test_math_span_does_not_span_soft_break () =
  let doc = parse_ok "$x\ny$\n" in
  Alcotest.(check int) "math span count" 0 (block_math_count doc.blocks)

(* Two adjacent dollar runs: $a$$b$ should close at the first valid close and
   leave the trailing $$b$ as literal text. The current parser swallows the
   whole run as one math span. *)
let test_math_span_nested_dollar_run () =
  let doc = parse_ok "$a$$b$\n" in
  match doc.blocks with
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check int) "math span count" 1 (inline_math_count inlines);
      (match
         List.find_map
           (fun (inline : Ast.inline) ->
             match inline.Ast.value with Ast.Math_span s -> Some s | _ -> None)
           inlines
       with
      | Some "a" -> ()
      | Some s -> Alcotest.failf "expected math span 'a', got %S" s
      | None -> Alcotest.fail "expected a math span")
  | _ -> Alcotest.fail "expected a single paragraph"

(* A math block that is a direct continuation of a list item (no blank line)
   should be recognized as a block child of that item. *)
let test_math_block_inside_list_item_continuation () =
  let doc = parse_ok "- item\n  $$\n  x\n  $$\n" in
  Alcotest.(check int) "math block inside list item" 1 (block_math_count doc.blocks)

(* A math block on the first line after a list marker should become a block
   child of the list item, not inline content. *)
let test_math_block_first_block_of_list_item () =
  let doc = parse_ok "- $$\n  x\n  $$\n" in
  Alcotest.(check int) "math block as first list block" 1 (block_math_count doc.blocks)

(* Math blocks inside nested list items should also be recognized. *)
let test_math_block_inside_nested_list () =
  let doc = parse_ok "- parent\n  - child\n    $$\n    x\n    $$\n" in
  Alcotest.(check int) "math block inside nested list" 1 (block_math_count doc.blocks)

(* A math block inside a block quote whose continuation line is lazy (no
   leading '>') should still form a single math block. *)
let test_math_block_inside_lazy_block_quote () =
  let doc = parse_ok "> $$\nx\n> $$\n" in
  Alcotest.(check int) "math block inside lazy block quote" 1 (block_math_count doc.blocks)

(* A math block inside a task list item continuation should also be recognized. *)
let test_math_block_inside_task_list () =
  let doc = parse_ok "- [ ] todo\n  $$\n  x\n  $$\n" in
  Alcotest.(check int) "math block inside task list" 1 (block_math_count doc.blocks)

(* A math block as the first block child of a task list item. *)
let test_math_block_first_block_of_task_list () =
  let doc = parse_ok "- [ ] $$\n  x\n  $$\n" in
  Alcotest.(check int) "math block as first task block" 1 (block_math_count doc.blocks)

(* A math span in a block quote should not span a line break either. *)
let test_math_span_in_block_quote_does_not_span_break () =
  let doc = parse_ok "> $x\n> y$\n" in
  Alcotest.(check int) "math span does not span quote line" 0 (block_math_count doc.blocks)

(* A math block where the list item already has inline content on the marker
   line and the fence follows on the next line. *)
let test_math_block_after_list_content_on_marker_line () =
  let doc = parse_ok "- item $$\n  x\n  $$\n" in
  Alcotest.(check int) "math block after list marker content" 1 (block_math_count doc.blocks)

(* A math block in a list item with only one space of fence indentation should
   still be recognized as a block continuation. *)
let test_math_block_inside_list_item_one_space_indent () =
  let doc = parse_ok "- item\n $$\n x\n $$\n" in
  Alcotest.(check int) "math block with 1-space indent" 1 (block_math_count doc.blocks)

(* A math span must not span a hard line break either. *)
let test_math_span_does_not_span_hard_break () =
  let doc = parse_ok "$x  \ny$\n" in
  Alcotest.(check int) "math span does not span hard break" 0 (block_math_count doc.blocks)

(* A math span must not span a CRLF line ending. *)
let test_math_span_does_not_span_crlf () =
  let doc = parse_ok "$x\r\ny$\r\n" in
  Alcotest.(check int) "math span does not span CRLF" 0 (block_math_count doc.blocks)

(* A math span must not span the soft break inside a wrapped setext heading. *)
let test_math_span_in_setext_heading_does_not_span_break () =
  let doc = parse_ok "Foo $x\nbar$\n---\n" in
  Alcotest.(check int) "math span does not span setext wrap" 0 (block_math_count doc.blocks)

(* A math block inside a block quote that contains a list item should be
   recognized as a block child of that list item. *)
let test_math_block_inside_list_in_block_quote () =
  let doc = parse_ok "> - item\n>   $$\n>   x\n>   $$\n" in
  Alcotest.(check int) "math block inside list in block quote" 1 (block_math_count doc.blocks)

let () =
  Alcotest.run "red_parser_06"
    [
      ( "math_spans",
        [
          Alcotest.test_case "does_not_span_soft_break" `Quick
            test_math_span_does_not_span_soft_break;
          Alcotest.test_case "nested_dollar_run" `Quick test_math_span_nested_dollar_run;
          Alcotest.test_case "in_block_quote_does_not_span_break" `Quick
            test_math_span_in_block_quote_does_not_span_break;
          Alcotest.test_case "does_not_span_hard_break" `Quick
            test_math_span_does_not_span_hard_break;
          Alcotest.test_case "does_not_span_crlf" `Quick test_math_span_does_not_span_crlf;
          Alcotest.test_case "in_setext_heading_does_not_span_break" `Quick
            test_math_span_in_setext_heading_does_not_span_break;
        ] );
      ( "math_blocks",
        [
          Alcotest.test_case "inside_list_item_continuation" `Quick
            test_math_block_inside_list_item_continuation;
          Alcotest.test_case "first_block_of_list_item" `Quick
            test_math_block_first_block_of_list_item;
          Alcotest.test_case "inside_nested_list" `Quick test_math_block_inside_nested_list;
          Alcotest.test_case "inside_lazy_block_quote" `Quick
            test_math_block_inside_lazy_block_quote;
          Alcotest.test_case "inside_task_list" `Quick test_math_block_inside_task_list;
          Alcotest.test_case "first_block_of_task_list" `Quick
            test_math_block_first_block_of_task_list;
          Alcotest.test_case "after_list_content_on_marker_line" `Quick
            test_math_block_after_list_content_on_marker_line;
          Alcotest.test_case "inside_list_item_one_space_indent" `Quick
            test_math_block_inside_list_item_one_space_indent;
          Alcotest.test_case "inside_list_in_block_quote" `Quick
            test_math_block_inside_list_in_block_quote;
        ] );
    ]
