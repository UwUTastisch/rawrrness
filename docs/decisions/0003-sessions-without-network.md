# 0003. Sessions without network, one forwarder each

- Status: Accepted
- Date: 2026-11-27

## Context
Sessions must reach model servers listening on the host's 127.0.0.1, and nothing else.
`host-check.sh` showed that neither bridge networks nor `host.containers.internal` reach a
service bound to host loopback; `pasta -T` and `--map-host-loopback` do.

## Decision
Sessions run with `--network none`. Each session gets a forwarder container on pasta with one
`-T` per entry in `LLM_PORTS`. They talk through unix sockets in `data/sessions/<id>/sock`;
relays inside the session turn them back into `127.0.0.1:<port>`. Published ports travel the
other way through the forwarder. The `open` profile uses pasta directly.

## Consequences
No shared network segment between sessions (`isolation-check.sh`: no foreign files, sockets,
processes or raw sockets). Costs one small forwarder per session. opencode's config keeps
pointing at `127.0.0.1`, so nothing in it depends on rawrrness.
