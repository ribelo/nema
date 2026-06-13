open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let first_code_span source =
  let document = parse_ok source in
  match document.Ast.blocks with
  | [ { value = Paragraph inlines; _ } ] -> (
      match
        List.find_opt
          (fun (i : Ast.inline) ->
            match i.Ast.value with Code_span _ -> true | _ -> false)
          inlines
      with
      | Some { value = Code_span contents; _ } -> contents
      | _ -> Alcotest.fail ("expected a code span in: " ^ source))
  | _ -> Alcotest.fail ("expected a single paragraph in: " ^ source)

let single_block source =
  let document = parse_ok source in
  match document.Ast.blocks with
  | [ block ] -> block
  | _ -> Alcotest.fail ("expected a single block in: " ^ source)

let check_code_span name source expected =
  Alcotest.(check string) name expected (first_code_span source)

let check_code_block name source ~info ~contents ~kind =
  match (single_block source).Ast.value with
  | Code_block { info = actual_info; contents = actual_contents; kind = actual_kind; _ } ->
      Alcotest.(check (option string)) (name ^ " info") info actual_info;
      Alcotest.(check string) (name ^ " contents") contents actual_contents;
      Alcotest.(check bool) (name ^ " kind") true (actual_kind = kind)
  | _ -> Alcotest.fail ("expected a fenced code block in: " ^ source)

let test_code_span_newline_becomes_space () =
  (* CommonMark/GFM: line endings inside a code span are converted to spaces. *)
  check_code_span "newline" "`foo\nbar`" "foo bar"

let test_code_span_leading_newline_becomes_space () =
  (* A newline right after the opening backtick becomes a single leading space. *)
  check_code_span "leading newline" "`\nfoo`" " foo"

let test_code_span_crlf_becomes_space () =
  (* CRLF inside a code span must become a single space. *)
  check_code_span "crlf" "`foo\r\nbar`" "foo bar"

let test_code_span_across_soft_break () =
  (* A code span may cross a paragraph line break; the break becomes a space. *)
  check_code_span "soft break" "start `foo\nbar` end" "foo bar"

let test_code_span_multiple_internal_newlines () =
  (* Each newline becomes a space; adjacent spaces are not collapsed further. *)
  check_code_span "multiple newlines" "`foo\n\nbar`" "foo  bar"

let test_code_span_newline_with_surrounding_spaces () =
  (* Newline conversion happens before the single-space stripping rule. *)
  check_code_span "newline spaces" "` foo \n bar `" "foo   bar"

let test_code_span_hard_break_becomes_space () =
  (* Two trailing spaces are just literal spaces inside a code span; the newline becomes a space. *)
  check_code_span "hard break" "`foo  \nbar`" "foo   bar"

let test_fenced_block_strips_opening_indent () =
  (* CommonMark strips up to the opening fence's indentation from content lines. *)
  check_code_block "strip indent" "  ```\n  code\n  ```\n"
    ~info:None ~contents:"code\n" ~kind:Ast.Generic

let test_fenced_block_strips_partial_indent () =
  (* Content lines with less indentation than the fence are stripped only up to their own indentation. *)
  check_code_block "partial indent" "  ```\n code\n  ```\n"
    ~info:None ~contents:"code\n" ~kind:Ast.Generic

let test_fenced_block_strips_excess_indent () =
  (* Extra indentation beyond the fence is preserved in the content. *)
  check_code_block "excess indent" "  ```\n    code\n  ```\n"
    ~info:None ~contents:"  code\n" ~kind:Ast.Generic

let test_fenced_block_mixed_indent () =
  (* A fenced block normalizes content lines with varying indentation. *)
  check_code_block "mixed indent" "  ```\n  a\n b\n  c\n  ```\n"
    ~info:None ~contents:"a\nb\nc\n" ~kind:Ast.Generic

let test_fenced_block_tabs_indent () =
  (* Tabs used for indentation should be stripped just like spaces. *)
  check_code_block "tabs indent" "\t```\n\tcode\n\t```\n"
    ~info:None ~contents:"code\n" ~kind:Ast.Generic

let test_fenced_block_crlf_normalized () =
  (* CRLF line endings inside a fenced code block should normalize to LF. *)
  check_code_block "crlf" "```\r\nline1\r\nline2\r\n```\r\n"
    ~info:None ~contents:"line1\nline2\n" ~kind:Ast.Generic

let test_fenced_block_crlf_unclosed () =
  (* CRLF should normalize even when there is no explicit closing fence. *)
  check_code_block "crlf unclosed" "```\r\nline\r\n"
    ~info:None ~contents:"line\n" ~kind:Ast.Generic

let test_fenced_block_blank_line_indent_stripped () =
  (* Blank lines in a fenced block stay blank; their indentation is also stripped. *)
  check_code_block "blank indent" "  ```\n  a\n\n  b\n  ```\n"
    ~info:None ~contents:"a\n\nb\n" ~kind:Ast.Generic

let test_fenced_block_list_item_continuation () =
  (* A fenced code block can continue a list item if properly indented. *)
  let document = parse_ok "- item\n  ```\n  code\n  ```\n" in
  match document.Ast.blocks with
  | [ { value = List [ { blocks = [ { value = Code_block { contents = "code\n"; _ }; _ } ]; _ } ]; _ } ] -> ()
  | _ -> Alcotest.fail "expected list item to contain a fenced code block"

let () =
  Alcotest.run "red_parser_05"
    [
      ( "code_spans",
        [
          Alcotest.test_case "newline becomes space" `Quick
            test_code_span_newline_becomes_space;
          Alcotest.test_case "leading newline becomes space" `Quick
            test_code_span_leading_newline_becomes_space;
          Alcotest.test_case "crlf becomes space" `Quick
            test_code_span_crlf_becomes_space;
          Alcotest.test_case "across soft break" `Quick
            test_code_span_across_soft_break;
          Alcotest.test_case "multiple internal newlines" `Quick
            test_code_span_multiple_internal_newlines;
          Alcotest.test_case "newline with surrounding spaces" `Quick
            test_code_span_newline_with_surrounding_spaces;
          Alcotest.test_case "hard break becomes space" `Quick
            test_code_span_hard_break_becomes_space;
        ] );
      ( "fenced_code_blocks",
        [
          Alcotest.test_case "strips opening indent" `Quick
            test_fenced_block_strips_opening_indent;
          Alcotest.test_case "strips partial indent" `Quick
            test_fenced_block_strips_partial_indent;
          Alcotest.test_case "strips excess indent" `Quick
            test_fenced_block_strips_excess_indent;
          Alcotest.test_case "mixed indentation" `Quick
            test_fenced_block_mixed_indent;
          Alcotest.test_case "tabs indent stripped" `Quick
            test_fenced_block_tabs_indent;
          Alcotest.test_case "crlf normalized" `Quick
            test_fenced_block_crlf_normalized;
          Alcotest.test_case "crlf unclosed" `Quick
            test_fenced_block_crlf_unclosed;
          Alcotest.test_case "blank line indent stripped" `Quick
            test_fenced_block_blank_line_indent_stripped;
          Alcotest.test_case "list item continuation" `Quick
            test_fenced_block_list_item_continuation;
        ] );
    ]
