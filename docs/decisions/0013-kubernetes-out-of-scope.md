# 0013. Kubernetes is out of scope

- Status: Accepted
- Date: 2026-11-27

## Context
Kubernetes could be interesting later. It would replace exactly the parts tested here: systemd
slices, pasta networking, the socket forwarders and Quadlet.

## Decision
No Kubernetes runtime. If it is ever needed, `podman kube generate` can export running containers
as Kubernetes YAML — a separate project, not a feature of this one.

## Consequences
The design stays small and host-specific. Revisit only with a concrete need.
