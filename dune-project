(lang dune 3.21)

(generate_opam_files true)

(name indago)

(package
 (name indago)
 (synopsis "Markdown parser and query engine for linked notes")
 (description
  "Indago parses Obsidian-style markdown (wikilinks, frontmatter, tags, block references) and provides search and traversal over the resulting knowledge graph. Latin for investigation, inquiry, tracking down.")
 (depends
  (ocaml (>= 5.1))
  (dune (>= 3.0))
  cmdliner
  eta
  eta_ai
  eta_ai_openrouter
  eta_http
  eta_ladybug
  toml
  uucp
  uutf
  yojson
  (alcotest :with-test)))
