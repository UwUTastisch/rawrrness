# 0010. Ports on the VLAN with self-signed TLS; Cockpit as the web view

- Status: Accepted
- Date: 2026-11-27

## Context
The host sits in its own, mostly trusted VLAN. You want to reach session web UIs and a container
overview from other machines, without running a certificate authority.

## Decision
Published ports bind to `PUBLISH_ADDR` (the VM's VLAN address, or `auto`). The forwarder serves
them as TLS with one self-signed certificate per host; its fingerprint is printed once. Cockpit
with cockpit-podman is the web view.

## Consequences
Passive sniffing on the VLAN sees nothing readable; an active man-in-the-middle is possible unless
you compare the fingerprint. `isolation-check.sh`: TLS works and plain HTTP is refused; an `open`
session can't reach published ports, because pasta gives it the host's own address. Cockpit's
login is a Linux password, so the `rawrr` user's password protects it.
