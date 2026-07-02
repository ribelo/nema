(lang dune 3.21)

(generate_opam_files true)

(name nema)

(package
 (name nema)
 (synopsis "Markdown parser and query engine for linked notes")
 (description
  "Nema parses Obsidian-style markdown (wikilinks, frontmatter, tags, block references) and provides search and traversal over the resulting knowledge graph. Latin for investigation, inquiry, tracking down.")
 (depends
  (ocaml (>= 5.1))
  (dune (>= 3.0))
  cmdliner
  cmarkit
  eta
  eta_ai
  eta_ai_openrouter
  eta_eio
  eta_http
  eta_http_eio
  eta_ladybug
  eta_otel
  toml
  uucp
  uunf
  uutf
  yojson
  (alcotest :with-test)))
