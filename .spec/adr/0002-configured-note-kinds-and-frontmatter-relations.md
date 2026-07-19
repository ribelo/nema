# 0002 - Configured note kinds and frontmatter relations

- Status: superseded by ADR-0005
- Date: 2026-06-05
- Touches: inv-k0aa, inv-k0ab, inv-k0ac, inv-k0ad, inv-n1hp, inv-g0ai, inv-g0aj, inv-g0al

## Context

Nema needs to support notes, tasks, epics, ADRs, PRDs, backlog items, and
other project memory in one vault without turning those concepts into
separate hard-coded product surfaces.

Tasks need structured fields such as status, depends_on, and epic so the
index can build a graph. At the same time, Nema should not require a schema
for every possible kind of note. The important contract is the small set of
fields a vault chooses to make queryable or relational.

The rejected shape was a dedicated task model with a nema task new command.
That would make tasks special in code while leaving every future kind to be
special again later. It also pushes Nema toward being an app rather than a
parser, indexer, and query tool.

## Decision

Nema uses explicit configured note kinds.

Every indexed markdown note normally carries frontmatter kind. The selected
vault config declares note.kinds.<kind> rules: destination folder, optional
template, required fields, whether extra fields are allowed, and typed field
rules. Field rules may declare a relation name. Link and link_list fields
with relation names become NoteRelation graph edges during indexing.

For existing vaults whose markdown files should not be rewritten, config may
explicitly declare note.kindless_kind. That setting classifies kindless files
at indexing time without editing the markdown. It is included in the rules
hash because it changes the derived graph.

nema note new is the single creation command. It requires explicit kind in
flag mode and JSON mode. The command validates the selected kind's required
fields and configured field types before writing the file.

The default config declares note, task, and epic as ordinary configured
kinds. Product code may ship these defaults, but indexing and creation do
not branch on those names.

## Consequences

- No nema task new command is needed now. Tasks are notes with kind = task
  and configured frontmatter rules.
- Vaults can add new kinds without changing OCaml code as long as they only
  need the generic field and relation machinery.
- Missing kind is a hard error unless note.kindless_kind is explicitly set
  in the selected config. Unknown kind is always a hard error. Nema does not
  infer defaults from folder, tags, or command context.
- Changing kind rules changes the meaning of the derived graph, so the
  rules hash is stored in Meta. Opening a database with a different rules
  hash fails and asks the operator to rebuild.
- LadybugDB remains schema-first. Generic NoteField rows and NoteRelation
  edges are the stable schema for configurable frontmatter.

## Alternatives considered

**Dedicated task command and task schema.** Rejected because it makes task
special in product code and repeats the same design problem for epics, PRDs,
ADRs, and future kinds.

**Implicit note kind when kind is absent.** Rejected because it hides invalid
or stale files. Nema should fail clearly at the file boundary instead of
guessing.

**Path/tag routing conventions only.** Rejected because conventions alone do
not give the indexer enough typed information to validate dependencies or
build relation edges reliably.
