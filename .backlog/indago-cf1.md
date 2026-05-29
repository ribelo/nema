---
id: indago-cf1
title: "Config TOML loading and layering"
status: open
priority: 1
issue_type: task
created_at: 2026-05-27T23:51:00.000Z
created_by: codex
dependencies:
  - issue_id: indago-cf1
    depends_on_id: indago-xuc
    type: parent-child
    created_at: 2026-05-27T23:51:00.000Z
    created_by: codex
---

# Config TOML loading and layering

## description

Load Indago TOML config from $XDG_CONFIG_HOME/indago/config.toml and <vault>/.indago/config.toml, then layer per-vault values over global values over compiled defaults.

## acceptance criteria

Config.load applies per-key layering for supported current keys. Malformed config fails loudly. Tests prove local values override global values while unrelated global values fall through.
