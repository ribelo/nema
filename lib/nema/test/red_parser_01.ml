open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let inlines_of source =
  match parse_ok source with
  | { Ast.blocks = [ { value = Paragraph inlines; _ } ]; _ } -> inlines
  | _ -> Alcotest.fail "expected single paragraph"

let first_wikilink source =
  match
    List.find_opt
      (fun (i : Ast.inline) -> match i.value with Wikilink _ -> true | _ -> false)
      (inlines_of source)
  with
  | Some { value = Wikilink link; _ } -> link
  | _ -> Alcotest.fail "expected a wikilink"

let first_embed source =
  match
    List.find_opt
      (fun (i : Ast.inline) -> match i.value with Embed _ -> true | _ -> false)
      (inlines_of source)
  with
  | Some { value = Embed link; _ } -> link
  | _ -> Alcotest.fail "expected an embed"

let is_literal source expected_text =
  match inlines_of source with
  | [ { value = Text text; _ } ] -> Alcotest.(check string) "literal text" expected_text text
  | inlines -> Alcotest.failf "expected single literal text, got %d inlines" (List.length inlines)

let alias_string link =
  match link.Ast.alias with
  | None -> None
  | Some inlines ->
      Some
        (String.concat ""
           (List.map
              (fun (i : Ast.inline) ->
                match i.value with Text t -> t | _ -> Alcotest.fail "expected plain-text alias")
              inlines))

(* Empty or whitespace-only bodies should stay literal. *)

let test_empty_wikilink_is_literal () = is_literal "[[]]" "[[]]"

let test_whitespace_only_wikilink_is_literal () =
  is_literal "[[ ]]" "[[ ]]"

let test_empty_embed_is_literal () =
  is_literal "![[]]" "![[]]"

let test_whitespace_only_embed_is_literal () =
  is_literal "![[ ]]" "![[ ]]"

let test_empty_alias_is_literal () =
  is_literal "[[A|]]" "[[A|]]"

let test_empty_embed_alias_is_literal () =
  is_literal "![[A|]]" "![[A|]]"

let test_whitespace_target_with_alias_is_literal () =
  is_literal "[[ |alias]]" "[[ |alias]]"

(* Escaped delimiters inside targets should not split the link. *)

let test_escaped_pipe_in_target () =
  let link = first_wikilink "[[A\\|B]]" in
  Alcotest.(check string) "target" "A|B" link.target;
  Alcotest.(check (option string)) "heading" None link.heading;
  Alcotest.(check (option string)) "alias" None (alias_string link)

let test_escaped_hash_in_target () =
  let link = first_wikilink "[[A\\#B]]" in
  Alcotest.(check string) "target" "A#B" link.target;
  Alcotest.(check (option string)) "heading" None link.heading

let test_escaped_bracket_in_target () =
  let link = first_wikilink "[[A\\]B]]" in
  Alcotest.(check string) "target" "A]B" link.target

let test_escaped_pipe_in_embed_target () =
  let link = first_embed "![[A\\|B]]" in
  Alcotest.(check string) "target" "A|B" link.target;
  Alcotest.(check (option string)) "alias" None (alias_string link)

let test_escaped_hash_in_embed_target () =
  let link = first_embed "![[A\\#B]]" in
  Alcotest.(check string) "target" "A#B" link.target;
  Alcotest.(check (option string)) "heading" None link.heading

let test_escaped_multiple_pipes_in_target () =
  let link = first_wikilink "[[A\\|B\\|C]]" in
  Alcotest.(check string) "target" "A|B|C" link.target;
  Alcotest.(check (option string)) "alias" None (alias_string link)

let test_escaped_multiple_hashes_in_target () =
  let link = first_wikilink "[[A\\#B\\#C]]" in
  Alcotest.(check string) "target" "A#B#C" link.target;
  Alcotest.(check (option string)) "heading" None link.heading

let test_double_backslash_before_separator () =
  let link = first_wikilink "[[A\\\\|B]]" in
  Alcotest.(check string) "target" "A\\" link.target;
  Alcotest.(check (option string)) "alias" (Some "B") (alias_string link)

let test_escaped_pipe_at_end_of_target () =
  let link = first_wikilink "[[A\\|]]" in
  Alcotest.(check string) "target" "A|" link.target;
  Alcotest.(check (option string)) "alias" None (alias_string link)

let test_escaped_hash_at_end_of_target () =
  let link = first_wikilink "[[A\\#]]" in
  Alcotest.(check string) "target" "A#" link.target;
  Alcotest.(check (option string)) "heading" None link.heading

let test_escaped_bracket_at_end_of_target () =
  let link = first_wikilink "[[A\\]]]" in
  Alcotest.(check string) "target" "A]" link.target

let test_triple_backslash_escaped_pipe () =
  let link = first_wikilink "[[A\\\\\\|B]]" in
  Alcotest.(check string) "target" "A\\|" link.target;
  Alcotest.(check (option string)) "alias" None (alias_string link)

(* Escaped delimiters inside headings and blocks should be unescaped. *)

let test_escaped_pipe_in_heading () =
  let link = first_wikilink "[[A#B\\|C]]" in
  Alcotest.(check string) "target" "A" link.target;
  Alcotest.(check (option string)) "heading" (Some "B|C") link.heading

let test_escaped_hash_in_heading () =
  let link = first_wikilink "[[A#B\\#C]]" in
  Alcotest.(check string) "target" "A" link.target;
  Alcotest.(check (option string)) "heading" (Some "B#C") link.heading

let test_escaped_pipe_in_block () =
  let link = first_wikilink "[[A#^\\|B]]" in
  Alcotest.(check string) "target" "A" link.target;
  Alcotest.(check (option string)) "block" (Some "|B") link.block

let test_escaped_pipe_at_end_of_heading () =
  let link = first_wikilink "[[A#B\\|]]" in
  Alcotest.(check string) "target" "A" link.target;
  Alcotest.(check (option string)) "heading" (Some "B|") link.heading;
  Alcotest.(check (option string)) "alias" None (alias_string link)

let test_escaped_pipe_at_end_of_block () =
  let link = first_wikilink "[[A#^B\\|]]" in
  Alcotest.(check string) "target" "A" link.target;
  Alcotest.(check (option string)) "block" (Some "B|") link.block;
  Alcotest.(check (option string)) "alias" None (alias_string link)

(* Leading/trailing whitespace around targets, headings and blocks should be trimmed. *)

let test_wikilink_target_trimmed () =
  let link = first_wikilink "[[ A ]]" in
  Alcotest.(check string) "target" "A" link.target

let test_wikilink_heading_trimmed () =
  let link = first_wikilink "[[A# H ]]" in
  Alcotest.(check string) "heading" "H" (Option.get link.heading)

let test_wikilink_block_trimmed () =
  let link = first_wikilink "[[A#^ B ]]" in
  Alcotest.(check string) "block" "B" (Option.get link.block)

(* Invalid block syntax. *)

let test_block_with_hash_is_literal () =
  is_literal "[[A#^B#C]]" "[[A#^B#C]]"

(* Wikilinks must not span line boundaries. *)

let test_newline_in_wikilink_is_literal () =
  is_literal "[[A\nB]]" "[[A\nB]]"

let test_crlf_in_wikilink_is_literal () =
  is_literal "[[A\r\nB]]" "[[A\r\nB]]"

let () =
  Alcotest.run "red_parser_01"
    [
      ( "empty_or_whitespace",
        [
          Alcotest.test_case "empty wikilink is literal" `Quick test_empty_wikilink_is_literal;
          Alcotest.test_case "whitespace wikilink is literal" `Quick
            test_whitespace_only_wikilink_is_literal;
          Alcotest.test_case "empty embed is literal" `Quick test_empty_embed_is_literal;
          Alcotest.test_case "whitespace embed is literal" `Quick
            test_whitespace_only_embed_is_literal;
          Alcotest.test_case "empty alias is literal" `Quick test_empty_alias_is_literal;
          Alcotest.test_case "empty embed alias is literal" `Quick
            test_empty_embed_alias_is_literal;
          Alcotest.test_case "whitespace target with alias is literal" `Quick
            test_whitespace_target_with_alias_is_literal;
        ] );
      ( "escaped_delimiters",
        [
          Alcotest.test_case "escaped pipe in target" `Quick test_escaped_pipe_in_target;
          Alcotest.test_case "escaped hash in target" `Quick test_escaped_hash_in_target;
          Alcotest.test_case "escaped bracket in target" `Quick test_escaped_bracket_in_target;
          Alcotest.test_case "escaped pipe in embed target" `Quick
            test_escaped_pipe_in_embed_target;
          Alcotest.test_case "escaped hash in embed target" `Quick
            test_escaped_hash_in_embed_target;
          Alcotest.test_case "escaped multiple pipes" `Quick
            test_escaped_multiple_pipes_in_target;
          Alcotest.test_case "escaped multiple hashes" `Quick
            test_escaped_multiple_hashes_in_target;
          Alcotest.test_case "double backslash before separator" `Quick
            test_double_backslash_before_separator;
          Alcotest.test_case "escaped pipe at end of target" `Quick
            test_escaped_pipe_at_end_of_target;
          Alcotest.test_case "escaped hash at end of target" `Quick
            test_escaped_hash_at_end_of_target;
          Alcotest.test_case "escaped bracket at end of target" `Quick
            test_escaped_bracket_at_end_of_target;
          Alcotest.test_case "triple backslash with escaped pipe" `Quick
            test_triple_backslash_escaped_pipe;
        ] );
      ( "escaped_in_fragments",
        [
          Alcotest.test_case "escaped pipe in heading" `Quick test_escaped_pipe_in_heading;
          Alcotest.test_case "escaped hash in heading" `Quick test_escaped_hash_in_heading;
          Alcotest.test_case "escaped pipe in block" `Quick test_escaped_pipe_in_block;
          Alcotest.test_case "escaped pipe at end of heading" `Quick
            test_escaped_pipe_at_end_of_heading;
          Alcotest.test_case "escaped pipe at end of block" `Quick
            test_escaped_pipe_at_end_of_block;
        ] );
      ( "trimming",
        [
          Alcotest.test_case "target trimmed" `Quick test_wikilink_target_trimmed;
          Alcotest.test_case "heading trimmed" `Quick test_wikilink_heading_trimmed;
          Alcotest.test_case "block trimmed" `Quick test_wikilink_block_trimmed;
        ] );
      ( "invalid_fragments",
        [
          Alcotest.test_case "block with hash is literal" `Quick
            test_block_with_hash_is_literal;
        ] );
      ( "newlines",
        [
          Alcotest.test_case "newline in wikilink is literal" `Quick
            test_newline_in_wikilink_is_literal;
          Alcotest.test_case "crlf in wikilink is literal" `Quick
            test_crlf_in_wikilink_is_literal;
        ] );
    ]
