open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let expect_error source =
  match Parser.parse source with
  | Ok _ -> Alcotest.failf "expected parse error for %S" source
  | Error _ -> ()

let frontmatter_fields source =
  match (parse_ok source).Ast.frontmatter with
  | Some { Ast.fields; _ } -> fields
  | None -> Alcotest.fail "expected frontmatter"

let check_yaml name expected actual =
  Alcotest.(check bool) name true (Ast.equal_yaml expected actual)

let check_field name fields key expected =
  match List.assoc_opt key fields with
  | None -> Alcotest.failf "missing field %S" key
  | Some actual -> check_yaml name expected actual

(* --------------------------------------------------------------------------
   Flow collection comments
   -------------------------------------------------------------------------- *)

let test_flow_list_inline_comment () =
  let fields = frontmatter_fields "---\nlist: [a # comment]\n---\n" in
  check_field "inline comment strips to single item" fields "list"
    (Ast.Yaml_list [ Ast.Yaml_string "a" ])

let test_flow_list_comment_only () =
  let fields = frontmatter_fields "---\nlist: [# comment]\n---\n" in
  check_field "comment-only list is empty" fields "list" (Ast.Yaml_list [])

let test_flow_list_comment_after_comma () =
  let fields = frontmatter_fields "---\nlist: [a, # comment]\n---\n" in
  check_field "comment after comma strips trailing" fields "list"
    (Ast.Yaml_list [ Ast.Yaml_string "a" ])

let test_flow_list_comment_before_item () =
  let fields = frontmatter_fields "---\nlist: [# comment, null]\n---\n" in
  check_field "leading comment consumes rest of flow" fields "list"
    (Ast.Yaml_list [])

let test_flow_object_inline_comment () =
  let fields = frontmatter_fields "---\nobj: {a: 1 # comment}\n---\n" in
  check_field "inline comment in flow object" fields "obj"
    (Ast.Yaml_object [ ("a", Ast.Yaml_number "1") ])

let test_flow_object_comment_only () =
  let fields = frontmatter_fields "---\nobj: {# comment}\n---\n" in
  check_field "comment-only flow object is empty" fields "obj"
    (Ast.Yaml_object [])

let test_flow_object_comment_after_comma () =
  let fields = frontmatter_fields "---\nobj: {a: 1, # comment}\n---\n" in
  check_field "comment after comma strips trailing" fields "obj"
    (Ast.Yaml_object [ ("a", Ast.Yaml_number "1") ])

let test_flow_object_comment_before_field () =
  let fields = frontmatter_fields "---\nobj: {# comment, a: 1}\n---\n" in
  check_field "leading comment consumes rest of flow" fields "obj"
    (Ast.Yaml_object [])

let test_flow_list_comment_inside_object_item () =
  let fields = frontmatter_fields "---\nlist: [{a: 1 # comment}]\n---\n" in
  check_field "comment inside nested object" fields "list"
    (Ast.Yaml_list [ Ast.Yaml_object [ ("a", Ast.Yaml_number "1") ] ])

let test_flow_object_comment_inside_list_value () =
  let fields = frontmatter_fields "---\nobj: {a: [1 # comment]}\n---\n" in
  check_field "comment inside nested list" fields "obj"
    (Ast.Yaml_object [ ("a", Ast.Yaml_list [ Ast.Yaml_number "1" ]) ])

(* --------------------------------------------------------------------------
   Flow object keys
   -------------------------------------------------------------------------- *)

let test_flow_object_rejects_empty_quoted_key () =
  expect_error "---\nobj: {\"\": 1}\n---\n"

let test_flow_object_rejects_empty_single_quoted_key () =
  expect_error "---\nobj: {'' : 1}\n---\n"

let test_flow_object_rejects_key_with_space () =
  expect_error "---\nobj: {a b: 1}\n---\n"

let test_flow_object_rejects_key_with_unquoted_colon () =
  expect_error "---\nobj: {a:b: 1}\n---\n"

let test_flow_object_rejects_key_starting_with_bracket () =
  expect_error "---\nobj: {a]: 1}\n---\n"

(* --------------------------------------------------------------------------
   Block collections
   -------------------------------------------------------------------------- *)

let test_block_list_empty_is_list () =
  let fields = frontmatter_fields "---\ntags:\n---\n" in
  check_field "empty block list is Yaml_list" fields "tags" (Ast.Yaml_list [])

let test_block_list_nested_item () =
  let fields =
    frontmatter_fields "---\nitems:\n  - a\n    - nested\n  - b\n---\n"
  in
  check_field "nested list under item" fields "items"
    (Ast.Yaml_list
       [
         Ast.Yaml_list [ Ast.Yaml_string "a"; Ast.Yaml_string "nested" ];
         Ast.Yaml_string "b";
       ])

let test_block_list_deeply_nested () =
  let fields =
    frontmatter_fields "---\nitems:\n  - a\n    - b\n      - c\n---\n"
  in
  check_field "deeply nested list" fields "items"
    (Ast.Yaml_list
       [
         Ast.Yaml_list
           [
             Ast.Yaml_string "a";
             Ast.Yaml_list [ Ast.Yaml_string "b"; Ast.Yaml_string "c" ];
           ];
       ])

let test_block_object_multiline_plain_scalar () =
  let fields = frontmatter_fields "---\nkey: value\n  continuation\n---\n" in
  check_field "multiline plain scalar" fields "key"
    (Ast.Yaml_string "value continuation")

let test_block_object_multiline_quoted_scalar () =
  (* YAML normalizes physical line breaks inside double-quoted scalars to
     spaces and folds continuation indentation. *)
  let fields =
    frontmatter_fields "---\nkey: \"value\n  continuation\"\n---\n"
  in
  check_field "multiline quoted scalar" fields "key"
    (Ast.Yaml_string "value continuation")

(* --------------------------------------------------------------------------
   Multiline flow collections across frontmatter lines
   -------------------------------------------------------------------------- *)

let test_multiline_flow_list () =
  let fields = frontmatter_fields "---\nitems: [a,\n  b]\n---\n" in
  check_field "multiline flow list" fields "items"
    (Ast.Yaml_list [ Ast.Yaml_string "a"; Ast.Yaml_string "b" ])

let test_multiline_flow_object () =
  let fields = frontmatter_fields "---\nmeta: {a: 1,\n  b: 2}\n---\n" in
  check_field "multiline flow object" fields "meta"
    (Ast.Yaml_object
       [ ("a", Ast.Yaml_number "1"); ("b", Ast.Yaml_number "2") ])

(* --------------------------------------------------------------------------
   Malformed / unbalanced flow collections
   -------------------------------------------------------------------------- *)

let test_flow_object_rejects_unbalanced_list_value () =
  expect_error "---\nobj: {a: [b}\n---\n"

let test_flow_object_rejects_unbalanced_object_value () =
  expect_error "---\nobj: {a: {b]\n---\n"

let test_flow_list_rejects_unbalanced_nested_list () =
  expect_error "---\nlist: [[a]\n---\n"

let test_flow_list_rejects_unbalanced_nested_object () =
  expect_error "---\nlist: [{a: b]\n---\n"

let test_flow_object_rejects_unterminated () =
  expect_error "---\nobj: {a: 1\n---\n"

let test_flow_list_rejects_unterminated () =
  expect_error "---\nlist: [a, b\n---\n"

let test_flow_object_rejects_extra_closing_brace () =
  expect_error "---\nobj: {a: 1}}\n---\n"

let test_flow_list_rejects_extra_closing_bracket () =
  expect_error "---\nlist: [a]]\n---\n"

let test_flow_list_rejects_lonely_open_bracket () =
  (* `[` as a list item is only valid when quoted. *)
  expect_error "---\nlist: [[ ]\n---\n"

let test_flow_object_rejects_lonely_open_brace () =
  expect_error "---\nobj: {a: { }\n---\n"

(* --------------------------------------------------------------------------
   Date validation
   -------------------------------------------------------------------------- *)

let test_flow_list_rejects_invalid_date () =
  let fields = frontmatter_fields "---\nlist: [2026-13-01]\n---\n" in
  check_field "invalid month is string" fields "list"
    (Ast.Yaml_list [ Ast.Yaml_string "2026-13-01" ])

let test_flow_object_rejects_invalid_date () =
  let fields = frontmatter_fields "---\nobj: {d: 2026-00-01}\n---\n" in
  check_field "invalid day is string" fields "obj"
    (Ast.Yaml_object [ ("d", Ast.Yaml_string "2026-00-01") ])

(* --------------------------------------------------------------------------
   Block object key edge cases
   -------------------------------------------------------------------------- *)

let test_block_object_rejects_unquoted_colon_in_key () =
  expect_error "---\na:b: value\n---\n"

(* --------------------------------------------------------------------------
   Tab indentation in block collections (YAML forbids tabs for indentation)
   -------------------------------------------------------------------------- *)

let test_block_object_rejects_tab_indent () =
  expect_error "---\na:\n\tb: 1\n---\n"

let test_block_list_rejects_tab_indent () =
  expect_error "---\ntags:\n\t- a\n---\n"

let () =
  Alcotest.run "red_parser_17"
    [
      ( "flow_comments",
        [
          Alcotest.test_case "list_inline_comment" `Quick
            test_flow_list_inline_comment;
          Alcotest.test_case "list_comment_only" `Quick
            test_flow_list_comment_only;
          Alcotest.test_case "list_comment_after_comma" `Quick
            test_flow_list_comment_after_comma;
          Alcotest.test_case "list_comment_before_item" `Quick
            test_flow_list_comment_before_item;
          Alcotest.test_case "object_inline_comment" `Quick
            test_flow_object_inline_comment;
          Alcotest.test_case "object_comment_only" `Quick
            test_flow_object_comment_only;
          Alcotest.test_case "object_comment_after_comma" `Quick
            test_flow_object_comment_after_comma;
          Alcotest.test_case "object_comment_before_field" `Quick
            test_flow_object_comment_before_field;
          Alcotest.test_case "comment_inside_object_item" `Quick
            test_flow_list_comment_inside_object_item;
          Alcotest.test_case "comment_inside_list_value" `Quick
            test_flow_object_comment_inside_list_value;
        ] );
      ( "flow_object_keys",
        [
          Alcotest.test_case "rejects_empty_quoted_key" `Quick
            test_flow_object_rejects_empty_quoted_key;
          Alcotest.test_case "rejects_empty_single_quoted_key" `Quick
            test_flow_object_rejects_empty_single_quoted_key;
          Alcotest.test_case "rejects_key_with_space" `Quick
            test_flow_object_rejects_key_with_space;
          Alcotest.test_case "rejects_unquoted_colon_key" `Quick
            test_flow_object_rejects_key_with_unquoted_colon;
          Alcotest.test_case "rejects_key_starting_with_bracket" `Quick
            test_flow_object_rejects_key_starting_with_bracket;
        ] );
      ( "block_collections",
        [
          Alcotest.test_case "empty_list_is_list" `Quick
            test_block_list_empty_is_list;
          Alcotest.test_case "nested_list_item" `Quick
            test_block_list_nested_item;
          Alcotest.test_case "deeply_nested_list" `Quick
            test_block_list_deeply_nested;
          Alcotest.test_case "multiline_plain_scalar" `Quick
            test_block_object_multiline_plain_scalar;
          Alcotest.test_case "multiline_quoted_scalar" `Quick
            test_block_object_multiline_quoted_scalar;
        ] );
      ( "multiline_flow",
        [
          Alcotest.test_case "multiline_flow_list" `Quick
            test_multiline_flow_list;
          Alcotest.test_case "multiline_flow_object" `Quick
            test_multiline_flow_object;
        ] );
      ( "unbalanced_flow",
        [
          Alcotest.test_case "object_unbalanced_list_value" `Quick
            test_flow_object_rejects_unbalanced_list_value;
          Alcotest.test_case "object_unbalanced_object_value" `Quick
            test_flow_object_rejects_unbalanced_object_value;
          Alcotest.test_case "list_unbalanced_nested_list" `Quick
            test_flow_list_rejects_unbalanced_nested_list;
          Alcotest.test_case "list_unbalanced_nested_object" `Quick
            test_flow_list_rejects_unbalanced_nested_object;
          Alcotest.test_case "object_unterminated" `Quick
            test_flow_object_rejects_unterminated;
          Alcotest.test_case "list_unterminated" `Quick
            test_flow_list_rejects_unterminated;
          Alcotest.test_case "object_extra_closing_brace" `Quick
            test_flow_object_rejects_extra_closing_brace;
          Alcotest.test_case "list_extra_closing_bracket" `Quick
            test_flow_list_rejects_extra_closing_bracket;
          Alcotest.test_case "list_lonely_open_bracket" `Quick
            test_flow_list_rejects_lonely_open_bracket;
          Alcotest.test_case "object_lonely_open_brace" `Quick
            test_flow_object_rejects_lonely_open_brace;
        ] );
      ( "date_validation",
        [
          Alcotest.test_case "list_invalid_date" `Quick
            test_flow_list_rejects_invalid_date;
          Alcotest.test_case "object_invalid_date" `Quick
            test_flow_object_rejects_invalid_date;
        ] );
      ( "block_object_keys",
        [
          Alcotest.test_case "rejects_unquoted_colon_key" `Quick
            test_block_object_rejects_unquoted_colon_in_key;
        ] );
      ( "tab_indentation",
        [
          Alcotest.test_case "object_rejects_tab_indent" `Quick
            test_block_object_rejects_tab_indent;
          Alcotest.test_case "list_rejects_tab_indent" `Quick
            test_block_list_rejects_tab_indent;
        ] );
    ]
