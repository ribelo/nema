---
kind: requirement
tags: [graph, schema, index, facts]
---
# Graph schema

## Intent
Nema stores *facts observable from Markdown*, not domains. The physical schema
is fixed and domain-agnostic: it never changes when a new use (issues, wiki,
recipes, anything) appears. There is no privileged document classification —
a `kind`/`type` in frontmatter is just a property. Documents, sections, blocks,
tags, every frontmatter/inline property (projected generically with its path
and observed type), and references (first-class, with optional resolution) are
the native facts. All meaning beyond these facts lives in optional
interpretation (see `profiles-and-views`) and in callers, never in the schema.

## Requirements
- The system shall declare all node and relationship tables at initialization; the database shall not be treated as schemaless. ^schm-71jc
- The fixed node tables shall be exactly `Document`, `Section`, `Block`, `Property`, `Reference`, `Tag`, `OpaqueContent`, `SearchChunk`, `EmbeddingCache`, and `Meta`. ^schm-node
- The fixed relationship tables shall be exactly `HasSection`, `ParentSection`, `HasBlock`, `HasProperty`, `HasReference`, `HasOpaqueContent`, `Tagged`, `ParentTag`, `ResolvesToDocument`, `ResolvesToSection`, `ResolvesToBlock`, and `HasSearchChunk`. ^schm-rels
- `HasSection` shall connect Document to Section; `ParentSection` Section to Section; `HasBlock` Document to Block; `HasProperty` Document to Property; `HasReference` Document to Reference; `HasOpaqueContent` Document to OpaqueContent; `Tagged` Document to Tag; and `ParentTag` Tag to Tag. ^schm-end1
- `ResolvesToDocument`, `ResolvesToSection`, and `ResolvesToBlock` shall connect Reference to their named target type, and `HasSearchChunk` shall connect Section to SearchChunk. ^schm-end2
- `Tagged` shall carry exactly one `origin STRING` property whose value is `frontmatter` or `inline`; every other fixed relationship table shall carry no properties. ^schm-rprp
- Link and embed graph queries shall traverse Reference kind and resolution relationships, and the schema shall not duplicate them as direct Document-to-target link or embed relationships. ^schm-nlnk
- Sync and Rebuild jobs, process identity, and instance-registry data shall not be stored as graph facts or in the Ladybug database. ^schm-opst
- The system shall load the json, full-text, and vector database extensions on every connection, and a missing extension shall be a startup failure rather than a runtime fallback. ^schm-ws93
- The physical schema shall be fixed and independent of configuration; no configuration shall add, remove, or alter any table, column, or relationship label. ^schm-diif
- The system shall not store a privileged document classification; a `kind` or `type` present in frontmatter shall be treated as an ordinary property with no schema-level meaning. ^schm-tf6t
- The system shall identify a Document by its normalized Vault path; when that path changes, the old Document shall be deleted and a new Document created. ^schm-xog7
- `Document` columns shall be exactly `path STRING PRIMARY KEY`, `title STRING`, `source STRING`, `frontmatter STRING`, `content_hash STRING`, and `state STRING`, where `frontmatter` stores JSON text (or the JSON null literal) so node values remain exportable through Ladybug Arrow. ^schm-doc1
- `Document.state` shall be exactly `current` or `stale`, and `Document.frontmatter` shall be JSON null when frontmatter is absent. ^schm-doc2
- The system shall derive `Document.title` from a string-valued frontmatter `title`, otherwise from the first H1's plain text, otherwise from the Markdown filename stem. ^schm-titl
- The system shall store `Document.title` for search and graph output as a derived display value and shall not use it as Document identity. ^schm-tdsp
- Every Document node shall record whether its indexed representation is current or stale. ^schm-6e8i
- `Section` columns shall be exactly `id STRING PRIMARY KEY`, `document_path STRING`, `level INT64`, `heading STRING`, `heading_breadcrumb STRING`, `byte_start INT64`, `byte_end INT64`, `text STRING`, and `content_hash STRING`. ^schm-sec1
- `Block` columns shall be exactly `id STRING PRIMARY KEY`, `document_path STRING`, `block_id STRING`, `byte_start INT64`, `byte_end INT64`, and `text STRING`. ^schm-blk1
- The system shall persist each document's full original frontmatter unchanged. ^schm-h4vf
- The system shall project every frontmatter and inline property as a metadata record carrying its RFC 6901 JSON Pointer path, ordinal, and observed type, without coercing values to a declared type. ^schm-vzjn
- Each Property shall store its `origin`, RFC 6901 `path`, `ordinal`, `value_type`, and one lossless JSON `value`, and the schema shall not add parallel nullable scalar-value or configuration-derived typed columns. ^schm-pval
- `Property.origin` shall be exactly `frontmatter` or `inline`. ^schm-porg
- `Property` columns shall be exactly `id STRING PRIMARY KEY`, `document_path STRING`, `origin STRING`, `path STRING`, `ordinal INT64`, `value_type STRING`, and `value STRING`, where `value` stores JSON text for the observed value. ^schm-prp1
- `Property.value_type` shall be exactly `object`, `array`, `null`, `string`, `number`, `boolean`, or `date`. ^schm-pty1
- A projected frontmatter Property whose observed type is `number` shall carry one validated canonical JSON number lexeme; malformed numeric AST values shall fail projection rather than be emitted as invalid JSON or silently retyped as strings. ^schm-pnum
- A Property path shall use the empty string for its value root, `/`-prefixed reference tokens, `~0` for a literal `~`, `~1` for a literal `/`, and zero-based decimal array indexes as defined by RFC 6901. ^schm-jp69
- The system shall project object, array, explicit-null, and scalar Property values so queries can distinguish a missing path from an empty container or explicit null. ^schm-o3jj
- The system shall record each link, embed, and property-valued document reference as a first-class reference carrying its origin, path, raw target, and optional resolution to a document, section, or block. ^schm-pz6h
- Each Reference shall store its source Document, source byte range, origin, raw target, display text, reference kind, and parsed fragment. ^schm-rfld
- `Reference` columns shall be exactly `id STRING PRIMARY KEY`, `document_path STRING`, `byte_start INT64`, `byte_end INT64`, `origin STRING`, nullable `property_path STRING`, `raw_target STRING`, nullable `display_text STRING`, `kind STRING`, `fragment_kind STRING`, and nullable `fragment STRING`. ^schm-ref1
- `Reference.kind` shall be exactly `link`, `embed`, or `property`, and `Reference.fragment_kind` shall be exactly `none`, `heading`, or `block`. ^schm-ren1
- `Reference.origin` shall be exactly `wikilink`, `markdown_link`, `frontmatter`, or `inline`, independently of Reference kind. ^schm-rorg
- A resolved Reference shall point through a fixed resolution relationship to exactly one Document, Section, or Block, and an unresolved Reference shall retain no fabricated target node. ^schm-rres
- The system shall not create dedicated attributed or non-binary relationship structures; it shall preserve that information as structured Property values unless the Markdown contains an actual Obsidian link or embed. ^schm-4lth
- The system shall create a section for every heading-section of a document and a synthetic top-level section for non-whitespace pre-heading or headingless content; when headings exist, the system shall not create a searchable synthetic section solely for leading whitespace. ^schm-5tkz
- The system shall persist each Document's complete original Markdown bytes and the source positions of opaque content so a future interpreter can derive additional facts without rereading a historical Vault version. ^schm-src2
- Each OpaqueContent record shall store its Document, source byte range, raw source slice, and a generic syntax hint known by the core parser, and shall store no plugin-owned interpretation. ^schm-opaq
- `OpaqueContent` columns shall be exactly `id STRING PRIMARY KEY`, `document_path STRING`, `byte_start INT64`, `byte_end INT64`, `syntax_hint STRING`, and `raw_source STRING`. ^schm-opa1
- Adding a future plugin interpreter shall not require changing the physical schema or recreating the factual Corpus; the interpreter may backfill facts into the existing generic schema from persisted source and opaque content. ^schm-plg2
- The system shall identify tags by their Unicode case-folded spelling while preserving the first observed spelling for display. ^tags-cf01
- The system shall select Tag display spelling from the first occurrence ordered by normalized Vault path and source byte offset. ^tags-disp
- When the occurrence supplying Tag display spelling disappears, the system shall recompute display spelling from remaining occurrences using the same deterministic order. ^tags-recp
- `Tag` columns shall be exactly `key STRING PRIMARY KEY` and `display STRING`. ^tags-col1
- When a tag contains `/`, the system shall represent each nested tag and its immediate parent relationship. ^tags-nst1
- A graph query for a parent tag shall include Documents tagged with any descendant of that parent. ^tags-qry1
- Except for a Document whose identity is its normalized Vault path, every factual record id shall be a deterministic opaque string derived from that fact's stable tuple. ^schm-ids1
- The encoding of an opaque factual record id shall not be a public caller-constructible contract; an API shall return the id whenever a caller needs it. ^schm-ids2
- `EmbeddingCache` columns shall be exactly `key STRING PRIMARY KEY`, `embedding_config_hash STRING`, and `vector FLOAT[dimensions]`. ^schm-ecol
- Every SearchChunk shall belong to exactly one Section, and every Section shall have at least one SearchChunk. ^schm-lcfs
- `SearchChunk` columns shall be exactly `id STRING PRIMARY KEY`, `section_id STRING`, `byte_start INT64`, `byte_end INT64`, `text STRING`, `search_text STRING`, `embedding_key STRING`, `embedding_input_changed_at TIMESTAMP`, and nullable `embedding FLOAT[dimensions]`. ^schm-xzf0
- Each SearchChunk shall retain its exact UTF-8 Markdown source slice in `text`, and its byte range shall identify that slice in its Document source. ^schm-6itj
- Each SearchChunk id shall be a deterministic opaque string returned by search hits. ^schm-1xxx
- BM25 and vector retrieval shall use the same SearchChunk identity. ^schm-ntmq
- `Meta` columns shall be exactly `id STRING PRIMARY KEY`, `corpus_generation INT64`, `embedding_config_hash STRING`, nullable `embedding_generation INT64`, and `embedding_ready BOOL`. ^schm-mcol
- `Meta` shall contain exactly one row whose id is `meta`, and `embedding_generation` shall be null when no complete vector set is published. ^schm-meta
- If the derived database does not satisfy the one current fixed physical schema, then the service shall fail loudly and require a rebuild rather than migrate, translate, or infer a historical shape. ^schm-nu8b
- If the physical database contains missing, extra, or wrongly typed schema objects, then rebuild shall fail loudly and instruct the operator to delete and recreate the disposable derived database rather than infer or migrate that state. ^schm-rcrt
