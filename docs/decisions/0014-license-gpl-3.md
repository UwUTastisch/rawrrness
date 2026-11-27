# 0014. License: GPL-3.0-or-later

- Status: Accepted
- Date: 2026-11-27

## Context
The project should stay open, including forks.

## Decision
GPL-3.0-or-later. rawrr uses only Go's standard library (BSD-style, GPL-compatible). Podman,
systemd and opencode are separate programs rawrr runs, not code it links. The repo publishes
Containerfiles, not built images.

## Consequences
Nothing in the stack conflicts. Contributions must be GPL-3.0-compatible. Not legal advice.
