open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let paragraph source =
  match (parse_ok source).Ast.blocks with
  | [ { Ast.value = Ast.Paragraph inlines; _ } ] -> inlines
  | _ -> Alcotest.fail "expected a single paragraph"

let find_wikilink source =
  match
    List.find_opt
      (fun (i : Ast.inline) ->
        match i.Ast.value with Ast.Wikilink _ -> true | _ -> false)
      (paragraph source)
  with
  | Some { Ast.value = Ast.Wikilink link; _ } -> link
  | _ -> Alcotest.fail "expected a wikilink inline"

let find_embed source =
  match
    List.find_opt
      (fun (i : Ast.inline) ->
        match i.Ast.value with Ast.Embed _ -> true | _ -> false)
      (paragraph source)
  with
  | Some { Ast.value = Ast.Embed link; _ } -> link
  | _ -> Alcotest.fail "expected an embed inline"

let is_literal source expected =
  match paragraph source with
  | [ { Ast.value = Ast.Text text; _ } ] ->
      Alcotest.(check string) "literal text" expected text
  | _ -> Alcotest.fail "expected literal text"

(* Escaped pipe should be part of the target, not an alias delimiter. *)
let test_escaped_pipe_in_target () =
  let link = find_wikilink "[[A\\|B]]\n" in
  Alcotest.(check string) "target" "A|B" link.Ast.target;
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected no alias")

(* Escaped closing bracket should become part of the target. *)
let test_escaped_bracket_in_target () =
  let link = find_wikilink "[[A\\]B]]\n" in
  Alcotest.(check string) "target" "A]B" link.Ast.target;
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected no alias")

(* An escaped pipe and an unescaped alias delimiter must both be handled. *)
let test_escaped_pipe_and_alias () =
  let link = find_wikilink "[[A\\|B|C]]\n" in
  Alcotest.(check string) "target" "A|B" link.Ast.target;
  (match link.Ast.alias with
  | Some [ { Ast.value = Ast.Text "C"; _ } ] -> ()
  | _ -> Alcotest.fail "expected alias C")

(* Escaped hash should become part of the target, not a heading delimiter. *)
let test_escaped_hash_in_target () =
  let link = find_wikilink "[[A\\#B]]\n" in
  Alcotest.(check string) "target" "A#B" link.Ast.target;
  Alcotest.(check (option string)) "heading" None link.Ast.heading

(* Unescaped nested brackets in the target part should keep the source literal. *)
let test_nested_brackets_in_target_literal () =
  is_literal "[[A [[B]]]]\n" "[[A [[B]]]]"

(* Emphasis around a wikilink whose alias contains a nested wikilink. *)
let test_emphasis_around_nested_alias () =
  let inlines = paragraph "*[[A|[[B]]]]*\n" in
  match inlines with
  | [ { Ast.value = Ast.Strong [ { Ast.value = Ast.Wikilink link; _ } ]; _ } ] ->
      Alcotest.(check string) "target" "A" link.Ast.target;
      (match link.Ast.alias with
      | Some [ { Ast.value = Ast.Wikilink { Ast.target = "B"; _ }; _ } ] -> ()
      | _ -> Alcotest.fail "expected alias containing nested wikilink")
  | _ -> Alcotest.fail "expected strong wrapping nested wikilink"

(* Block references should not contain whitespace. *)
let test_block_ref_rejects_spaces () =
  is_literal "[[A#^block id]]\n" "[[A#^block id]]"

(* Heading text should be trimmed of surrounding whitespace. *)
let test_heading_trims_whitespace () =
  let link = find_wikilink "[[A#  Heading  ]]\n" in
  Alcotest.(check string) "target" "A" link.Ast.target;
  Alcotest.(check (option string)) "heading" (Some "Heading") link.Ast.heading

(* Target should be trimmed of surrounding whitespace. *)
let test_target_trims_whitespace () =
  let link = find_wikilink "[[  Note  ]]\n" in
  Alcotest.(check string) "target" "Note" link.Ast.target

(* Alias should be trimmed of surrounding whitespace. *)
let test_alias_trims_whitespace () =
  let link = find_wikilink "[[A|  Alias  ]]\n" in
  (match link.Ast.alias with
  | Some [ { Ast.value = Ast.Text "Alias"; _ } ] -> ()
  | _ -> Alcotest.fail "expected trimmed alias text")

(* Alias that is only whitespace should fall back to the target. *)
let test_alias_whitespace_only_uses_target () =
  let link = find_wikilink "[[A|   ]]\n" in
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected whitespace-only alias to be dropped")

(* Heading that is only whitespace should make the wikilink literal. *)
let test_heading_whitespace_only_literal () =
  is_literal "[[A#   ]]\n" "[[A#   ]]"

(* Block ref that is only whitespace should make the wikilink literal. *)
let test_block_ref_whitespace_only_literal () =
  is_literal "[[A#^   ]]\n" "[[A#^   ]]"

(* Escaped pipe inside a heading fragment should unescape. *)
let test_escaped_pipe_in_heading () =
  let link = find_wikilink "[[A#h\\|1]]\n" in
  Alcotest.(check (option string)) "heading" (Some "h|1") link.Ast.heading

(* Escaped pipe inside a block reference should unescape. *)
let test_escaped_pipe_in_block_ref () =
  let link = find_wikilink "[[A#^b\\|1]]\n" in
  Alcotest.(check (option string)) "block" (Some "b|1") link.Ast.block

(* Empty alias should fall back to the target, not become an empty inline list. *)
let test_empty_alias_uses_target () =
  let link = find_wikilink "[[A|]]\n" in
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected empty alias to be dropped")

(* Empty embed alias should fall back to the target. *)
let test_embed_empty_alias_uses_target () =
  let link = find_embed "![[A|]]\n" in
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected empty embed alias to be dropped")

(* A whitespace-only target with an alias should stay literal. *)
let test_whitespace_target_with_alias_literal () =
  is_literal "[[  |Alias]]\n" "[[  |Alias]]"

(* Block reference with spaces and an alias should stay literal. *)
let test_block_ref_with_spaces_and_alias_literal () =
  is_literal "[[A#^block id|Alias]]\n" "[[A#^block id|Alias]]"

(* Empty alias on a heading wikilink should be dropped. *)
let test_heading_empty_alias_dropped () =
  let link = find_wikilink "[[A#Heading|]]\n" in
  Alcotest.(check (option string)) "heading" (Some "Heading") link.Ast.heading;
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected empty alias to be dropped")

(* Empty alias on a block-ref wikilink should be dropped. *)
let test_block_ref_empty_alias_dropped () =
  let link = find_wikilink "[[A#^block|]]\n" in
  Alcotest.(check (option string)) "block" (Some "block") link.Ast.block;
  (match link.Ast.alias with
  | None -> ()
  | _ -> Alcotest.fail "expected empty alias to be dropped")

let () =
  Alcotest.run "red_parser_02"
    [
      ( "wikilink_aliases_pipes_nested",
        [
          Alcotest.test_case "escaped_pipe_in_target" `Quick
            test_escaped_pipe_in_target;
          Alcotest.test_case "escaped_bracket_in_target" `Quick
            test_escaped_bracket_in_target;
          Alcotest.test_case "escaped_pipe_and_alias" `Quick
            test_escaped_pipe_and_alias;
          Alcotest.test_case "escaped_hash_in_target" `Quick
            test_escaped_hash_in_target;
          Alcotest.test_case "nested_brackets_in_target_literal" `Quick
            test_nested_brackets_in_target_literal;
          Alcotest.test_case "emphasis_around_nested_alias" `Quick
            test_emphasis_around_nested_alias;
          Alcotest.test_case "block_ref_rejects_spaces" `Quick
            test_block_ref_rejects_spaces;
          Alcotest.test_case "heading_trims_whitespace" `Quick
            test_heading_trims_whitespace;
          Alcotest.test_case "target_trims_whitespace" `Quick
            test_target_trims_whitespace;
          Alcotest.test_case "alias_trims_whitespace" `Quick
            test_alias_trims_whitespace;
          Alcotest.test_case "alias_whitespace_only_uses_target" `Quick
            test_alias_whitespace_only_uses_target;
          Alcotest.test_case "heading_whitespace_only_literal" `Quick
            test_heading_whitespace_only_literal;
          Alcotest.test_case "block_ref_whitespace_only_literal" `Quick
            test_block_ref_whitespace_only_literal;
          Alcotest.test_case "escaped_pipe_in_heading" `Quick
            test_escaped_pipe_in_heading;
          Alcotest.test_case "escaped_pipe_in_block_ref" `Quick
            test_escaped_pipe_in_block_ref;
          Alcotest.test_case "empty_alias_uses_target" `Quick
            test_empty_alias_uses_target;
          Alcotest.test_case "embed_empty_alias_uses_target" `Quick
            test_embed_empty_alias_uses_target;
          Alcotest.test_case "whitespace_target_with_alias_literal" `Quick
            test_whitespace_target_with_alias_literal;
          Alcotest.test_case "block_ref_with_spaces_and_alias_literal" `Quick
            test_block_ref_with_spaces_and_alias_literal;
          Alcotest.test_case "heading_empty_alias_dropped" `Quick
            test_heading_empty_alias_dropped;
          Alcotest.test_case "block_ref_empty_alias_dropped" `Quick
            test_block_ref_empty_alias_dropped;
        ] );
    ]
