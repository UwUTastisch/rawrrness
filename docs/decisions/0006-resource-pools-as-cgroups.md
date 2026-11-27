# 0006. Resource pools as nested systemd slices

- Status: Accepted
- Date: 2026-11-27

## Context
A session that may spawn children should share its resources with them, not multiply them, and
several trees must not starve the host.

## Decision
All trees run under one top slice capped below the host's memory. A session with spawn rights
owns a pool: its slice. Children run in slices nested inside it, so the kernel enforces every sum;
the broker only counts what cgroups can't (sessions, depth, ports). Children get
`--oom-score-adj=500`, so a full pool kills a child before the head. Only you grant a bigger pool.

## Consequences
Overcommit inside a pool is allowed; the kernel caps the sum. Stopping a slice stops its subtree.
Tested with `cgroup-check.sh` and `pool-check.sh`: sum capped within a pool and across trees,
child limit, shared process limit, children killed first (for processes descending from the
container's main process; `podman exec` processes don't inherit the setting), kill switch.
