# Nema as a backlog / issue tracker

A backlog is just a configuration: `task` and `epic` kinds, a `status` enum, a
`depends_on` relation, and a `part_of` parent relation. Git is the history; the
note files are the source of truth. There are no backlog-specific verbs — read
views are Cypher queries, mutations are `note new`/`note update`.

See [configuration.md](configuration.md) for the mechanics of kinds, fields,
and the field→graph mapping. This file is the backlog model and its queries.

## Config

```toml
[note.kinds.epic]
folder = "epics"
extra_fields = true

[note.kinds.task]
folder = "tasks"
extra_fields = true
required = ["status"]

[note.kinds.task.fields.status]
type = "enum"
values = ["open", "blocked", "done", "dropped"]

[note.kinds.task.fields.priority]
type = "number"

[note.kinds.task.fields.depends_on]
type = "link_list"
relation = "depends_on"     # this task is blocked by → -[:depends_on]->

[note.kinds.task.fields.epic]
type = "link"
relation = "part_of"        # this task belongs to → -[:part_of]-> epic
```

Run `nema rebuild` after adding these. The Cypher recipes below assume the DB
has been rebuilt with this config, so `status` is a `Note` column and
`depends_on`/`part_of` are relationship tables.

## Create and transition items

```sh
nema note new "Add sandbox enforcement" --kind task \
  --frontmatter status=open --frontmatter priority=1 \
  --frontmatter epic="[[epics/security]]" --edit

nema note update tasks/add-sandbox-enforcement --frontmatter status=done
nema sync
```

`note update` merges frontmatter (supplied keys overwrite, others kept).
A `depends_on` edit must resupply the whole list. `description`, `design`, and
acceptance criteria live in the note **body** as markdown headings — fully
BM25/vector searchable via `search`/`query`.

## Derived views (read-only Cypher)

```sh
# OPEN, highest priority first
nema cypher "MATCH (t:Note) WHERE t.kind='task' AND t.status='open'
             RETURN t.id AS id, t.priority AS priority, t.title AS title
             ORDER BY priority"

# READY — open tasks whose every depends_on target is done
nema cypher "MATCH (t:Note) WHERE t.kind='task' AND t.status='open'
             OPTIONAL MATCH (t)-[:depends_on]->(b:Note)
             WITH t, collect(b.status) AS blockers
             WHERE NONE(s IN blockers WHERE s <> 'done')
             RETURN t.id AS id"

# BLOCKED — open tasks with at least one unfinished blocker
nema cypher "MATCH (t:Note)-[:depends_on]->(b:Note)
             WHERE t.kind='task' AND t.status='open' AND b.status <> 'done'
             RETURN DISTINCT t.id AS id"

# CHILDREN of an epic
nema cypher "MATCH (t:Note)-[:part_of]->(e:Note {id: \$epic})
             RETURN t.id AS id, t.status AS status" --param=epic=epics/security

# STATUS rollup
nema cypher "MATCH (t:Note) WHERE t.kind='task'
             RETURN t.status AS status, count(t) AS n"

# Search the bodies for prior work before creating a new task
nema query "worker sandbox tool restriction"
```

## Notes

- `priority` is a `number` column, so `ORDER BY priority` and `WHERE priority <= 1`
  work directly.
- Dependencies are edges, so cycle detection and multi-hop blocker chains are
  expressible with variable-length `-[:depends_on*]->` patterns.
- For the planning *workflow* (acceptance criteria, decomposition, the "ready
  means implementable" bar) on top of this model, see
  [planning.md](planning.md).
