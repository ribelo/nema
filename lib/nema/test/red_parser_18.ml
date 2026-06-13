open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let paragraph_inlines source =
  match parse_ok source with
  | { Ast.blocks = [ { value = Paragraph inlines; _ } ]; _ } -> inlines
  | _ -> Alcotest.fail "expected a single paragraph block"

(* --------------------------------------------------------------------------
   Markdown link destinations: backslash escapes should be removed.
   -------------------------------------------------------------------------- *)

let test_link_destination_escapes_close_paren () =
  let inlines = paragraph_inlines "[x](a\\))\n" in
  match inlines with
  | [ { Ast.value = Markdown_link { destination = "a)"; _ }; _ } ] -> ()
  | [ { Ast.value = Markdown_link { destination; _ }; _ } ] ->
      Alcotest.failf "destination was %S, expected \"a)\"" destination
  | _ -> Alcotest.fail "expected a single inline markdown link"

let test_link_destination_escapes_open_paren () =
  let inlines = paragraph_inlines "[x](a\\(b)c)\n" in
  match inlines with
  | [ { Ast.value = Markdown_link { destination = "a(b)c"; _ }; _ } ] -> ()
  | [ { Ast.value = Markdown_link { destination; _ }; _ } ] ->
      Alcotest.failf "destination was %S, expected \"a(b)c\"" destination
  | _ -> Alcotest.fail "expected a single inline markdown link"

let test_link_destination_escapes_angle_bracket () =
  let inlines = paragraph_inlines "[x](a\\>)\n" in
  match inlines with
  | [ { Ast.value = Markdown_link { destination = "a>"; _ }; _ } ] -> ()
  | [ { Ast.value = Markdown_link { destination; _ }; _ } ] ->
      Alcotest.failf "destination was %S, expected \"a>\"" destination
  | _ -> Alcotest.fail "expected a single inline markdown link"

let test_link_destination_escapes_backslash () =
  let inlines = paragraph_inlines "[x](a\\\\b)\n" in
  match inlines with
  | [ { Ast.value = Markdown_link { destination = "a\\b"; _ }; _ } ] -> ()
  | [ { Ast.value = Markdown_link { destination; _ }; _ } ] ->
      Alcotest.failf "destination was %S, expected \"a\\b\"" destination
  | _ -> Alcotest.fail "expected a single inline markdown link"

let test_link_destination_escapes_multiple () =
  let inlines = paragraph_inlines "[x](a\\)b\\\\c)\n" in
  match inlines with
  | [ { Ast.value = Markdown_link { destination = "a)b\\c"; _ }; _ } ] -> ()
  | [ { Ast.value = Markdown_link { destination; _ }; _ } ] ->
      Alcotest.failf "destination was %S, expected \"a)b\\c\"" destination
  | _ -> Alcotest.fail "expected a single inline markdown link"

let test_link_angle_destination_escapes_backslash_before_close () =
  (* <a\\>> in the source means the first > is escaped by the second \;
     the destination contents are a\\> and should unescape to a\>. *)
  let inlines = paragraph_inlines "[x](<a\\\\>>)\n" in
  match inlines with
  | [ { Ast.value = Markdown_link { destination = "a\\>"; _ }; _ } ] -> ()
  | [ { Ast.value = Markdown_link { destination; _ }; _ } ] ->
      Alcotest.failf "destination was %S, expected \"a\\>\"" destination
  | _ -> Alcotest.fail "expected a single inline markdown link"

(* --------------------------------------------------------------------------
   Reference definitions: labels and destinations must process escapes.
   -------------------------------------------------------------------------- *)

let test_reference_definition_label_escapes_bracket () =
  let doc = parse_ok "[a\\]]: url\n" in
  match doc.Ast.references with
  | [ { Ast.label = "a]"; _ } ] -> ()
  | [ { Ast.label; _ } ] ->
      Alcotest.failf "reference label was %S, expected \"a]\"" label
  | _ -> Alcotest.fail "expected one reference definition"

let test_reference_definition_destination_escapes_close_paren () =
  let doc = parse_ok "[ref]: a\\)\n" in
  match doc.Ast.references with
  | [ { Ast.destination = "a)"; _ } ] -> ()
  | [ { Ast.destination; _ } ] ->
      Alcotest.failf "reference destination was %S, expected \"a)\"" destination
  | _ -> Alcotest.fail "expected one reference definition"

let test_reference_definition_destination_escapes_backslash () =
  let doc = parse_ok "[ref]: a\\\\b\n" in
  match doc.Ast.references with
  | [ { Ast.destination = "a\\b"; _ } ] -> ()
  | [ { Ast.destination; _ } ] ->
      Alcotest.failf "reference destination was %S, expected \"a\\b\"" destination
  | _ -> Alcotest.fail "expected one reference definition"

let test_reference_definition_destination_escapes_angle_bracket () =
  let doc = parse_ok "[ref]: a\\>b\n" in
  match doc.Ast.references with
  | [ { Ast.destination = "a>b"; _ } ] -> ()
  | [ { Ast.destination; _ } ] ->
      Alcotest.failf "reference destination was %S, expected \"a>b\"" destination
  | _ -> Alcotest.fail "expected one reference definition"

let test_reference_definition_angle_destination_escapes_backslash () =
  let doc = parse_ok "[ref]: <a\\\\>\n" in
  match doc.Ast.references with
  | [ { Ast.destination = "a\\>"; _ } ] -> ()
  | [ { Ast.destination; _ } ] ->
      Alcotest.failf "reference destination was %S, expected \"a\\>\"" destination
  | _ -> Alcotest.fail "expected one reference definition"

(* --------------------------------------------------------------------------
   Autolinks: CommonMark says backslash escapes do not work inside autolinks.
   -------------------------------------------------------------------------- *)

let test_autolink_does_not_escape_close_angle () =
  let inlines = paragraph_inlines "<http://a.com/\\>>\n" in
  match inlines with
  | [ { Ast.value = Autolink "http://a.com/\\"; _ }; { Ast.value = Text ">"; _ } ] -> ()
  | [ { Ast.value = Autolink destination; _ }; _ ] ->
      Alcotest.failf "autolink destination was %S, expected \"http://a.com/\\\\\""
        destination
  | _ -> Alcotest.fail "expected autolink followed by literal >"

let test_autolink_does_not_unescape_backslash () =
  let inlines = paragraph_inlines "<http://a.com/\\\\>>\n" in
  match inlines with
  | [ { Ast.value = Autolink "http://a.com/\\\\"; _ }; { Ast.value = Text ">"; _ } ] -> ()
  | [ { Ast.value = Autolink destination; _ }; _ ] ->
      Alcotest.failf "autolink destination was %S, expected two backslashes"
        destination
  | _ -> Alcotest.fail "expected autolink followed by literal >"

(* --------------------------------------------------------------------------
   Wikilinks and embeds: escaped delimiters inside the target must work.
   -------------------------------------------------------------------------- *)

let test_wikilink_escapes_closing_bracket () =
  let inlines = paragraph_inlines "[[Note\\]]\n" in
  match inlines with
  | [ { Ast.value = Wikilink { target = "Note]"; heading = None; block = None; alias = None }; _ } ] ->
      ()
  | [ { Ast.value = Wikilink { target; _ }; _ } ] ->
      Alcotest.failf "wikilink target was %S, expected \"Note]\"" target
  | _ -> Alcotest.fail "expected a single wikilink"

let test_wikilink_escapes_alias_pipe () =
  let inlines = paragraph_inlines "[[Note\\|Alias]]\n" in
  match inlines with
  | [ { Ast.value = Wikilink { target = "Note|Alias"; alias = None; _ }; _ } ] -> ()
  | [ { Ast.value = Wikilink { target; alias; _ }; _ } ] ->
      let alias_str = match alias with None -> "None" | Some _ -> "Some _" in
      Alcotest.failf
        "wikilink target=%S alias=%S, expected target=\"Note|Alias\" alias=None"
        target alias_str
  | _ -> Alcotest.fail "expected a single wikilink"

let test_wikilink_escapes_heading_hash () =
  let inlines = paragraph_inlines "[[Note\\#Heading]]\n" in
  match inlines with
  | [ { Ast.value = Wikilink { target = "Note#Heading"; heading = None; _ }; _ } ] -> ()
  | [ { Ast.value = Wikilink { target; heading; _ }; _ } ] ->
      let heading_str = match heading with None -> "None" | Some h -> h in
      Alcotest.failf
        "wikilink target=%S heading=%S, expected target=\"Note#Heading\" heading=None"
        target heading_str
  | _ -> Alcotest.fail "expected a single wikilink"

let test_wikilink_escapes_block_caret () =
  let inlines = paragraph_inlines "[[Note\\^block]]\n" in
  match inlines with
  | [ { Ast.value = Wikilink { target = "Note^block"; block = None; _ }; _ } ] -> ()
  | [ { Ast.value = Wikilink { target; block; _ }; _ } ] ->
      let block_str = match block with None -> "None" | Some b -> b in
      Alcotest.failf
        "wikilink target=%S block=%S, expected target=\"Note^block\" block=None"
        target block_str
  | _ -> Alcotest.fail "expected a single wikilink"

let test_wikilink_escapes_backslash_in_target () =
  let inlines = paragraph_inlines "[[Note\\\\]]\n" in
  match inlines with
  | [ { Ast.value = Wikilink { target = "Note\\"; _ }; _ } ] -> ()
  | [ { Ast.value = Wikilink { target; _ }; _ } ] ->
      Alcotest.failf "wikilink target was %S, expected \"Note\\\"" target
  | _ -> Alcotest.fail "expected a single wikilink"

let test_embed_escapes_closing_bracket () =
  let inlines = paragraph_inlines "![[Image\\]]\n" in
  match inlines with
  | [ { Ast.value = Embed { target = "Image]"; _ }; _ } ] -> ()
  | [ { Ast.value = Embed { target; _ }; _ } ] ->
      Alcotest.failf "embed target was %S, expected \"Image]\"" target
  | _ -> Alcotest.fail "expected a single embed"

let test_embed_escapes_backslash_in_target () =
  let inlines = paragraph_inlines "![[Image\\\\]]\n" in
  match inlines with
  | [ { Ast.value = Embed { target = "Image\\"; _ }; _ } ] -> ()
  | [ { Ast.value = Embed { target; _ }; _ } ] ->
      Alcotest.failf "embed target was %S, expected \"Image\\\"" target
  | _ -> Alcotest.fail "expected a single embed"

(* --------------------------------------------------------------------------
   Footnote definitions: escaped brackets must be handled when finding
   the label terminator.
   -------------------------------------------------------------------------- *)

let test_footnote_definition_missing_close_after_escaped_bracket () =
  (* [^\]: has an escaped ] but no closing ], so it must stay a paragraph. *)
  let doc = parse_ok "[^\\]: content\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph _; _ } ] -> ()
  | [ { Ast.value = Footnote_def { label; _ }; _ } ] ->
      Alcotest.failf "parsed as footnote def with label %S" label
  | _ -> Alcotest.fail "expected a paragraph"

let test_footnote_definition_escaped_label () =
  (* Label is ] (the escaped ] is part of the label, the second ] closes). *)
  let doc = parse_ok "[^\\]]]: content\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Footnote_def { label = "]"; _ }; _ } ] -> ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.failf "parsed as paragraph with %d inlines" (List.length inlines)
  | _ -> Alcotest.fail "expected footnote definition with escaped label"

let test_footnote_definition_escaped_label_with_leading_space () =
  let doc = parse_ok " [^\\]]]: content\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Footnote_def { label = "]"; _ }; _ } ] -> ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.failf "parsed as paragraph with %d inlines" (List.length inlines)
  | _ -> Alcotest.fail "expected footnote definition with escaped label"

let () =
  Alcotest.run "red_parser_18"
    [
      ( "link_destination_escapes",
        [
          Alcotest.test_case "close_paren" `Quick test_link_destination_escapes_close_paren;
          Alcotest.test_case "open_paren" `Quick test_link_destination_escapes_open_paren;
          Alcotest.test_case "angle_bracket" `Quick test_link_destination_escapes_angle_bracket;
          Alcotest.test_case "backslash" `Quick test_link_destination_escapes_backslash;
          Alcotest.test_case "multiple" `Quick test_link_destination_escapes_multiple;
          Alcotest.test_case "angle_backslash_before_close" `Quick
            test_link_angle_destination_escapes_backslash_before_close;
        ] );
      ( "reference_definition_escapes",
        [
          Alcotest.test_case "label_bracket" `Quick test_reference_definition_label_escapes_bracket;
          Alcotest.test_case "destination_paren" `Quick
            test_reference_definition_destination_escapes_close_paren;
          Alcotest.test_case "destination_backslash" `Quick
            test_reference_definition_destination_escapes_backslash;
          Alcotest.test_case "destination_angle" `Quick
            test_reference_definition_destination_escapes_angle_bracket;
          Alcotest.test_case "angle_backslash_before_close" `Quick
            test_reference_definition_angle_destination_escapes_backslash;
        ] );
      ( "autolink_escapes",
        [
          Alcotest.test_case "close_angle" `Quick test_autolink_does_not_escape_close_angle;
          Alcotest.test_case "backslash" `Quick test_autolink_does_not_unescape_backslash;
        ] );
      ( "wikilink_escapes",
        [
          Alcotest.test_case "closing_bracket" `Quick test_wikilink_escapes_closing_bracket;
          Alcotest.test_case "alias_pipe" `Quick test_wikilink_escapes_alias_pipe;
          Alcotest.test_case "heading_hash" `Quick test_wikilink_escapes_heading_hash;
          Alcotest.test_case "block_caret" `Quick test_wikilink_escapes_block_caret;
          Alcotest.test_case "backslash_in_target" `Quick test_wikilink_escapes_backslash_in_target;
        ] );
      ( "embed_escapes",
        [
          Alcotest.test_case "closing_bracket" `Quick test_embed_escapes_closing_bracket;
          Alcotest.test_case "backslash_in_target" `Quick test_embed_escapes_backslash_in_target;
        ] );
      ( "footnote_definition_escapes",
        [
          Alcotest.test_case "missing_close_after_escaped_bracket" `Quick
            test_footnote_definition_missing_close_after_escaped_bracket;
          Alcotest.test_case "escaped_label" `Quick test_footnote_definition_escaped_label;
          Alcotest.test_case "escaped_label_with_leading_space" `Quick
            test_footnote_definition_escaped_label_with_leading_space;
        ] );
    ]
