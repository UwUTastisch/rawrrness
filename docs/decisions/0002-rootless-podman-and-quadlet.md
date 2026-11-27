# 0002. Rootless Podman, sessions as Quadlet units

- Status: Accepted
- Date: 2026-11-27

## Context
Sessions are created at runtime, each with its own attributes, and children are created by other
sessions. Compose describes a fixed set of services; podman-compose is a separate project, and
docker-compose would need Podman's API socket running.

## Decision
Sessions run as rootless Podman containers. `rawrr` writes one Quadlet unit per container
(session and forwarder) plus a slice, and systemd runs them. Units live in `data/quadlet`,
symlinked into `~/.config/containers/systemd/rawrrness`.

## Consequences
systemd handles start order, restarts, boot and logs; Cockpit shows the units. Requires a
systemd user session with lingering. Tested with `quadlet-check.sh` on Podman 5.8.2: `%h` in
`Volume=`, `Network=pasta:...`, `Secret=`, `Memory=`, capabilities, `BindsTo` and
`StopWhenUnneeded`; `cgroup-check.sh`: Quadlet follows the symlinked directory.
