# 0009. opencode's default paths, enforced settings in /etc/opencode

- Status: Accepted
- Date: 2026-11-27

## Context
Agents may change their config and write their own skills, and that should be visible afterwards.
Some settings (local models only, no sharing, no updates) must not be changeable by an agent.

## Decision
Session folders are bind-mounted onto opencode's default paths: `config/` on `~/.config/opencode`
(writable; skills go there), `runtime/` on `~/.local/share/opencode` (its database holds messages,
reasoning and tool calls). `audit.git`, outside the mounts, snapshots `config/` at start and stop
for `rawrr diff`. Enforced settings are mounted read-only into `/etc/opencode`.

## Consequences
`config-check.sh` with opencode 2.2.6: `opencode debug config` lists the layers in load order
global, project, `/etc/opencode`; the system layer comes last and wins (opencode merges later
layers over earlier ones). opencode's docs warn that settings alone can't stop an agent from
adding providers or MCP servers; sessions have no network to reach any, which covers this.
