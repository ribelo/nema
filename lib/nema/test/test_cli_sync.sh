#!/usr/bin/env bash
set -euo pipefail

exe="$(realpath "$1")"
export LD_LIBRARY_PATH="$(dirname "$exe")${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

workspace="$(mktemp -d "${TMPDIR:-/tmp}/nema-cli-sync.XXXXXX")"
uninitialized="$(mktemp -d "${TMPDIR:-/tmp}/nema-cli-uninitialized.XXXXXX")"
structural_failure_workspace="$(mktemp -d "${TMPDIR:-/tmp}/nema-cli-sync-fail.XXXXXX")"
trap 'rm -rf "$workspace" "$uninitialized" "$structural_failure_workspace"' EXIT

unset OPENROUTER_API_KEY

mkdir -p "$workspace/.nema"
cat >"$workspace/.nema/config.toml" <<'TOML'
default_vault = "root"

[files]
respect_gitignore = true

[embedding]
enabled = false
batch_size = 16
concurrency = 4

[vaults.root]
path = "."

[note.kinds.note]
folder = "."
extra_fields = true
TOML

"$exe" init "$workspace" >/dev/null

cat >"$workspace/a.md" <<'MD'
---
kind: note
---
# A

alpha body
MD

cat >"$workspace/b.md" <<'MD'
---
kind: note
---
# B

beta body
MD

sync_human="$("$exe" sync --workspace "$workspace")"
grep -q "synced:" <<<"$sync_human"
grep -q "files_indexed=2" <<<"$sync_human"

"$exe" sync --workspace "$workspace" --check --json >"$workspace/check-clean.json"
grep -q '"kind":"sync"' "$workspace/check-clean.json"
grep -q '"mode":"check"' "$workspace/check-clean.json"
grep -q '"stale":false' "$workspace/check-clean.json"

cat >"$workspace/a.md" <<'MD'
---
kind: note
---
# A

changed alpha body
MD
rm "$workspace/b.md"

set +e
"$exe" sync --workspace "$workspace" --check --json >"$workspace/check-stale.json"
status="$?"
set -e
[ "$status" -ne 0 ]
grep -q '"stale":true' "$workspace/check-stale.json"
grep -q '"files_changed":1' "$workspace/check-stale.json"
grep -q '"files_deleted":1' "$workspace/check-stale.json"

"$exe" sync --workspace "$workspace" --json >"$workspace/sync-apply.json"
grep -q '"mode":"apply"' "$workspace/sync-apply.json"
grep -q '"files_deleted":1' "$workspace/sync-apply.json"

"$exe" sync --workspace "$workspace" --check --json >"$workspace/check-after.json"
grep -q '"stale":false' "$workspace/check-after.json"

"$exe" doctor --workspace "$workspace" --json >"$workspace/doctor-disabled.json"
grep -q '"id":"embedding_config"' "$workspace/doctor-disabled.json"
grep -q '"status":"skipped"' "$workspace/doctor-disabled.json"
grep -q '"embeddings are disabled in config"' "$workspace/doctor-disabled.json"
! grep -q '"id":"openrouter_key"' "$workspace/doctor-disabled.json"

"$exe" init "$structural_failure_workspace" >/dev/null
sed -i 's/enabled = false/enabled = true/' "$structural_failure_workspace/.nema/config.toml"
cat >"$structural_failure_workspace/bad.md" <<'MD'
---
kind: missing-kind
---
# Bad

body
MD

set +e
"$exe" sync --workspace "$structural_failure_workspace" --json \
  >"$structural_failure_workspace/sync-structural-failure.out" \
  2>"$structural_failure_workspace/sync-structural-failure.err"
status="$?"
set -e
[ "$status" -eq 70 ]
grep -q '"files_failed":1' "$structural_failure_workspace/sync-structural-failure.out"
grep -q "unknown kind" "$structural_failure_workspace/sync-structural-failure.err"
! grep -q "OPENROUTER_API_KEY" "$structural_failure_workspace/sync-structural-failure.err"
! grep -q '"phase":"embedding"' "$structural_failure_workspace/sync-structural-failure.out"

set +e
"$exe" search --workspace "$workspace" $'bad\001query' >"$workspace/search-invalid.out" 2>"$workspace/search-invalid.err"
status="$?"
set -e
[ "$status" -eq 64 ]
grep -q "control characters" "$workspace/search-invalid.err"

set +e
"$exe" vsearch --workspace "$workspace" alpha >"$workspace/vsearch-disabled.out" 2>"$workspace/vsearch-disabled.err"
status="$?"
set -e
[ "$status" -eq 64 ]
grep -q "requires embeddings" "$workspace/vsearch-disabled.err"

note_path="$("$exe" note new --workspace "$workspace" --kind note "CLI Note")"
"$exe" cypher --workspace "$workspace" --json "MATCH (n:Note) WHERE n.title = 'CLI Note' RETURN count(n) AS count" >"$workspace/note-new.json"
grep -q '"count":1' "$workspace/note-new.json"

"$exe" note update --workspace "$workspace" --frontmatter "title=CLI Updated" "$note_path" >/dev/null
"$exe" cypher --workspace "$workspace" --json "MATCH (n:Note) WHERE n.title = 'CLI Updated' RETURN count(n) AS count" >"$workspace/note-update.json"
grep -q '"count":1' "$workspace/note-update.json"

mkdir -p "$uninitialized/cwd" "$uninitialized/xdg/nema"
printf 'vault_root = "/tmp/old-nema-config"\n' >"$uninitialized/xdg/nema/config.toml"

set +e
(
  cd "$uninitialized/cwd"
  XDG_CONFIG_HOME="$uninitialized/xdg" "$exe" search "missing workspace"
) >"$workspace/uninitialized.out" 2>"$workspace/uninitialized.err"
status="$?"
set -e

[ "$status" -eq 64 ]
grep -q "workspace is not initialized" "$workspace/uninitialized.err"
grep -q "nema init" "$workspace/uninitialized.err"
grep -q "unknown config key: vault_root" "$workspace/uninitialized.err"
