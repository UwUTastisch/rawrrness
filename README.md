# rawrrness - WIP - In development

Isolated [opencode](https://opencode.ai) sessions in boxes — rootless Podman containers, one
small Go binary (`rawrr`), and systemd doing the rest. Sessions can start child sessions, share
work through folders and git, and never get more than their parent.

> **Status: first version, not yet run on a real host.** The design's risky parts are tested
> on the target host (Fedora 42, Podman 5.8.2, SELinux enforcing) by `test/host/`. The `rawrr`
> binary is covered by unit tests and a run against fake systemd/Podman (`test/fake/`); the
> first real run is `docs/first-run.md`.

## What it does

- **Sessions** are containers running opencode, created by `rawrr new` (a wizard when called
  without arguments) or by another session through the broker.
- **Each session is isolated:** own filesystem, no network (`--network none`), no capabilities
  beyond five basics, its own resource limits. Local model servers are reached through a
  per-session forwarder; nothing else is reachable.
- **Sessions form trees.** A head session may spawn children inside its own resource pool;
  children never exceed their parent. Stopping a pool stops its whole subtree.
- **Agents cooperate through git:** the project's main repo is read-only for agents; each agent
  pushes to its own outbox, the head reviews and merges.
- **You watch them in Cockpit** (logs, terminal, start/stop) and talk to them through opencode's
  web UI (TLS, password per session) or `rawrr shell`.
- **Everything an agent did stays on disk:** its opencode database (messages, reasoning, tool
  calls) and a diff of every change it made to its own config and skills.

## Quick start

```bash
make build                     # -> bin/rawrr (Go 1.24, standard library only)
bin/rawrr setup                # first run creates config/defaults.env: set LLM_PORTS, run again
make images                    # session images (arch, ubuntu, fedora) and the forwarder

bin/rawrr models               # the models your servers offer, by the names rawrr and opencode use
bin/rawrr new                  # asks questions; Enter takes the default
bin/rawrr new --name lead --project demo --spawn 1 --memory 6G   # a head with a 6G pool
bin/rawrr ls                   # all sessions, heads and orphans flagged
bin/rawrr show lead            # web address and password
bin/rawrr shell lead           # a shell inside; run opencode there for the terminal UI
bin/rawrr diff lead            # what the agent changed in its opencode config and skills
bin/rawrr rm lead              # asks about children; data moves to data/removed/
```

The first real run, step by step with what to check: `docs/first-run.md`.

## Requirements

A Linux host with rootless Podman ≥ 5.3, pasta, cgroups v2 with memory/cpu/pids delegated,
a systemd user session with lingering, Go ≥ 1.24 (to build), and SELinux enforcing (recommended).
`tested-host-vm/` is the tested setup (Proxmox + cloud-init + hardening guide); other Linux hosts may work, `test/host/host-check.sh` tells you.
Run `make check-host` first (all host checks; `test/host/host-check.sh`, its first step, tells you what is missing).

## Repository

| Path | What |
|---|---|
| `AGENTS.md` | Rules for anyone — human or agent — changing this repo. Read it first. |
| `docs/architecture.md` | How it fits together, in one page. |
| `docs/decisions/` | Why it is built this way: one record per decision, with test evidence. |
| `cmd/`, `internal/` | The `rawrr` binary. |
| `images/` | Containerfiles for sessions (arch, ubuntu, fedora) and the forwarder; `common/AGENTS.md` is what session agents read. |
| `config/defaults.env` | Your host's settings: model ports, publish address, limits. Copy from `defaults.env.example`; gitignored. |
| `tested-host-vm/` | The host the checks passed on (Proxmox script, cloud-init, hardening). Other hosts may work. |
| `skills/` | Static skills, mounted read-only into every session. |
| `test/host/` | Checks that prove the design works on a given host. |
| `test/fake/` | Runs `rawrr` end to end against fake systemd and Podman, on any machine. |
| `data/` | All runtime state. Gitignored — never run `git clean -x` here. |

## Non-goals

These are deliberate. Changing one needs a decision record first.

- **No web UI of our own.** Cockpit covers containers; opencode has its own web UI.
- **No certificate authority.** Published ports use one self-signed certificate per host.
- **No multiple hosts.** One machine, one `data/` directory.
- **No Docker, no Kubernetes** (see decision 0013 for the way back if ever needed).
- **No cloud models.** Sessions reach local model servers only.
- **No managing model servers.** They run elsewhere and arrive through SSH tunnels.
- **No session adoption.** Orphans are flagged, not re-parented.
- **No settings "just in case".** Prefer deleting code to adding options.

## License

GPL-3.0-or-later. Add the license text before the first release:
`curl -fsSL https://www.gnu.org/licenses/gpl-3.0.txt -o LICENSE`.
