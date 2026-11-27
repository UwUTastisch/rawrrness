# 0008. State in a gitignored data/ folder inside the repo

- Status: Accepted
- Date: 2026-11-27

## Context
The host VM is rebuilt from scratch at times; its data disk survives rebuilds.

## Decision
All state lives in `data/` inside the repo, which sits on the data disk (`/data/rawrrness`).
`data/` is gitignored. The repo itself is never mounted into sessions, except `skills/`
read-only.

## Consequences
Sessions, repos and shared folders survive VM rebuilds. `git clean -x` would delete all state;
rawrr should refuse to run from a repo where `data/` is missing but sessions exist.
