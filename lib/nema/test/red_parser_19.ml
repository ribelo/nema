open Nema

let parse_paragraph source =
  match Parser.parse source with
  | Ok { Ast.blocks = [ { value = Paragraph inlines; _ } ]; _ } -> inlines
  | Ok _ -> Alcotest.fail "expected single paragraph"
  | Error e -> Alcotest.failf "parse error: %a" Parse_error.pp e

let check_autolink url inlines =
  match inlines with
  | [ ({ Ast.value = Autolink actual; _ } : Ast.inline) ] ->
      Alcotest.(check string) "autolink url" url actual
  | _ -> Alcotest.failf "expected single autolink for %S" url

let test_ftp_autolink () =
  (* CommonMark absolute URI autolinks are not limited to http/https/mailto. *)
  parse_paragraph "<ftp://example.com/file.txt>\n"
  |> check_autolink "ftp://example.com/file.txt"

let test_file_autolink () =
  parse_paragraph "<file:///etc/hosts>\n"
  |> check_autolink "file:///etc/hosts"

let test_ssh_autolink () =
  parse_paragraph "<ssh://git@github.com/user/repo.git>\n"
  |> check_autolink "ssh://git@github.com/user/repo.git"

let test_xmpp_autolink () =
  parse_paragraph "<xmpp:user@example.com>\n"
  |> check_autolink "xmpp:user@example.com"

let test_tel_autolink () =
  parse_paragraph "<tel:+1-234-567-8900>\n"
  |> check_autolink "tel:+1-234-567-8900"

let test_irc_autolink () =
  parse_paragraph "<irc://foo.bar:2233/baz>\n"
  |> check_autolink "irc://foo.bar:2233/baz"

let test_email_autolink_without_mailto () =
  (* CommonMark recognizes bare email addresses as autolinks. *)
  parse_paragraph "<user@example.com>\n"
  |> check_autolink "user@example.com"

let test_email_autolink_with_plus () =
  parse_paragraph "<user+tag@example.com>\n"
  |> check_autolink "user+tag@example.com"

let test_case_insensitive_email_autolink () =
  (* Scheme names and email autolinks are case-insensitive. *)
  parse_paragraph "<MAILTO:FOO@BAR.BAZ>\n"
  |> check_autolink "MAILTO:FOO@BAR.BAZ"

let test_invalid_email_is_literal () =
  (* Invalid email addresses must stay literal, not become HTML tags. *)
  match parse_paragraph "<foo..bar@example.com>\n" with
  | [ ({ Ast.value = Text "<foo..bar@example.com>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text for invalid email"

let test_autolink_scheme_only_is_literal () =
  (* A scheme with no authority/path is not a valid absolute URI. *)
  match parse_paragraph "<http://>\n" with
  | [ ({ Ast.value = Text "<http://>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text for scheme-only autolink"

let test_autolink_space_after_scheme_is_literal () =
  match parse_paragraph "<https: //example.com>\n" with
  | [ ({ Ast.value = Text "<https: //example.com>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text when space follows scheme"

let test_autolink_newline_in_angle_is_literal () =
  (* Newlines are not allowed inside an autolink. *)
  match parse_paragraph "<https://example.com/foo\nbar>\n" with
  | [ ({ Ast.value = Text "<https://example.com/foo\nbar>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text for autolink containing newline"

let test_autolink_rejects_space () =
  (* A space inside the angle brackets prevents an autolink. *)
  match parse_paragraph "<https://example.com/foo bar>\n" with
  | [ ({ Ast.value = Text "<https://example.com/foo bar>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text for autolink containing a space"

let test_autolink_www_is_literal () =
  (* <www.example.com> is neither a valid autolink nor valid HTML. *)
  match parse_paragraph "<www.example.com>\n" with
  | [ ({ Ast.value = Text "<www.example.com>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text for www autolink attempt"

let test_autolink_invalid_scheme_is_literal () =
  (* <a+b> is not a valid URI and not valid HTML. *)
  match parse_paragraph "<a+b>\n" with
  | [ ({ Ast.value = Text "<a+b>"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected literal text for invalid scheme"

let test_autolink_followed_by_tag () =
  (* A tag immediately after an autolink must be recognized as a tag. *)
  match parse_paragraph "<https://example.com>#tag\n" with
  | [ ({ Ast.value = Autolink "https://example.com"; _ } : Ast.inline);
      ({ Ast.value = Tag "tag"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected autolink followed by tag"

let test_autolink_with_fragment_then_tag () =
  match parse_paragraph "<https://example.com#frag>#tag\n" with
  | [ ({ Ast.value = Autolink "https://example.com#frag"; _ } : Ast.inline);
      ({ Ast.value = Tag "tag"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected autolink with fragment followed by tag"

let test_non_http_autolink_followed_by_tag () =
  (* Non-HTTP schemes should still form autolinks, and the trailing tag must
     not be swallowed by URL-fragment logic. *)
  match parse_paragraph "<ftp://example.com>#tag\n" with
  | [ ({ Ast.value = Autolink "ftp://example.com"; _ } : Ast.inline);
      ({ Ast.value = Tag "tag"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected non-http autolink followed by tag"

let test_case_insensitive_scheme_autolink () =
  (* URI schemes are case-insensitive. *)
  parse_paragraph "<HTTPS://EXAMPLE.COM>\n"
  |> check_autolink "HTTPS://EXAMPLE.COM"

let test_bare_url_https () =
  (* Obsidian-style bare URL recognition. *)
  match parse_paragraph "See https://example.com for more.\n" with
  | [ ({ Ast.value = Text "See "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com"; _ } : Ast.inline);
      ({ Ast.value = Text " for more."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare https URL surrounded by text"

let test_bare_url_http () =
  match parse_paragraph "Visit http://example.com/path.\n" with
  | [ ({ Ast.value = Text "Visit "; _ } : Ast.inline);
      ({ Ast.value = Autolink "http://example.com/path"; _ } : Ast.inline);
      ({ Ast.value = Text "."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare http URL with trailing period outside"

let test_bare_url_mailto () =
  match parse_paragraph "Email mailto:user@example.com please.\n" with
  | [ ({ Ast.value = Text "Email "; _ } : Ast.inline);
      ({ Ast.value = Autolink "mailto:user@example.com"; _ } : Ast.inline);
      ({ Ast.value = Text " please."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare mailto URL surrounded by text"

let test_bare_email_autolink () =
  (* Bare email addresses are commonly autolinked in Obsidian-style markdown. *)
  match parse_paragraph "Contact foo@bar.baz\n" with
  | [ ({ Ast.value = Text "Contact "; _ } : Ast.inline);
      ({ Ast.value = Autolink "foo@bar.baz"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare email autolink"

let test_bare_url_with_parens () =
  match parse_paragraph "Link to https://example.com/(a) works\n" with
  | [ ({ Ast.value = Text "Link to "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com/(a)"; _ } : Ast.inline);
      ({ Ast.value = Text " works"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare URL with parentheses"

let test_bare_url_excludes_trailing_period () =
  match parse_paragraph "Read https://example.com.\n" with
  | [ ({ Ast.value = Text "Read "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com"; _ } : Ast.inline);
      ({ Ast.value = Text "."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare autolink excluding trailing period"

let test_bare_url_excludes_trailing_comma () =
  match parse_paragraph "See https://example.com, ok?\n" with
  | [ ({ Ast.value = Text "See "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com"; _ } : Ast.inline);
      ({ Ast.value = Text ", ok?"; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare autolink excluding trailing comma"

let test_bare_url_fragment_not_tag () =
  (* The #fragment in a bare URL must not be parsed as a tag. *)
  match parse_paragraph "Look at https://example.com#section.\n" with
  | [ ({ Ast.value = Text "Look at "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com#section"; _ } : Ast.inline);
      ({ Ast.value = Text "."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare URL fragment to stay part of autolink"

let test_bare_url_fragment_then_tag () =
  match parse_paragraph "Look at https://example.com#section #tag.\n" with
  | [ ({ Ast.value = Text "Look at "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com#section"; _ } : Ast.inline);
      ({ Ast.value = Text " "; _ } : Ast.inline);
      ({ Ast.value = Tag "tag"; _ } : Ast.inline);
      ({ Ast.value = Text "."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare URL fragment then separate tag"

let test_bare_url_stops_at_bracket () =
  (* A bare URL followed by [ should not consume the bracket. *)
  match parse_paragraph "See https://example.com[ref].\n" with
  | [ ({ Ast.value = Text "See "; _ } : Ast.inline);
      ({ Ast.value = Autolink "https://example.com"; _ } : Ast.inline);
      ({ Ast.value = Text "[ref]."; _ } : Ast.inline) ] -> ()
  | _ -> Alcotest.fail "expected bare URL to stop before bracket"

let () =
  Alcotest.run "red_parser_19"
    [
      ( "autolinks_urls",
        [
          Alcotest.test_case "ftp_autolink" `Quick test_ftp_autolink;
          Alcotest.test_case "file_autolink" `Quick test_file_autolink;
          Alcotest.test_case "ssh_autolink" `Quick test_ssh_autolink;
          Alcotest.test_case "xmpp_autolink" `Quick test_xmpp_autolink;
          Alcotest.test_case "tel_autolink" `Quick test_tel_autolink;
          Alcotest.test_case "irc_autolink" `Quick test_irc_autolink;
          Alcotest.test_case "email_autolink_without_mailto" `Quick
            test_email_autolink_without_mailto;
          Alcotest.test_case "email_autolink_with_plus" `Quick
            test_email_autolink_with_plus;
          Alcotest.test_case "case_insensitive_email_autolink" `Quick
            test_case_insensitive_email_autolink;
          Alcotest.test_case "invalid_email_is_literal" `Quick
            test_invalid_email_is_literal;
          Alcotest.test_case "autolink_scheme_only_is_literal" `Quick
            test_autolink_scheme_only_is_literal;
          Alcotest.test_case "autolink_space_after_scheme_is_literal" `Quick
            test_autolink_space_after_scheme_is_literal;
          Alcotest.test_case "autolink_newline_in_angle_is_literal" `Quick
            test_autolink_newline_in_angle_is_literal;
          Alcotest.test_case "autolink_rejects_space" `Quick
            test_autolink_rejects_space;
          Alcotest.test_case "autolink_www_is_literal" `Quick
            test_autolink_www_is_literal;
          Alcotest.test_case "autolink_invalid_scheme_is_literal" `Quick
            test_autolink_invalid_scheme_is_literal;
          Alcotest.test_case "autolink_followed_by_tag" `Quick
            test_autolink_followed_by_tag;
          Alcotest.test_case "autolink_with_fragment_then_tag" `Quick
            test_autolink_with_fragment_then_tag;
          Alcotest.test_case "non_http_autolink_followed_by_tag" `Quick
            test_non_http_autolink_followed_by_tag;
          Alcotest.test_case "case_insensitive_scheme_autolink" `Quick
            test_case_insensitive_scheme_autolink;
          Alcotest.test_case "bare_url_https" `Quick test_bare_url_https;
          Alcotest.test_case "bare_url_http" `Quick test_bare_url_http;
          Alcotest.test_case "bare_url_mailto" `Quick test_bare_url_mailto;
          Alcotest.test_case "bare_email_autolink" `Quick test_bare_email_autolink;
          Alcotest.test_case "bare_url_with_parens" `Quick test_bare_url_with_parens;
          Alcotest.test_case "bare_url_excludes_trailing_period" `Quick
            test_bare_url_excludes_trailing_period;
          Alcotest.test_case "bare_url_excludes_trailing_comma" `Quick
            test_bare_url_excludes_trailing_comma;
          Alcotest.test_case "bare_url_fragment_not_tag" `Quick
            test_bare_url_fragment_not_tag;
          Alcotest.test_case "bare_url_fragment_then_tag" `Quick
            test_bare_url_fragment_then_tag;
          Alcotest.test_case "bare_url_stops_at_bracket" `Quick
            test_bare_url_stops_at_bracket;
        ] );
    ]
