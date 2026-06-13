open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let has_markdown_link_inlines inlines =
  List.exists
    (fun (i : Ast.inline) ->
       match i.Ast.value with Ast.Markdown_link _ -> true | _ -> false)
    inlines

let has_dataview_inlines inlines =
  List.exists
    (fun (i : Ast.inline) ->
       match i.Ast.value with Ast.Dataview_field _ -> true | _ -> false)
    inlines

let has_image_inlines inlines =
  List.exists
    (fun (i : Ast.inline) ->
       match i.Ast.value with Ast.Image _ -> true | _ -> false)
    inlines

let inline_texts inlines =
  List.filter_map
    (fun (i : Ast.inline) ->
       match i.Ast.value with Ast.Text t -> Some t | _ -> None)
    inlines
    |> String.concat ""

(* Reference definitions: escaped characters in labels should be unescaped. *)
let test_reference_label_unescapes_bracket () =
  let doc = parse_ok "[foo\\]bar]: /url\n" in
  match doc.Ast.references with
  | [ { Ast.label = "foo]bar"; _ } ] -> ()
  | [ { label; _ } ] ->
      Alcotest.failf "expected label foo]bar, got %S" label
  | _ -> Alcotest.fail "expected one reference definition"

(* Reference definitions: balanced nested brackets should be allowed in labels. *)
let test_reference_label_allows_nested_brackets () =
  let doc = parse_ok "[a [b]]: /url\n" in
  match doc.Ast.references with
  | [ { Ast.label = "a [b]"; _ } ] -> ()
  | _ -> Alcotest.fail "expected nested-bracket reference label"

(* Reference links: shortcut form [ref] should resolve when the definition
   exists. *)
let test_reference_shortcut_link_resolves () =
  let doc = parse_ok "[ref]: /url\n\n[ref]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected shortcut reference link to resolve"

(* Shortcut reference links are not restricted by intraword position. *)
let test_reference_shortcut_link_adjacent_to_text () =
  let doc = parse_ok "[ref]: /url\n\nfoo[ref]bar\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ _; { value = Markdown_link _; _ }; _ ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.failf "expected link, got %d inlines" (List.length inlines)
  | _ -> Alcotest.fail "expected paragraph"

(* Image reference links: ![alt][ref] must become an Image, not a literal
   exclamation mark plus a reference link. *)
let test_image_reference_link_becomes_image () =
  let doc = parse_ok "[ref]: /url\n\n![alt][ref]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Image { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "contains image" true (has_image_inlines inlines);
      Alcotest.(check bool) "no markdown link" false (has_markdown_link_inlines inlines)
  | _ -> Alcotest.fail "expected paragraph"

(* Angle-bracketed destinations: backslash-escaped spaces inside the angle
   brackets must be unescaped. *)
let test_reference_angle_destination_unescapes_space () =
  let doc = parse_ok "[ref]: <a\\ b>\n" in
  match doc.Ast.references with
  | [ { Ast.destination = "a b"; _ } ] -> ()
  | [ { destination; _ } ] ->
      Alcotest.failf "expected destination 'a b', got %S" destination
  | _ -> Alcotest.fail "expected one reference"

(* Backslash-escaped spaces in link destinations should be unescaped. *)
let test_reference_destination_unescapes_space () =
  let doc = parse_ok "[ref]: a\\ b\n" in
  match doc.Ast.references with
  | [ { Ast.destination = "a b"; _ } ] -> ()
  | [ { destination; _ } ] ->
      Alcotest.failf "expected destination 'a b', got %S" destination
  | _ -> Alcotest.fail "expected one reference"

(* Reference links should resolve labels that contain escaped brackets. *)
let test_reference_link_with_escaped_bracket_label () =
  let doc = parse_ok "[foo\\]bar]: /url\n\n[foo]bar]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected link with escaped-bracket label to resolve"

(* Reference links should resolve labels that contain balanced nested brackets. *)
let test_reference_link_with_nested_bracket_label () =
  let doc = parse_ok "[a [b]]: /url\n\n[a [b]]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected link with nested-bracket label to resolve"

(* A reference definition label should not treat an unescaped single closing
   bracket inside the label as the end of the label. *)
let test_reference_link_label_balances_brackets () =
  let doc = parse_ok "[a [b] c]: /url\n\n[a [b] c]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | _ -> Alcotest.fail "expected balanced-bracket link label to resolve"

(* Dataview fields: [:: value] has an empty key and must stay literal. *)
let test_dataview_empty_key_is_literal () =
  let doc = parse_ok "[:: value]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[:: value]"; _ } ]; _ } ] -> ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "no dataview field" false (has_dataview_inlines inlines);
      Alcotest.(check string) "literal text" "[:: value]" (inline_texts inlines)
  | _ -> Alcotest.fail "expected literal paragraph"

(* Dataview field values containing :: should remain a single text value, not be
   recursively parsed as a nested dataview field. *)
let test_dataview_value_colons_stay_text () =
  let doc = parse_ok "[key:: a::b]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Dataview_field { key; value }; _ } ]; _ } ] ->
      Alcotest.(check string) "key" "key" key;
      Alcotest.(check int) "single value inline" 1 (List.length value);
      (match value with
       | [ { value = Text "a::b"; _ } ] -> ()
       | _ -> Alcotest.fail "expected value text a::b")
  | _ -> Alcotest.fail "expected dataview field"

(* A dataview-looking pattern inside a markdown inline link must be parsed as a
   markdown link, not as a dataview field followed by literal text. *)
let test_dataview_does_not_preempt_inline_link () =
  let doc = parse_ok "[key:: value](dest.md)\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "dest.md"; _ }; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "no dataview field" false (has_dataview_inlines inlines);
      Alcotest.(check bool) "has markdown link" true (has_markdown_link_inlines inlines)
  | _ -> Alcotest.fail "expected inline link"

(* A dataview-looking pattern inside a reference link must be parsed as a
   reference link. *)
let test_dataview_does_not_preempt_reference_link () =
  let doc = parse_ok "[ref]: /url\n\n[key:: value][ref]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "/url"; _ }; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "no dataview field" false (has_dataview_inlines inlines);
      Alcotest.(check bool) "has markdown link" true (has_markdown_link_inlines inlines)
  | _ -> Alcotest.fail "expected reference link"

(* A dataview-looking pattern nested inside a markdown link label must not split
   the link apart. *)
let test_dataview_nested_in_link_label () =
  let doc = parse_ok "[a [key:: value] b](dest.md)\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "dest.md"; _ }; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "no dataview field" false (has_dataview_inlines inlines);
      Alcotest.(check bool) "has markdown link" true (has_markdown_link_inlines inlines)
  | _ -> Alcotest.fail "expected markdown link with nested label"

(* Dataview fields inside a wikilink alias should not be parsed as dataview
   fields; the alias is plain display text. *)
let test_dataview_inside_wikilink_alias_is_text () =
  let doc = parse_ok "[[Note|key:: value]]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Wikilink { alias = Some [ { value = Text "key:: value"; _ } ]; _ }; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph [ { value = Wikilink { alias; _ }; _ } ]; _ } ] ->
      (match alias with
       | Some inlines ->
           Alcotest.(check bool) "no dataview in alias" false (has_dataview_inlines inlines)
       | None -> Alcotest.fail "expected alias");
      Alcotest.fail "expected alias as plain text"
  | _ -> Alcotest.fail "expected wikilink"

(* Dataview field values should be allowed to contain a closing bracket if it is
   inside a code span, without the outer bracketed field closing early. *)
let test_dataview_value_code_span_with_bracket () =
  let doc = parse_ok "[key:: `]`]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Dataview_field { key; value }; _ } ]; _ } ] ->
      Alcotest.(check string) "key" "key" key;
      (match value with
       | [ { value = Code_span "]"; _ } ] -> ()
       | _ -> Alcotest.fail "expected code span containing bracket")
  | _ -> Alcotest.fail "expected dataview field"

(* A bracketed dataview field that is not properly closed because of an unbalanced
   nested bracket must not be salvaged as an unbracketed dataview with a bogus
   key. *)
let test_dataview_unmatched_nested_bracket_is_literal () =
  let doc = parse_ok "[key:: [value]\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Text "[key:: [value]"; _ } ]; _ } ] -> ()
  | [ { Ast.value = Paragraph inlines; _ } ] ->
      Alcotest.(check bool) "no dataview field" false (has_dataview_inlines inlines);
      Alcotest.(check string) "literal text" "[key:: [value]" (inline_texts inlines)
  | _ -> Alcotest.fail "expected literal paragraph"

(* Inline link destinations share the destination parser with reference
   definitions; backslash-escaped spaces must be unescaped. *)
let test_inline_link_destination_unescapes_space () =
  let doc = parse_ok "[text](a\\ b)\n" in
  match doc.Ast.blocks with
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination = "a b"; _ }; _ } ]; _ } ] ->
      ()
  | [ { Ast.value = Paragraph [ { value = Markdown_link { destination; _ }; _ } ]; _ } ] ->
      Alcotest.failf "expected destination 'a b', got %S" destination
  | _ -> Alcotest.fail "expected inline link"

let () =
  Alcotest.run "red_parser_20"
    [
      ( "reference_definitions",
        [
          Alcotest.test_case "label unescapes bracket" `Quick
            test_reference_label_unescapes_bracket;
          Alcotest.test_case "label allows nested brackets" `Quick
            test_reference_label_allows_nested_brackets;
          Alcotest.test_case "shortcut link resolves" `Quick
            test_reference_shortcut_link_resolves;
          Alcotest.test_case "shortcut link adjacent to text" `Quick
            test_reference_shortcut_link_adjacent_to_text;
          Alcotest.test_case "image reference link becomes image" `Quick
            test_image_reference_link_becomes_image;
          Alcotest.test_case "angle destination unescapes space" `Quick
            test_reference_angle_destination_unescapes_space;
          Alcotest.test_case "destination unescapes space" `Quick
            test_reference_destination_unescapes_space;
          Alcotest.test_case "link with escaped bracket label" `Quick
            test_reference_link_with_escaped_bracket_label;
          Alcotest.test_case "link with nested bracket label" `Quick
            test_reference_link_with_nested_bracket_label;
          Alcotest.test_case "link label balances brackets" `Quick
            test_reference_link_label_balances_brackets;
          Alcotest.test_case "inline link destination unescapes space" `Quick
            test_inline_link_destination_unescapes_space;
        ] );
      ( "dataview_fields",
        [
          Alcotest.test_case "empty key is literal" `Quick
            test_dataview_empty_key_is_literal;
          Alcotest.test_case "value colons stay text" `Quick
            test_dataview_value_colons_stay_text;
          Alcotest.test_case "does not preempt inline link" `Quick
            test_dataview_does_not_preempt_inline_link;
          Alcotest.test_case "does not preempt reference link" `Quick
            test_dataview_does_not_preempt_reference_link;
          Alcotest.test_case "nested in link label" `Quick
            test_dataview_nested_in_link_label;
          Alcotest.test_case "inside wikilink alias is text" `Quick
            test_dataview_inside_wikilink_alias_is_text;
          Alcotest.test_case "value code span with bracket" `Quick
            test_dataview_value_code_span_with_bracket;
          Alcotest.test_case "unmatched nested bracket is literal" `Quick
            test_dataview_unmatched_nested_bracket_is_literal;
        ] );
    ]
