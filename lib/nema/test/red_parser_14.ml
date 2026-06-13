open Nema

let parse_ok source =
  match Parser.parse source with
  | Ok document -> document
  | Error error -> Alcotest.failf "parse failed: %a" Parse_error.pp error

let expect_html_block ?(index = 0) name source expected =
  Alcotest.test_case name `Quick (fun () ->
      let document = parse_ok source in
      let block = List.nth document.blocks index in
      match block.Ast.value with
      | Ast.Html_block contents ->
          Alcotest.(check string) "html block contents" expected contents
      | _ -> Alcotest.failf "expected HTML block at index %d" index)

let expect_paragraph name source f =
  Alcotest.test_case name `Quick (fun () ->
      match (parse_ok source).blocks with
      | [ { Ast.value = Ast.Paragraph inlines; _ } ] -> f inlines
      | _ -> Alcotest.fail "expected single paragraph")

let expect_text name source expected =
  expect_paragraph name source (fun inlines ->
      let text =
        inlines
        |> List.map (fun (i : Ast.inline) ->
               match i.Ast.value with Ast.Text t -> t | _ -> "")
        |> String.concat ""
      in
      Alcotest.(check string) "literal text" expected text)

let html_block_tests =
  [
    (* Type-6 tags that Nema does not recognise as HTML block starters. *)
    expect_html_block "paragraph_tag_multiline" "<p>\ntext\n</p>\n" "<p>\ntext\n</p>";
    expect_html_block "aside_tag_multiline" "<aside>\nnote\n</aside>\n"
      "<aside>\nnote\n</aside>";
    expect_html_block "h1_tag_multiline" "<h1>\ntitle\n</h1>\n" "<h1>\ntitle\n</h1>";
    expect_html_block "ul_tag_multiline" "<ul>\n<li>item</li>\n</ul>\n"
      "<ul>\n<li>item</li>\n</ul>";
    expect_html_block "blockquote_html_block" "<blockquote>\nquote\n</blockquote>\n"
      "<blockquote>\nquote\n</blockquote>";
    expect_html_block "figure_html_block" "<figure>\nimg\n</figure>\n"
      "<figure>\nimg\n</figure>";
    expect_html_block "iframe_html_block" "<iframe>\ncontent\n</iframe>\n"
      "<iframe>\ncontent\n</iframe>";
    expect_html_block "body_html_block" "<body>\ncontent\n</body>\n"
      "<body>\ncontent\n</body>";
    expect_html_block "math_html_block" "<math>\nx^2\n</math>\n"
      "<math>\nx^2\n</math>";
    (* Void type-6 tags on their own line. *)
    expect_html_block "br_html_block" "<br>\n" "<br>";
    expect_html_block "hr_html_block" "<hr />\n" "<hr />";
    expect_html_block "meta_html_block" "<meta charset=\"utf-8\">\n"
      "<meta charset=\"utf-8\">";
    expect_html_block "link_html_block" "<link rel=\"stylesheet\" href=\"x.css\">\n"
      "<link rel=\"stylesheet\" href=\"x.css\">";
    (* Type-7 HTML blocks with arbitrary tags. *)
    expect_html_block "custom_opening_block" "<custom-tag>\ncontent\n</custom-tag>\n"
      "<custom-tag>\ncontent\n</custom-tag>";
    expect_html_block "custom_closing_block" "</custom-tag>\ncontent\n"
      "</custom-tag>\ncontent";
    expect_html_block "del_html_block" "<del>\nstrike\n</del>\n"
      "<del>\nstrike\n</del>";
    expect_html_block "svg_html_block" "<svg>\nshape\n</svg>\n"
      "<svg>\nshape\n</svg>";
    (* Type-6 blocks terminate at a blank line, not at the closing tag. *)
    expect_html_block "div_terminates_at_blank" "<div>\n\ncontent\n</div>\n" "<div>";
    Alcotest.test_case "div_blank_line_boundary" `Quick (fun () ->
        match (parse_ok "<div>\n\ncontent\n</div>\n").blocks with
        | [ { Ast.value = Ast.Html_block "<div>"; _ }; { Ast.value = Ast.Paragraph _; _ } ] ->
            ()
        | _ -> Alcotest.fail "expected HTML block then paragraph after blank line");
    expect_html_block "section_terminates_at_blank" "<section>\n\ncontent\n</section>\n"
      "<section>";
    expect_html_block "article_terminates_at_blank" "<article>\n\ncontent\n</article>\n"
      "<article>";
    expect_html_block "nav_terminates_at_blank" "<nav>\n\ncontent\n</nav>\n" "<nav>";
    expect_html_block "table_terminates_at_blank" "<table>\n\ncontent\n</table>\n"
      "<table>";
    (* Type-1 blocks should end only when the closing tag starts a line. *)
    expect_html_block "script_ignores_inline_close"
      "<script>\nvar s = \"</script>\";\n</script>\n"
      "<script>\nvar s = \"</script>\";\n</script>";
    (* CDATA blocks must end at ]]>; Nema uses a bare > as the closer, so a > before the
       real terminator causes early termination. *)
    expect_html_block "cdata_block_gt_before_closer"
      "<![CDATA[\na > b\n]]>\n"
      "<![CDATA[\na > b\n]]>";
  ]

let count_html_inlines source =
  match (parse_ok source).blocks with
  | [ { Ast.value = Ast.Paragraph inlines; _ } ] ->
      List.fold_left
        (fun acc (i : Ast.inline) ->
          match i.Ast.value with Ast.Html_inline _ -> acc + 1 | _ -> acc)
        0 inlines
  | _ -> 0

let inline_html_tests =
  [
    (* HTML comment/PI/CDATA inline must consume until their real closer, not a bare >. *)
    expect_paragraph "comment_with_gt_inside" "text <!-- a > b --> more\n" (fun inlines ->
        let has_full_comment =
          List.exists
            (fun (i : Ast.inline) ->
              match i.Ast.value with Ast.Html_inline "<!-- a > b -->" -> true | _ -> false)
            inlines
        in
        Alcotest.(check bool) "full comment inline" true has_full_comment);
    expect_paragraph "comment_with_link_and_gt_inside"
      "text <!-- [link](url) a > b --> more\n" (fun inlines ->
        let has_full_comment =
          List.exists
            (fun (i : Ast.inline) ->
              match i.Ast.value with
              | Ast.Html_inline "<!-- [link](url) a > b -->" -> true
              | _ -> false)
            inlines
        in
        Alcotest.(check bool) "full comment with link and >" true has_full_comment);
    expect_paragraph "pi_with_gt_inside" "text <?php if ($a > $b) ?> more\n" (fun inlines ->
        let has_full_pi =
          List.exists
            (fun (i : Ast.inline) ->
              match i.Ast.value with Ast.Html_inline "<?php if ($a > $b) ?>" -> true | _ -> false)
            inlines
        in
        Alcotest.(check bool) "full PI inline" true has_full_pi);
    expect_paragraph "cdata_with_gt_inside" "text <![CDATA[ a > b ]]> more\n" (fun inlines ->
        let has_full_cdata =
          List.exists
            (fun (i : Ast.inline) ->
              match i.Ast.value with Ast.Html_inline "<![CDATA[ a > b ]]>" -> true | _ -> false)
            inlines
        in
        Alcotest.(check bool) "full CDATA inline" true has_full_cdata);
    (* Invalid autolink and tag forms must stay literal text. *)
    expect_text "autolink_with_space" "<https://example.com/a b>\n"
      "<https://example.com/a b>";
    expect_text "autolink_with_angle" "<https://example.com/a<b>\n"
      "<https://example.com/a<b>";
    expect_text "non_uri_angle_text" "<foo:bar baz>\n" "<foo:bar baz>";
    (* Emphasis delimiter runs must skip opaque inline HTML attributes. *)
    expect_paragraph "emphasis_around_html_with_asterisk_attr"
      "*a <span title=\"*\">b* c*\n" (fun inlines ->
        match inlines with
        | [
         {
           Ast.value =
             Ast.Emphasis
               [
                 { Ast.value = Ast.Text "a "; _ };
                 { Ast.value = Ast.Html_inline "<span title=\"*\">"; _ };
                 { Ast.value = Ast.Text "b"; _ };
               ];
           _;
         };
         { Ast.value = Ast.Text " c*"; _ };
        ] ->
            ()
        | _ -> Alcotest.fail "expected emphasis to skip asterisk inside HTML attribute");
    (* Invalid / malformed inline tags must stay literal. *)
    expect_text "empty_angle_brackets" "<>text</>\n" "<>text</>";
    expect_text "tag_starting_with_digit" "<1tag>text</1tag>\n" "<1tag>text</1tag>";
    expect_text "less_than_in_unquoted_attr" "<span data=x<y>text</span>\n"
      "<span data=x<y>text</span>";
    (* Backslash does not escape the closing quote of an HTML attribute. *)
    expect_paragraph "backslash_before_closing_quote"
      "<span title=\"a\\\"b\">text</span>\n" (fun inlines ->
        let html_count =
          count_html_inlines "<span title=\"a\\\"b\">text</span>\n"
        in
        Alcotest.(check int) "two html inlines" 2 html_count);
    (* Standalone void / unknown tags on their own line should be HTML blocks, not paragraph
       inlines. *)
    Alcotest.test_case "standalone_br_not_paragraph" `Quick (fun () ->
        match (parse_ok "Para\n<br>\n").blocks with
        | [ { Ast.value = Ast.Paragraph _; _ }; { Ast.value = Ast.Html_block "<br>"; _ } ] ->
            ()
        | _ -> Alcotest.fail "expected paragraph then HTML block for standalone <br>");
    Alcotest.test_case "standalone_void_self_close_not_paragraph" `Quick (fun () ->
        match (parse_ok "Para\n<hr />\n").blocks with
        | [ { Ast.value = Ast.Paragraph _; _ }; { Ast.value = Ast.Html_block "<hr />"; _ } ] ->
            ()
        | _ -> Alcotest.fail "expected paragraph then HTML block for standalone <hr />");
    Alcotest.test_case "custom_tag_line_start_is_block" `Quick (fun () ->
        match (parse_ok "<my-element>\ncontent\n</my-element>\n").blocks with
        | [ { Ast.value = Ast.Html_block _; _ } ] -> ()
        | _ -> Alcotest.fail "expected custom tag line start to be HTML block");
    (* Type-6 void tag with attributes should be an HTML block, not a paragraph. *)
    Alcotest.test_case "meta_tag_line_start_is_block" `Quick (fun () ->
        match (parse_ok "<meta name=\"x\" content=\"y\">\n").blocks with
        | [ { Ast.value = Ast.Html_block "<meta name=\"x\" content=\"y\">"; _ } ] -> ()
        | _ -> Alcotest.fail "expected meta tag line start to be HTML block");
  ]

let () =
  Alcotest.run "red_parser_14"
    [
      ("html_blocks", html_block_tests);
      ("html_inline", inline_html_tests);
    ]
