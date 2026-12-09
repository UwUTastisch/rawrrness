# Architecture

One page on how rawrrness fits together. The *why* behind each part is in `docs/decisions/`.

## Words

| Word | Means |
|---|---|
| **host** | The Linux machine (here: a Fedora VM) where `rawrr`, Podman and systemd run. Always this. |
| **node** | The Proxmox server the host VM runs on. Only appears in `tested-host-vm/`. |
| **session** | One opencode container plus its forwarder. |
| **head** | A session allowed to start child sessions. Its slice is the **pool** they share. |
| **tree** | A head and all its descendants. |

## The pieces

```
 you ── rawrr new (wizard/flags) ─┐
                                  ├─> rawrr (Go) ── parse ─> policy ─> plan ─> apply
 head session ── request file ────┘        pure:  attr · policy · plan · render
   (data/sessions/<id>/spawn/requests/)     side effects: state · apply · broker
                                                        │
                       writes units, folders, slices ◄──┘
                                                        │
            systemd --user (Quadlet) runs per session:  ▼
     ┌──────────────── pool slice (cgroup) ─────────────────────────┐
     │  rawrr-<id>-fwd  forwarder: pasta -T <LLM ports>, TLS ports   │
     │        ▲ unix sockets in data/sessions/<id>/relay             │
     │  rawrr-<id>      session: --network none, opencode serve      │
     │  child slices …  (nested, share the pool)                     │
     └───────────────────────────────────────────────────────────────┘
```

- **`rawrr`** is one Go binary using only the standard library. Its rules live in pure
  packages (data in, data out); a thin layer applies the resulting plan. The wizard and the
  broker both go through the same policy check.
- **A session** is two Quadlet units: the session container and its forwarder. The session has
  no network; the forwarder is the only part with one.
- **The broker** is `rawrr serve-broker <id>`, started by a systemd `.path` unit when a session
  drops a request file into its own `requests/` folder. The folder identifies the caller.
- **systemd** does lifecycle (start order, restarts, boot), cgroups (resource pools) and logs.
  **Cockpit** shows it all in a browser.

## Creating a session

1. **Entry:** `rawrr new` from you, or a request file from a head session.
2. **Parse:** strict JSON; unknown fields are rejected. The caller is whoever owns the folder
   the request appeared in — never a field in the request.
3. **Policy:** every attribute has a class:
   - *fixed* — only you set it (images, mounts, capabilities, model ports, devices, publish address);
   - *narrow* — a child gets the same or stricter (network, allowlist, shared folder, repo);
   - *pool* — drawn from the parent's budget (memory, CPU, processes, sessions, depth, ports);
   - *free* — no security effect (OS, model, persist, survive, exit-after-task).
   Violations are rejected with a reason. Counters (ports, session counts) are checked under
   one lock file, so parallel requests can't both win.
4. **Prepare:** folders, the child's shared folder (created by rawrr, never a symlink),
   its outbox repo, its slice nested in the parent's.
5. **Write units:** slice, session and forwarder into `data/quadlet` (symlinked into
   `~/.config/containers/systemd/rawrrness`), then `systemctl --user daemon-reload`.
6. **Start:** `rawrr prestart` checks the mount sources and snapshots the config; the forwarder
   starts first (`BindsTo`), then the session. Its entrypoint turns the sockets back into
   `127.0.0.1` ports, discovers the models, clones the main repo, runs `/shared/TASK.md` if
   there is one, and serves opencode on `127.0.0.1:4096` (published with TLS). A child that ran
   a task exits once its answer is on disk (`exit-after-task`); a session without a task keeps
   serving.
7. **Run:** agents work and push to their outboxes; the head reviews and merges.
8. **Stop / remove:** stopping a slice stops its whole subtree. `rawrr rm` on a parent asks
   whether to remove the subtree or leave children as orphans.

## Filesystem

```
rawrrness/                       the repo, e.g. on the data disk (/data/rawrrness)
├─ bin/rawrr                     built by make build; units call it by absolute path
├─ config/defaults.env           your settings (gitignored)
├─ skills/ → ~/.config/opencode/skills/rawrr   static skills, read-only in every session
└─ data/                         all state, gitignored
   ├─ sessions/<id>/
   │  ├─ session.env             attributes, ports, slice (never mounted)
   │  ├─ secret.env              web UI password (never mounted; an EnvironmentFile)
   │  ├─ config/   → ~/.config/opencode        seeded with AGENTS.md, writable, diffed
   │  ├─ runtime/  → ~/.local/share/opencode   opencode.db: messages, reasoning, tool calls
   │  ├─ home/     → /root                     the rest of home
   │  ├─ work/     → /workspace                private; the project is cloned here
   │  ├─ etc-opencode/ → /etc/opencode (ro)    enforced settings, loaded last
   │  ├─ relay/    → /run/rawrr/relay          sockets to the forwarder (models in, web UI out)
   │  ├─ spawn/    → /run/rawrr/spawn          heads only: mailbox drafts/ requests/ responses/
   │  └─ audit.git                             snapshots of config/ at every start and stop
   ├─ projects/<p>/
   │  ├─ repo.git/               main repo: read-write for top-level sessions, read-only for children
   │  └─ shared/<id>/            a top-level session's /shared
   │     └─ <child>/             the child's /shared, inside its parent's
   │        ├─ TASK.md, RESULT.md   the task from the head, the child's answer
   │        └─ outbox.git           the child pushes here, the head fetches
   ├─ quadlet/                   generated .container units (linked from ~/.config/containers/systemd)
   ├─ tls/                       the host's self-signed certificate (forwarders, read-only)
   └─ removed/<id>-<time>/       removed sessions, kept for debugging
```

Slices are the exception: systemd only reads them from `~/.config/systemd/user/`
(`rawrr.slice`, `rawrr-<id>.slice`, `rawrr-<head>-<child>.slice`, and the broker templates).

## Network

| Profile | Session | How |
|---|---|---|
| `none` | no network, no sockets | `--network none` |
| `llm` (default) | model servers only | `--network none` + forwarder with one `pasta -T` per `LLM_PORTS` entry |
| `allowlist` | + listed domains | `llm` + Squid in the forwarder (planned) |
| `open` | internet | pasta network directly; still can't reach published ports |

Published ports go through the forwarder: `PUBLISH_ADDR:<port>` → TLS (self-signed) →
socket → the session's `127.0.0.1:<port>`. Model servers live outside the host and arrive by
SSH reverse tunnels on the host's loopback.

## Resources

All trees live in one top slice capped below the host's RAM. Each session that may spawn owns a
pool (its slice); children run in slices nested inside it, so the kernel enforces every sum.
When a pool is full, children (`oom_score_adj` 500) are killed before the head.

## Security boundaries

- Rootless Podman: container root is the unprivileged `rawrr` host user (no sudo).
- `--cap-drop all` plus CHOWN, DAC_OVERRIDE, FOWNER, SETUID, SETGID; `no-new-privileges`.
- Never mounted: the Podman socket, the repo itself (except `skills/`), host home, devices
  (unless granted).
- SELinux enforcing. It blocks container → host sockets, which is why the broker uses files.
- No shared network segment between sessions.

## Known gaps

- **A head can swap its child's shared folder for a link** to anywhere on the host, because the
  child's folder lives inside the head's writable `/shared`. `rawrr prestart` refuses to start a
  session whose mount sources contain a link, but the check and Podman's mount are two steps;
  an agent that wins that race at the child's next start gets a host folder mounted into the
  child. Closing it needs the mounts to come from file descriptors, which Podman doesn't offer.
- **The publish address is fixed at creation.** If the host's address changes, recreate the
  session (or set `PUBLISH_ADDR` explicitly).
- **A child's task runs next to the web server** (`opencode run` and `opencode serve` share one
  database). Not tested with opencode v2 yet.

## What the host checks prove

| Script | Proves |
|---|---|
| `host-check.sh` | Host prerequisites; which way reaches host loopback (only pasta `-T` / `--map-host-loopback`); the socket design works and `--network none` has no network. |
| `quadlet-check.sh` | Quadlet units with `%h`, pasta options, secrets, limits, caps; `BindsTo` + `StopWhenUnneeded`. |
| `cgroup-check.sh` | Nested slices: the kernel caps the sum; child limit, shared pids, kill switch; symlinked unit dir. |
| `isolation-check.sh` | Across trees: no foreign files, sockets, processes, raw sockets; TLS on published ports. |
| `broker-check.sh` | SELinux blocks container → host sockets; request files + `.path` unit identify the caller. |
| `config-check.sh` | `/etc/opencode` is the last config layer, so it beats writable global and project config. |
| `pool-check.sh` | Top slice caps several trees; children die first; head crash, orphans, kill switch. |
| `device-check.sh` | A granted device works in a hardened rootless session; others don't see it. |
