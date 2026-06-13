open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let paragraph source =
  match (parse_ok source).Ast.blocks with
  | [ { Ast.value = Paragraph inlines; _ } ] -> inlines
  | _ -> Alcotest.fail "expected a single paragraph"

let test_pure_numeric_tag_stays_literal () =
  (* Obsidian tags cannot be all numbers. *)
  match paragraph "#123\n" with
  | [ { Ast.value = Text "#123"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #123 to stay literal text"

let test_single_digit_tag_stays_literal () =
  match paragraph "#1\n" with
  | [ { Ast.value = Text "#1"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #1 to stay literal text"

let test_zero_tag_stays_literal () =
  match paragraph "#0\n" with
  | [ { Ast.value = Text "#0"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #0 to stay literal text"

let test_long_numeric_tag_stays_literal () =
  match paragraph "#1234567890\n" with
  | [ { Ast.value = Text "#1234567890"; _ } ] -> ()
  | _ -> Alcotest.fail "expected a long numeric tag to stay literal text"

let test_leading_hyphen_tag_stays_literal () =
  (* Obsidian tags must start with a letter or number, not a hyphen. *)
  match paragraph "#-hello\n" with
  | [ { Ast.value = Text "#-hello"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #-hello to stay literal text"

let test_only_hyphens_tag_stays_literal () =
  match paragraph "#---\n" with
  | [ { Ast.value = Text "#---"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #--- to stay literal text"

let test_leading_slash_tag_stays_literal () =
  (* A tag cannot begin with a slash. *)
  match paragraph "#/hello\n" with
  | [ { Ast.value = Text "#/hello"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #/hello to stay literal text"

let test_lone_slash_tag_stays_literal () =
  match paragraph "#/\n" with
  | [ { Ast.value = Text "#/"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #/ to stay literal text"

let test_only_slashes_tag_stays_literal () =
  match paragraph "#//\n" with
  | [ { Ast.value = Text "#//"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #// to stay literal text"

let test_leading_double_slash_tag_stays_literal () =
  match paragraph "#//a\n" with
  | [ { Ast.value = Text "#//a"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #//a to stay literal text"

let test_trailing_slash_is_not_part_of_tag () =
  (* Obsidian tags cannot end with a slash. *)
  match paragraph "#hello/\n" with
  | [ { Ast.value = Tag "hello"; _ }; { Ast.value = Text "/"; _ } ] -> ()
  | _ -> Alcotest.fail "expected trailing slash to remain outside the tag"

let test_trailing_slash_in_nested_tag () =
  match paragraph "#a/b/\n" with
  | [ { Ast.value = Tag "a/b"; _ }; { Ast.value = Text "/"; _ } ] -> ()
  | _ -> Alcotest.fail "expected nested tag to stop before trailing slash"

let test_deep_trailing_slash_in_nested_tag () =
  match paragraph "#a/b/c/\n" with
  | [ { Ast.value = Tag "a/b/c"; _ }; { Ast.value = Text "/"; _ } ] -> ()
  | _ -> Alcotest.fail "expected deeply nested tag to stop before trailing slash"

let test_consecutive_slashes_break_tag () =
  (* Nested tags cannot contain empty segments. *)
  match paragraph "#a//b\n" with
  | [ { Ast.value = Tag "a"; _ }; { Ast.value = Text "//b"; _ } ] -> ()
  | _ -> Alcotest.fail "expected consecutive slashes to terminate the tag"

let test_consecutive_slashes_after_valid_segment () =
  match paragraph "#a/b//c\n" with
  | [ { Ast.value = Tag "a/b"; _ }; { Ast.value = Text "//c"; _ } ] -> ()
  | _ -> Alcotest.fail "expected empty segment to terminate the tag"

let test_trailing_double_slash_breaks_tag () =
  match paragraph "#a//\n" with
  | [ { Ast.value = Tag "a"; _ }; { Ast.value = Text "//"; _ } ] -> ()
  | _ -> Alcotest.fail "expected trailing double slash to remain outside the tag"

let test_unicode_tag_is_preserved () =
  (* Tags should support Unicode letters/numbers. *)
  match paragraph "#täg\n" with
  | [ { Ast.value = Tag "täg"; _ } ] -> ()
  | _ -> Alcotest.fail "expected Unicode tag to be preserved"

let test_unicode_word_boundary_keeps_tag_literal () =
  (* A Unicode letter before # should prevent tag recognition. *)
  match paragraph "é#tag\n" with
  | [ { Ast.value = Text "é#tag"; _ } ] -> ()
  | _ -> Alcotest.fail "expected é#tag to stay literal text"

let test_cjk_word_boundary_keeps_tag_literal () =
  match paragraph "字#tag\n" with
  | [ { Ast.value = Text "字#tag"; _ } ] -> ()
  | _ -> Alcotest.fail "expected 字#tag to stay literal text"

let test_adjacent_tags_without_separator () =
  (* #a#b should produce two distinct tags. *)
  match paragraph "#a#b\n" with
  | [ { Ast.value = Tag "a"; _ }; { Ast.value = Tag "b"; _ } ] -> ()
  | _ -> Alcotest.fail "expected #a#b to parse as two adjacent tags"

let test_escaped_slash_is_part_of_tag () =
  (* A backslash-escaped slash inside a tag should still form a nested tag. *)
  match paragraph "#tag\\/sub\n" with
  | [ { Ast.value = Tag "tag/sub"; _ } ] -> ()
  | _ -> Alcotest.fail "expected backslash-escaped slash to stay inside the tag"

let test_escaped_underscore_is_part_of_tag () =
  match paragraph "#tag\\_sub\n" with
  | [ { Ast.value = Tag "tag_sub"; _ } ] -> ()
  | _ -> Alcotest.fail "expected backslash-escaped underscore to stay inside the tag"

let test_escaped_hyphen_is_part_of_tag () =
  match paragraph "#tag\\-sub\n" with
  | [ { Ast.value = Tag "tag-sub"; _ } ] -> ()
  | _ -> Alcotest.fail "expected backslash-escaped hyphen to stay inside the tag"

let () =
  Alcotest.run "red_parser_09"
    [
      ( "numeric and symbol-leading tags",
        [
          Alcotest.test_case "pure numeric tag stays literal" `Quick test_pure_numeric_tag_stays_literal;
          Alcotest.test_case "single digit tag stays literal" `Quick test_single_digit_tag_stays_literal;
          Alcotest.test_case "zero tag stays literal" `Quick test_zero_tag_stays_literal;
          Alcotest.test_case "long numeric tag stays literal" `Quick test_long_numeric_tag_stays_literal;
          Alcotest.test_case "leading hyphen tag stays literal" `Quick test_leading_hyphen_tag_stays_literal;
          Alcotest.test_case "only hyphens tag stays literal" `Quick test_only_hyphens_tag_stays_literal;
          Alcotest.test_case "leading slash tag stays literal" `Quick test_leading_slash_tag_stays_literal;
          Alcotest.test_case "lone slash tag stays literal" `Quick test_lone_slash_tag_stays_literal;
          Alcotest.test_case "only slashes tag stays literal" `Quick test_only_slashes_tag_stays_literal;
          Alcotest.test_case "leading double slash tag stays literal" `Quick test_leading_double_slash_tag_stays_literal;
        ] );
      ( "slash rules",
        [
          Alcotest.test_case "trailing slash is not part of tag" `Quick test_trailing_slash_is_not_part_of_tag;
          Alcotest.test_case "trailing slash in nested tag" `Quick test_trailing_slash_in_nested_tag;
          Alcotest.test_case "deep trailing slash in nested tag" `Quick test_deep_trailing_slash_in_nested_tag;
          Alcotest.test_case "consecutive slashes break tag" `Quick test_consecutive_slashes_break_tag;
          Alcotest.test_case "consecutive slashes after valid segment" `Quick test_consecutive_slashes_after_valid_segment;
          Alcotest.test_case "trailing double slash breaks tag" `Quick test_trailing_double_slash_breaks_tag;
        ] );
      ( "unicode and boundaries",
        [
          Alcotest.test_case "unicode tag is preserved" `Quick test_unicode_tag_is_preserved;
          Alcotest.test_case "unicode word boundary keeps tag literal" `Quick test_unicode_word_boundary_keeps_tag_literal;
          Alcotest.test_case "CJK word boundary keeps tag literal" `Quick test_cjk_word_boundary_keeps_tag_literal;
          Alcotest.test_case "adjacent tags without separator" `Quick test_adjacent_tags_without_separator;
          Alcotest.test_case "escaped slash is part of tag" `Quick test_escaped_slash_is_part_of_tag;
          Alcotest.test_case "escaped underscore is part of tag" `Quick test_escaped_underscore_is_part_of_tag;
          Alcotest.test_case "escaped hyphen is part of tag" `Quick test_escaped_hyphen_is_part_of_tag;
        ] );
    ]
