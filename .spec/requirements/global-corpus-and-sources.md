---
kind: requirement
tags: [corpus, vault, index, graph]
---
# Vault and corpus

## Intent
Nema maintains one index and one graph — the Corpus — representing the current
reconciled state of one Obsidian-compatible Vault. It is a live knowledge
collection, not an archive of content as it looked when added. The Vault's
Markdown files are authoritative; the database is derived and rebuildable. V1
indexes only content addressed through the Vault, including a disjoint
directory target logically mounted through a supported symlink.

## Requirements
- The system shall operate over exactly one configured Vault. ^vlt-jtt2
- When `nema init ABSOLUTE_VAULT_PATH` is invoked, the system shall store that path as the Service's configured Vault in user-level configuration. ^vlt-wf3z
- When `nema init ABSOLUTE_VAULT_PATH` succeeds, the system shall not create the database, start the Service, or reconcile the Vault. ^cfg-ug19
- If Nema is already initialized, then `nema init` shall fail without changing the existing configuration. ^cfg-dd7r
- If `ABSOLUTE_VAULT_PATH` does not name an existing directory, then `nema init` shall fail without creating the path. ^vlt-p56o
- The system shall accept an existing directory as the Vault without requiring an `.obsidian/` directory. ^vlt-i91r
- The system shall exclude the `.obsidian/` directory from the Corpus. ^vlt-70ve
- The system shall not derive indexing or query behavior from configuration stored under `.obsidian/`. ^vlt-i6wg
- The system shall recursively index every regular `.md` file beneath the Vault root except files under `.obsidian/`, regardless of `.gitignore`, hidden-directory, `node_modules`, or other project conventions. ^vlt-9n31
- When a directory symlink beneath the Vault points to a fully disjoint directory, the system shall treat its target as logically mounted at the symlink's Vault path and shall index and watch eligible Markdown beneath it. ^vlt-sym1
- If a directory symlink creates a loop, points to a parent, or points to another location already reachable inside the Vault, then the system shall exclude it and report an explicit diagnostic. ^vlt-sym2
- The system shall not index or watch Markdown through a file symlink. ^vlt-sym3
- Vault enumeration and recursive watch establishment shall use one canonical traversal and one symlink/exclusion policy; the watcher shall arm directories discovered by that traversal rather than implement a second filesystem walk. ^vlt-top1
- If a Vault `.md` file is not valid UTF-8, then the system shall handle it as an isolated malformed file and report its path and decoding error. ^vlt-k2jx
- Vault source content shall be read only through the vault-relative, final-component-no-follow read boundary; the library shall not expose an arbitrary absolute-path content reader. ^vlt-rd1
- A Vault source-content read shall construct one lazy typed Eta effect covering the no-follow open, regular-file check, complete read, and UTF-8 validation; none of those operations shall run while the effect is assembled. ^vlt-eff1
- Full Vault enumeration shall construct one lazy typed Eta effect covering directory traversal, metadata reads, symlink handling, containment checks, and diagnostics; none of those operations shall run while the effect is assembled. ^vlt-eff2
- Filesystem failures at Vault, configuration, durable-state, watcher, lock, and lifecycle boundaries shall report the failed operation, its argument when present, and the OS-provided cause rather than presenting the syscall argument as the error message. ^vlt-io1
- The system shall not exclude a Vault `.md` file from indexing because of its file size. ^vlt-0pvi
- The system shall maintain exactly one index and one graph for the configured Vault. ^src-nzlg
- The system shall treat Markdown files as authoritative and the database as derived state that can be discarded and rebuilt without loss of authoritative content. ^src-ngga
- After reconciliation, the system shall represent the current state of the Markdown selected by the user rather than the state in which that Markdown was first added. ^src-gi49
- The system shall operate directly on an existing Obsidian vault without requiring import, export, copying, or format conversion. ^src-w5sp
- While the service is running, the system shall leave the same Vault directly usable by Obsidian. ^src-x13r
- The system shall index the Markdown documents beneath the configured Vault into the Corpus. ^src-ecot
- The system shall index the Vault's Markdown without requiring any document to declare a kind. ^src-iz5s
- The system shall index the Vault's content as given, without judging, weighting, or filtering it by content quality. ^src-4tpj
- Except for a disjoint directory target logically mounted through a supported Vault symlink, the system shall not index or query Markdown outside the configured Vault in V1. ^vlt-0vo4
