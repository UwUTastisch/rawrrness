# 0005. Broker via request files, not sockets

- Status: Accepted
- Date: 2026-11-27

## Context
Head sessions must ask for child sessions, and the broker must know who is asking without
trusting the request. `broker-check.sh` showed that SELinux (enforcing) blocks a container from
connecting to a socket owned by a host process; with labelling disabled it works.

## Decision
Each session that may spawn has `requests/` and `responses/` in its own socket folder. A
`rawrr-broker@<id>.path` unit (DirectoryNotEmpty) starts `rawrr-broker@<id>.service`, which runs
`rawrr serve-broker <id>`. The caller is `<id>`. Request files are opened with O_NOFOLLOW,
size-limited and deleted after reading; responses are written atomically.

Rejected: a custom SELinux module or `label=disable` (weakens the layer that did its job);
`Accept=yes` sockets (same SELinux problem, identity less direct).

## Consequences
SELinux stays untouched. The broker only runs when asked, and the unit can be sandboxed by
systemd. A round trip takes a fraction of a second, which is fine for agents. Tested:
identity holds even when a session claims to be another.
