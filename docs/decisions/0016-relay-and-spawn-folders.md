# 0016. Relay sockets and the spawn mailbox in separate folders

- Status: Accepted
- Date: 2026-11-27

## Context
Each session had one folder, `sock/` (`/run/rawrr` inside), for two unrelated things: the relay
sockets shared with the forwarder (decision 0003) and, for heads, the request and response
files of the broker (decision 0005). The name made the mailbox look like logs or sockets, and
the forwarder could see the mailbox although it never needs it.

## Decision
Two folders. `relay/` is mounted at `/run/rawrr/relay` in the session and `/relay` in the
forwarder. `spawn/` with `drafts/`, `requests/`, `responses/` exists for heads only, mounted at
`/run/rawrr/spawn` in the session and nowhere else. This supersedes the folder names in 0003 and
0005; their decisions stand.

## Consequences
Each path says what it is for, and the forwarder sees only sockets. Sessions created before
this change have the old layout: remove and recreate them.
