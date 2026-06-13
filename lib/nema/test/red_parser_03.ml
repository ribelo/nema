open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let only_paragraph doc =
  match doc.Ast.blocks with
  | [ { Ast.value = Ast.Paragraph inlines; _ } ] -> inlines
  | _ -> Alcotest.fail "expected a single paragraph"

(* 1. Empty embed body should stay literal, not become an embed with an empty
   target. *)
let test_empty_embed_body_is_literal () =
  let doc = parse_ok "![[]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[]]"; _ } ] -> ()
  | inlines ->
      Alcotest.failf "expected literal text, got %d inlines"
        (List.length inlines)

(* 2. An empty alias should be treated as no alias, not as an empty alias. *)
let test_embed_empty_alias_is_no_alias () =
  let doc = parse_ok "![[Note|]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "Note"; alias = None; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected embed with no alias for empty alias"

(* 3. Whitespace-only target with an alias should not parse as an embed. *)
let test_embed_whitespace_target_is_literal () =
  let doc = parse_ok "![[ |alias]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[ |alias]]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected whitespace-only target to stay literal"

(* 4. Missing target with a heading anchor should stay literal. *)
let test_embed_missing_target_with_heading_is_literal () =
  let doc = parse_ok "![[#Heading]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[#Heading]]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected missing-target embed to stay literal"

(* 5. Missing target with a block ref should stay literal. *)
let test_embed_missing_target_with_block_is_literal () =
  let doc = parse_ok "![[^block]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[^block]]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected missing-target embed to stay literal"

(* 6. Escaping the leading ! should prevent embed recognition. *)
let test_embed_escaped_bang_is_literal () =
  let doc = parse_ok "\\![[Note]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[Note]]"; _ } ] -> ()
  | inlines ->
      Alcotest.failf "expected escaped embed to stay literal, got %d inlines"
        (List.length inlines)

(* 7. A space between ! and [[ should prevent embed recognition. *)
let test_embed_space_after_bang_is_literal () =
  let doc = parse_ok "! [[Note]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "! [[Note]]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected space-after-bang to stay literal"

(* 8. Embeds should not span a newline in the target. *)
let test_embed_newline_in_target_is_literal () =
  let doc = parse_ok "![[Note\nName]]\n" in
  if
    List.exists
      (fun (i : Ast.inline) ->
        match i.Ast.value with Ast.Embed _ -> true | _ -> false)
      (only_paragraph doc)
  then Alcotest.fail "embed must not span a newline"

(* 9. Heading anchors should be trimmed. *)
let test_embed_heading_is_trimmed () =
  let doc = parse_ok "![[Note# My Heading ]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "Note"; heading = Some "My Heading"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected heading fragment to be trimmed"

(* 10. Block refs should be trimmed. *)
let test_embed_block_is_trimmed () =
  let doc = parse_ok "![[Note#^ block ]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "Note"; block = Some "block"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected block ref to be trimmed"

(* 11. Embed targets should be trimmed. *)
let test_embed_target_is_trimmed () =
  let doc = parse_ok "![[ Note ]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "Note"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected embed target to be trimmed"

(* 12. Escaped pipe in target should stay part of the target, not alias. *)
let test_embed_escaped_pipe_in_target () =
  let doc = parse_ok "![[A\\|B]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "A|B"; alias = None; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected escaped pipe to be part of target"

(* 13. Escaped closing bracket in target should stay part of the target. *)
let test_embed_escaped_bracket_in_target () =
  let doc = parse_ok "![[A\\]B]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "A]B"; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected escaped bracket to be part of target"

(* 14. Only the first # should define the heading; later # belongs to text. *)
let test_embed_heading_stops_at_second_hash () =
  let doc = parse_ok "![[Note#H1#H2]]\n" in
  match only_paragraph doc with
  | [
      { Ast.value = Ast.Embed { target = "Note"; heading = Some "H1"; _ }; _ };
      { Ast.value = Text "#H2"; _ };
    ] ->
      ()
  | _ -> Alcotest.fail "expected heading to stop at first '#' and rest to be text"

(* 15. Block id after embed should belong to the block, not be pulled out of an
   alias. *)
let test_embed_block_id_not_extracted_from_alias () =
  let doc = parse_ok "![[Note|alias ^id]]\n" in
  match only_paragraph doc with
  | [
      {
        Ast.value =
          Ast.Embed { target = "Note"; alias = Some [ { Ast.value = Text "alias ^id"; _ } ]; _ };
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected block id inside alias to stay inside alias"

(* 16. An embed with only a block-id alias should stay literal. *)
let test_embed_alias_only_block_id_is_literal () =
  let doc = parse_ok "![[Note|^id]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[Note|^id]]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected alias-only block id to stay literal"

(* 17. A reference-style image label containing an embed should not be parsed as
   an embed; it should be a plain image reference. *)
let test_embed_inside_reference_image_is_literal () =
  let doc = parse_ok "![[Note]][ref]\n\n[ref]: /url\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![[Note]][ref]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected reference image label to stay literal"

(* 18. A markdown link label containing an embed should not be parsed as an embed. *)
let test_embed_inside_markdown_link_label_is_literal () =
  let doc = parse_ok "[![[Note]]](target.md)\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "[![[Note]]](target.md)"; _ } ] -> ()
  | _ -> Alcotest.fail "expected markdown link label to stay literal"

(* 19. A doubly-banged embed should remain literal. *)
let test_double_bang_embed_is_literal () =
  let doc = parse_ok "![![[Note]]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Text "![![[Note]]]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected double-bang embed to stay literal"

(* 20. Embeds should not span a newline inside an alias. *)
let test_embed_newline_in_alias_is_literal () =
  let doc = parse_ok "![[Note|alias\ncont]]\n" in
  if
    List.exists
      (fun (i : Ast.inline) ->
        match i.Ast.value with Ast.Embed _ -> true | _ -> false)
      (only_paragraph doc)
  then Alcotest.fail "embed must not span a newline inside alias"

(* 21. Embeds should not contain a CRLF before the closing brackets. *)
let test_embed_crlf_in_target_is_literal () =
  let doc = parse_ok "![[Note\r\n]]\n" in
  if
    List.exists
      (fun (i : Ast.inline) ->
        match i.Ast.value with Ast.Embed _ -> true | _ -> false)
      (only_paragraph doc)
  then Alcotest.fail "embed must not contain a CRLF in target"

(* 22. A CommonMark image whose alt text looks like an embed should be parsed as
   an image, not as an embed followed by text. *)
let test_embed_in_image_alt_is_image () =
  let doc = parse_ok "![![[Note]]](image.png)\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Image { destination = "image.png"; alt = [ { Ast.value = Text "![[Note]]"; _ } ]; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected CommonMark image with embed-like alt text"

(* 23. A block id inside a strong-wrapped embed alias should stay in the alias. *)
let test_embed_block_id_in_strong_alias () =
  let doc = parse_ok "**![[Note|alias ^id]]**\n" in
  match doc.Ast.blocks with
  | [
      {
        Ast.value =
          Ast.Paragraph
            [
              {
                Ast.value =
                  Ast.Strong
                    [
                      {
                        Ast.value =
                          Ast.Embed
                            { target = "Note"; alias = Some [ { Ast.value = Text "alias ^id"; _ } ]; _ };
                        _;
                      };
                    ];
                _;
              };
            ];
        block_id = None;
        _;
      };
    ] ->
      ()
  | _ -> Alcotest.fail "expected block id to stay inside strong-wrapped embed alias"

(* 24. An empty alias with a heading should be treated as no alias. *)
let test_embed_empty_alias_with_heading_is_no_alias () =
  let doc = parse_ok "![[Note#Heading|]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "Note"; heading = Some "Heading"; alias = None; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected empty alias with heading to be absent"

(* 25. An unescaped `]]` inside an alias should be allowed and preserved. *)
let test_embed_alias_preserves_unescaped_close_brackets () =
  let doc = parse_ok "![[Note|A]]B]]\n" in
  match only_paragraph doc with
  | [ { Ast.value = Ast.Embed { target = "Note"; alias = Some [ { Ast.value = Text "A]]B"; _ } ]; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "expected alias to preserve unescaped ']]'"

let () =
  Alcotest.run "red_parser_03"
    [
      ( "embeds",
        [
          Alcotest.test_case "empty embed body is literal" `Quick
            test_empty_embed_body_is_literal;
          Alcotest.test_case "empty alias is no alias" `Quick
            test_embed_empty_alias_is_no_alias;
          Alcotest.test_case "whitespace target is literal" `Quick
            test_embed_whitespace_target_is_literal;
          Alcotest.test_case "missing target with heading is literal" `Quick
            test_embed_missing_target_with_heading_is_literal;
          Alcotest.test_case "missing target with block is literal" `Quick
            test_embed_missing_target_with_block_is_literal;
          Alcotest.test_case "escaped bang is literal" `Quick
            test_embed_escaped_bang_is_literal;
          Alcotest.test_case "space after bang is literal" `Quick
            test_embed_space_after_bang_is_literal;
          Alcotest.test_case "newline in target is literal" `Quick
            test_embed_newline_in_target_is_literal;
          Alcotest.test_case "heading fragment is trimmed" `Quick
            test_embed_heading_is_trimmed;
          Alcotest.test_case "block ref is trimmed" `Quick
            test_embed_block_is_trimmed;
          Alcotest.test_case "target is trimmed" `Quick
            test_embed_target_is_trimmed;
          Alcotest.test_case "escaped pipe in target" `Quick
            test_embed_escaped_pipe_in_target;
          Alcotest.test_case "escaped bracket in target" `Quick
            test_embed_escaped_bracket_in_target;
          Alcotest.test_case "heading stops at second hash" `Quick
            test_embed_heading_stops_at_second_hash;
          Alcotest.test_case "block id not extracted from alias" `Quick
            test_embed_block_id_not_extracted_from_alias;
          Alcotest.test_case "alias-only block id is literal" `Quick
            test_embed_alias_only_block_id_is_literal;
          Alcotest.test_case "inside reference image is literal" `Quick
            test_embed_inside_reference_image_is_literal;
          Alcotest.test_case "inside markdown link label is literal" `Quick
            test_embed_inside_markdown_link_label_is_literal;
          Alcotest.test_case "double bang embed is literal" `Quick
            test_double_bang_embed_is_literal;
          Alcotest.test_case "newline in alias is literal" `Quick
            test_embed_newline_in_alias_is_literal;
          Alcotest.test_case "crlf in target is literal" `Quick
            test_embed_crlf_in_target_is_literal;
          Alcotest.test_case "embed in image alt is image" `Quick
            test_embed_in_image_alt_is_image;
          Alcotest.test_case "block id in strong alias stays" `Quick
            test_embed_block_id_in_strong_alias;
          Alcotest.test_case "empty alias with heading is no alias" `Quick
            test_embed_empty_alias_with_heading_is_no_alias;
          Alcotest.test_case "alias preserves unescaped close brackets" `Quick
            test_embed_alias_preserves_unescaped_close_brackets;
        ] );
    ]
