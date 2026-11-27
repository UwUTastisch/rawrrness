# 0011. Devices as a fixed attribute with opt-in inheritance

- Status: Accepted
- Date: 2026-11-27

## Context
Some sessions need a host device, e.g. a serial adapter at `/dev/ttyACM0`.

## Decision
`device` is a fixed attribute: only you grant it. Children inherit it only if you also set
`device-inherit=yes`. The Quadlet unit gets `AddDevice=` and `GroupAdd=keep-groups`; the host
has SELinux `container_use_devices` on, and udev gives the device to a group the `rawrr` user is in.

## Consequences
`device-check.sh`: a granted device opens in a hardened rootless session; a session without the
attribute does not see it.
