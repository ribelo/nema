# Planning work in Nema

Planning is turning vague intent into executable backlog items. This is the
*workflow*; it sits on the backlog data model in [backlog.md](backlog.md) (the
`task`/`epic` kinds, `depends_on`, `part_of`, and the `ready`/`blocked`
queries). Read that for config and mechanics — this file does not repeat them.

## The bar

A `task` note is **ready** when an implementer can act on it from the note
alone, without chat history. Encode the agreement in the note, not the
conversation.

## Anatomy of a planned item

Frontmatter carries the queryable contract; the body carries the prose. Keep
each planning concept in one place:

```markdown
---
kind: task
status: open
priority: 1
epic: "[[epics/auth-overhaul]]"
depends_on: ["[[tasks/define-session-schema]]"]
---
# Persist notification preferences

## Problem
What is broken or missing, and why it matters now.

## Design
Chosen approach, boundaries, tradeoffs, what is out of scope.

## Acceptance criteria
Observable outcomes a reviewer can verify — true under any implementation.
```

`Problem`/`Design`/`Acceptance criteria` are body sections, so they are
BM25/vector searchable. Status, priority, and dependencies are frontmatter, so
they drive the graph queries.

## Workflow

1. **Ground first.** Before creating items, search for prior and adjacent work:
   `nema query "auth session middleware"`, then `nema graph backlinks <id>` to
   see what already references a note.
2. **Model structure with edges, not prose.** A multi-deliverable goal is an
   `epic`; child tasks link to it via `part_of`. Real ordering is a
   `depends_on` edge, never a sentence.
3. **Define done as acceptance criteria** in the body. If you cannot write
   verifiable criteria, the item is not ready.
4. **Decompose** until each task is one concrete slice an implementer can start
   immediately. Replace "finish the rest" with named slices.
5. **Track readiness** with the `ready`/`blocked` recipes in
   [backlog.md](backlog.md); promote tasks as their blockers reach `done`.

## Decomposition cues

- Span multiple deliverables or subsystems → an `epic` with child tasks.
- Independent, separately verifiable work → split into tasks with explicit
  `depends_on` edges.
- Small coherent slice → keep one task; do not add bookkeeping.

## Verifying the plan

```sh
# Tasks missing acceptance criteria are not ready — find empty/short bodies
nema cypher "MATCH (t:Note) WHERE t.kind='task' AND t.status='open'
             RETURN t.id AS id, t.title AS title"
# then `nema note show <id>` to confirm each has Problem/Design/Acceptance.

# Epics whose children are all done are candidates to close
nema cypher "MATCH (c:Note)-[:part_of]->(e:Note)
             WITH e, collect(c.status) AS s
             WHERE ALL(x IN s WHERE x = 'done')
             RETURN e.id AS id"
```
