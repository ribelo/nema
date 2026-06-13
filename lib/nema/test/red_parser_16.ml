open Nema

let parse_doc source =
  match Parser.parse source with
  | Ok doc -> doc
  | Error e -> Alcotest.failf "parse failed: %a" Parse_error.pp e

let frontmatter source =
  match (parse_doc source).Ast.frontmatter with
  | Some fm -> fm
  | None -> Alcotest.fail "expected frontmatter"

let single_field source =
  match (frontmatter source).Ast.fields with
  | [ (_, value) ] -> value
  | fields -> Alcotest.failf "expected one frontmatter field, got %d" (List.length fields)

let rec pp_yaml fmt = function
  | Ast.Yaml_null -> Format.fprintf fmt "null"
  | Ast.Yaml_bool b -> Format.fprintf fmt "bool %b" b
  | Ast.Yaml_number s -> Format.fprintf fmt "number %S" s
  | Ast.Yaml_date s -> Format.fprintf fmt "date %S" s
  | Ast.Yaml_string s -> Format.fprintf fmt "string %S" s
  | Ast.Yaml_list xs ->
      Format.fprintf fmt "@[<2>[%a]@]"
        (Format.pp_print_list ~pp_sep:(fun fmt () -> Format.fprintf fmt "; ") pp_yaml)
        xs
  | Ast.Yaml_object fields ->
      Format.fprintf fmt "@[<2>{%a}@]"
        (Format.pp_print_list ~pp_sep:(fun fmt () -> Format.fprintf fmt "; ")
           (fun fmt (k, v) -> Format.fprintf fmt "%S: %a" k pp_yaml v))
        fields

let yaml = Alcotest.testable pp_yaml Ast.equal_yaml

let check_scalar name source expected =
  Alcotest.check yaml name expected (single_field source)

let expect_error name source =
  match Parser.parse source with
  | Ok _ -> Alcotest.failf "%s: expected parse error" name
  | Error _ -> ()

(* Invalid ISO-shaped dates should be ordinary strings, not Yaml_date. *)
let test_invalid_dates_are_strings () =
  let dates =
    [ "2026-13-01"; "2026-00-15"; "2026-02-30"; "2026-04-31"; "2026-05-32"; "0000-00-00" ]
  in
  List.iter
    (fun date ->
      let source = Printf.sprintf "---\ndate: %s\n---\nbody\n" date in
      check_scalar ("invalid date " ^ date) source (Ast.Yaml_string date))
    dates

(* YAML 1.1 boolean aliases are currently treated as plain strings. *)
let test_yes_no_are_booleans () =
  check_scalar "yes -> true" "---\nkey: yes\n---\nbody\n" (Ast.Yaml_bool true);
  check_scalar "no -> false" "---\nkey: no\n---\nbody\n" (Ast.Yaml_bool false);
  check_scalar "YES -> true" "---\nkey: YES\n---\nbody\n" (Ast.Yaml_bool true);
  check_scalar "NO -> false" "---\nkey: NO\n---\nbody\n" (Ast.Yaml_bool false)

let test_on_off_are_booleans () =
  check_scalar "on -> true" "---\nkey: on\n---\nbody\n" (Ast.Yaml_bool true);
  check_scalar "off -> false" "---\nkey: off\n---\nbody\n" (Ast.Yaml_bool false)

let test_y_n_are_booleans () =
  check_scalar "y -> true" "---\nkey: y\n---\nbody\n" (Ast.Yaml_bool true);
  check_scalar "n -> false" "---\nkey: n\n---\nbody\n" (Ast.Yaml_bool false)

(* Plain scalars that happen to start with alias/anchor/tag indicators should
   remain strings when they are not actually YAML references. *)
let test_asterisk_emphasis_is_string () =
  check_scalar "emphasis" "---\nkey: *bold*\n---\nbody\n" (Ast.Yaml_string "*bold*")

let test_ampersand_entity_is_string () =
  check_scalar "html entity" "---\nkey: &copy;\n---\nbody\n" (Ast.Yaml_string "&copy;")

(* Double-quoted escape sequences that are not yet implemented. *)
let test_backspace_escape () =
  let expected = "a" ^ String.make 1 (Char.chr 8) ^ "c" in
  check_scalar "backspace escape" "---\nkey: \"a\\bc\"\n---\nbody\n" (Ast.Yaml_string expected)

let test_form_feed_escape () =
  let expected = "a" ^ String.make 1 (Char.chr 12) ^ "c" in
  check_scalar "form feed escape" "---\nkey: \"a\\fc\"\n---\nbody\n" (Ast.Yaml_string expected)

let test_8_hex_unicode_escape () =
  (* \U0001F600 should decode to U+1F600. *)
  check_scalar "8-hex unicode escape" "---\nkey: \"\\U0001F600\"\n---\nbody\n"
    (Ast.Yaml_string "\xF0\x9F\x98\x80")

let test_surrogate_pair_unicode_escape () =
  (* \uD83D\uDE00 is the UTF-16 surrogate pair for U+1F600. *)
  check_scalar "surrogate pair" "---\nkey: \"\\uD83D\\uDE00\"\n---\nbody\n"
    (Ast.Yaml_string "\xF0\x9F\x98\x80")

(* Malformed or incomplete scalars should be rejected. *)
let test_invalid_unicode_escape_rejected () =
  expect_error "invalid unicode escape" "---\nkey: \"\\u00GH\"\n---\nbody\n"

let test_unterminated_double_quote_rejected () =
  expect_error "unterminated double quote" "---\nkey: \"open\n---\nbody\n"

let test_unterminated_single_quote_rejected () =
  expect_error "unterminated single quote" "---\nkey: 'open\n---\nbody\n"

let test_unclosed_flow_object_rejected () =
  expect_error "unclosed flow object" "---\nkey: {a: 1\n---\nbody\n"

let test_unclosed_flow_list_rejected () =
  expect_error "unclosed flow list" "---\nkey: [a, b\n---\nbody\n"

let test_bare_alias_indicator_rejected () =
  expect_error "bare *" "---\nkey: *\n---\nbody\n"

let test_bare_anchor_indicator_rejected () =
  expect_error "bare &" "---\nkey: &\n---\nbody\n"

let test_bare_tag_indicator_rejected () =
  expect_error "bare !" "---\nkey: !\n---\nbody\n"

(* Invalid dates inside flow collections should not be coerced to Yaml_date. *)
let test_flow_object_invalid_date_is_string () =
  check_scalar "flow object invalid date" "---\nkey: {d: 2026-13-01}\n---\nbody\n"
    (Ast.Yaml_object [ ("d", Ast.Yaml_string "2026-13-01") ])

let test_flow_list_invalid_date_is_string () =
  check_scalar "flow list invalid date" "---\nkey: [2026-13-01]\n---\nbody\n"
    (Ast.Yaml_list [ Ast.Yaml_string "2026-13-01" ])

(* YAML 1.1 special numeric literals are currently parsed as strings. *)
let test_hex_integer_is_number () =
  check_scalar "hex" "---\nkey: 0x1A\n---\nbody\n" (Ast.Yaml_number "0x1A")

let test_inf_is_number () =
  check_scalar "inf" "---\nkey: .inf\n---\nbody\n" (Ast.Yaml_number ".inf")

let test_nan_is_number () =
  check_scalar "nan" "---\nkey: .nan\n---\nbody\n" (Ast.Yaml_number ".nan")

(* Invalid dates and boolean aliases in nested / multiline / flow contexts. *)
let test_nested_object_invalid_date_is_string () =
  let source = "---\nmeta:\n  date: 2026-13-01\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("meta", Ast.Yaml_object [ ("date", value) ]) ] ->
      Alcotest.check yaml "nested invalid date" (Ast.Yaml_string "2026-13-01") value
  | _ -> Alcotest.fail "expected nested object with date field"

let test_multiline_list_invalid_date_is_string () =
  let source = "---\ndates:\n  - 2026-13-01\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("dates", Ast.Yaml_list [ value ]) ] ->
      Alcotest.check yaml "multiline invalid date" (Ast.Yaml_string "2026-13-01") value
  | _ -> Alcotest.fail "expected single-item multiline list"

let test_flow_list_yes_no_are_booleans () =
  let source = "---\nflags: [yes, no]\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("flags", Ast.Yaml_list [ value1; value2 ]) ] ->
      Alcotest.check yaml "flow list yes" (Ast.Yaml_bool true) value1;
      Alcotest.check yaml "flow list no" (Ast.Yaml_bool false) value2
  | _ -> Alcotest.fail "expected two-item flow list"

let test_nested_object_yes_is_boolean () =
  let source = "---\nmeta:\n  ok: yes\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("meta", Ast.Yaml_object [ ("ok", value) ]) ] ->
      Alcotest.check yaml "nested yes" (Ast.Yaml_bool true) value
  | _ -> Alcotest.fail "expected nested object with ok field"

let test_multiline_list_yes_is_boolean () =
  let source = "---\nflags:\n  - yes\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("flags", Ast.Yaml_list [ value ]) ] ->
      Alcotest.check yaml "multiline list yes" (Ast.Yaml_bool true) value
  | _ -> Alcotest.fail "expected single-item multiline list"

let test_flow_object_yes_is_boolean () =
  let source = "---\nmeta: {ok: yes}\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("meta", Ast.Yaml_object [ ("ok", value) ]) ] ->
      Alcotest.check yaml "flow object yes" (Ast.Yaml_bool true) value
  | _ -> Alcotest.fail "expected flow object with ok field"

let test_nested_object_ampersand_entity_is_string () =
  let source = "---\nmeta:\n  entity: &copy;\n---\nbody\n" in
  match (frontmatter source).Ast.fields with
  | [ ("meta", Ast.Yaml_object [ ("entity", value) ]) ] ->
      Alcotest.check yaml "nested ampersand entity" (Ast.Yaml_string "&copy;") value
  | _ -> Alcotest.fail "expected nested object with entity field"

let () =
  Alcotest.run "red_parser_16"
    [
      ( "invalid_dates",
        [ Alcotest.test_case "invalid dates are strings" `Quick test_invalid_dates_are_strings ] );
      ( "yaml11_booleans",
        [
          Alcotest.test_case "yes/no" `Quick test_yes_no_are_booleans;
          Alcotest.test_case "on/off" `Quick test_on_off_are_booleans;
          Alcotest.test_case "y/n" `Quick test_y_n_are_booleans;
        ] );
      ( "plain_scalar_feature_false_positives",
        [
          Alcotest.test_case "asterisk emphasis" `Quick test_asterisk_emphasis_is_string;
          Alcotest.test_case "ampersand entity" `Quick test_ampersand_entity_is_string;
        ] );
      ( "double_quoted_escapes",
        [
          Alcotest.test_case "backspace" `Quick test_backspace_escape;
          Alcotest.test_case "form feed" `Quick test_form_feed_escape;
          Alcotest.test_case "8-hex unicode" `Quick test_8_hex_unicode_escape;
          Alcotest.test_case "surrogate pair" `Quick test_surrogate_pair_unicode_escape;
        ] );
      ( "malformed_scalars_rejected",
        [
          Alcotest.test_case "invalid unicode escape" `Quick test_invalid_unicode_escape_rejected;
          Alcotest.test_case "unterminated double quote" `Quick test_unterminated_double_quote_rejected;
          Alcotest.test_case "unterminated single quote" `Quick test_unterminated_single_quote_rejected;
          Alcotest.test_case "unclosed flow object" `Quick test_unclosed_flow_object_rejected;
          Alcotest.test_case "unclosed flow list" `Quick test_unclosed_flow_list_rejected;
          Alcotest.test_case "bare *" `Quick test_bare_alias_indicator_rejected;
          Alcotest.test_case "bare &" `Quick test_bare_anchor_indicator_rejected;
          Alcotest.test_case "bare !" `Quick test_bare_tag_indicator_rejected;
        ] );
      ( "invalid_dates_in_collections",
        [
          Alcotest.test_case "flow object" `Quick test_flow_object_invalid_date_is_string;
          Alcotest.test_case "flow list" `Quick test_flow_list_invalid_date_is_string;
        ] );
      ( "yaml11_numbers",
        [
          Alcotest.test_case "hex" `Quick test_hex_integer_is_number;
          Alcotest.test_case "inf" `Quick test_inf_is_number;
          Alcotest.test_case "nan" `Quick test_nan_is_number;
        ] );
      ( "scalars_in_context",
        [
          Alcotest.test_case "nested object invalid date" `Quick test_nested_object_invalid_date_is_string;
          Alcotest.test_case "multiline list invalid date" `Quick test_multiline_list_invalid_date_is_string;
          Alcotest.test_case "flow list yes/no" `Quick test_flow_list_yes_no_are_booleans;
          Alcotest.test_case "nested object yes" `Quick test_nested_object_yes_is_boolean;
          Alcotest.test_case "multiline list yes" `Quick test_multiline_list_yes_is_boolean;
          Alcotest.test_case "flow object yes" `Quick test_flow_object_yes_is_boolean;
          Alcotest.test_case "nested object ampersand entity" `Quick test_nested_object_ampersand_entity_is_string;
        ] );
    ]
