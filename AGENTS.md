# AGENTS.md — rawrrness

Instructions for coding agents (and humans) changing this repository.
Read this before changing anything. People new to the project: start with `README.md`.

## What this repo is

One Go binary, `rawrr`, that creates isolated opencode sessions as rootless
Podman containers, managed by systemd through Quadlet units.

- How it fits together: `ARCHITECTURE.md`
- Why it is built this way: `docs/decisions/` (one file per decision)
- What it deliberately does not do: "Non-goals" in `README.md`

## Commands

| Command | When |
|---|---|
| `make check` | Before every commit. Runs gofmt, go vet, go test, shellcheck and the no-dependency check. Must pass. |
| `go test ./internal/plan -update` | After an intended change to plans or rendered units: regenerates the golden files in `internal/plan/testdata/`. Review the diff before committing. |
| `test/fake/run.sh` | After any change to `cmd/` or a plan: runs rawrr end to end against fake systemd and Podman. Must pass. |
| `make build` / `make images` | Build `bin/rawrr` / the container images in `images/`. |
| `test/host/*-check.sh` | Host integration tests. Need Podman and systemd; run them on the target VM, not in CI. |

## Repository map

```
cmd/rawrr/          commands: parse arguments, call internal/, print results
internal/attr/      the attribute table, session.env read/write          (pure)
internal/policy/    config, request + parent -> attributes or errors     (pure)
internal/plan/      session -> ordered steps; paths and volumes          (pure)
internal/render/    Quadlet/slice templates (*.tmpl, embedded) -> text   (pure)
internal/wizard/    interactive questions -> request
internal/state/     finds the repo, reads data/, lock, publish address, TLS, model servers
internal/apply/     executes steps: safe paths, files, programs
internal/broker/    request files in, response files out (os.Root, no links followed)
images/             Containerfiles (arch, ubuntu, fedora, forwarder) + common/ entrypoint
skills/             static skills, mounted read-only into every session
config/             defaults.env.example (your defaults.env is gitignored)
test/host/          integration checks against a real host
test/fake/          rawrr end to end against fake systemd/Podman
tested-host-vm/     the host VM the design was tested on: Proxmox script, cloud-init template, hardening README
data/               runtime state, gitignored, never committed
```

## Rules that keep this repo maintainable

1. **Plan, then apply.** Every decision lives in the pure packages (`attr`, `policy`,
   `plan`, `render`): data in, data out. No I/O, no clock, no randomness, no
   environment variables. `apply`, `broker` and `cmd` only execute and translate.
   If you need a policy `if` outside the pure packages, the rule is in the wrong place.
2. **One attribute, one row.** Attributes are defined once, in `internal/attr`, with
   their class (fixed, narrow, pool, free). Adding an attribute means adding a row,
   its table tests and a golden plan — never a special case somewhere else.
3. **Standard library only.** `go.mod` has no `require` lines. A new dependency needs
   an accepted decision record first.
4. **No shell from Go.** Run programs with `os/exec` and a fixed argument list.
   Never build a path from request data without the safe-path helper in `apply`
   (resolve it, refuse symlinks, require it to stay under `data/`).
5. **Bash stays small.** Bash is only for container entrypoints and host checks,
   each under 100 lines (Google Shell Style Guide). Anything that grows becomes Go.
6. **Errors are returned, not panicked,** and wrapped with what was being done:
   `fmt.Errorf("create session %s: %w", id, err)`. The one exception: embedded templates
   failing to render is a bug the golden tests catch, so `render` panics.
7. **Clarity over cleverness.** Follow the Google Go Style Guide's order:
   clarity, simplicity, concision, maintainability, consistency. Code is read far
   more often than written.

## Tests

- Table-driven tests by default, even for a single case.
- Plans and rendered units are checked with golden files in `testdata/`.
- Every policy rule has at least one accepted and one rejected case.
- Podman, systemd and cgroup behaviour is tested in `test/host/`, not in `go test`.

## Security boundaries — never weaken without a decision record

- A session never gets the Podman socket, the rawrrness repo (except `skills/`,
  read-only), the host home directory or devices.
- The caller is identified by the folder a request file appeared in (one broker
  unit per session, `rawrr-broker@<id>`), never by a field inside the request.
  No sockets from sessions to host processes: SELinux blocks them, and that is
  a feature (decision record 0005).
- Request files are opened with O_NOFOLLOW, size-limited, and deleted after reading.
- A child never gets more than its parent: "narrow" attributes only stay equal or
  get stricter, "pool" attributes come out of the parent's pool.
- Enforced opencode settings live in `/etc/opencode` (read-only, outranks the global
  and project config); the session's own config directory is writable and is
  diffed after the session.

## Decisions and scope

- A significant decision gets a record: `docs/decisions/NNNN-short-title.md` with
  Title, Status, Context, Decision, Consequences. Accepted records are not edited;
  a new record supersedes them.
- Before adding a feature, read "Non-goals" in `README.md`. A conflict needs a
  decision record, not a quiet exception.
- Prefer deleting code to adding options. No settings "just in case".

## Commits

- One concern per commit. Subject in the imperative, prefixed with the area:
  `policy: reject ports outside the pool`.
- `make check` passes before every commit.
- When commands, structure or conventions change, update this file in the same
  commit. Stale instructions are worse than none.

## References

- Google Go Style Guide: https://google.github.io/styleguide/go/
- Google Shell Style Guide: https://google.github.io/styleguide/shellguide.html
- Organizing a Go module: https://go.dev/doc/modules/layout
- Decision records (Nygard): https://cognitect.com/blog/2011/11/15/documenting-architecture-decisions
