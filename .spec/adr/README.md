# Architecture Decision Records

ADRs document changes to Indago's design that need explicit rationale beyond
what an invariant captures. Use one when:

- An invariant is being added, changed, or removed and the *why* matters.
- A choice has plausible alternatives that future readers will wonder about.
- A reversal of a previous decision needs a paper trail.

Skip an ADR when the change is fully captured by edits to
[.spec/invariants.md](../invariants.md).

## File layout

`.spec/adr/NNNN-short-slug.md`, with `NNNN` zero-padded and monotonic.
The slug is kebab-case, ≤ 6 words, in the imperative voice
(`0001-use-zettelkasten-filenames.md`, not `0001-zettelkasten-decided.md`).

## Template

```markdown
# NNNN — Short title

- Status: proposed | accepted | superseded by ADR-MMMM
- Date: YYYY-MM-DD
- Touches: inv-xxxx, inv-yyyy

## Context

What is the situation that forces a decision? What constraints apply?

## Decision

The decision, in one paragraph. State it as a present-tense fact.

## Consequences

What becomes easier, harder, impossible, or required as a result.
Include negative consequences honestly.

## Alternatives considered

One paragraph each. Why each was rejected.
```

Keep ADRs short. If an ADR runs past two screens it is doing the job of
either the invariants file or the source code.
