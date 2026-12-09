# First run on a real host

`rawrr` is tested with unit tests and against fake systemd/Podman (`test/fake/run.sh`). This is
the checklist for the first real run. Each step says what you should see; if a step fails, the
"If it fails" section says what to collect.

Works on the tested host VM and on any host where `test/host/host-check.sh` passes. Run
everything as the user that will own the sessions (on the tested VM: `rawrr`).

## 1. Build and set up

```bash
cd ~/rawrrness                     # or wherever the repo is; the path must not contain spaces
go version                         # 1.24 or newer
make check && make build           # all ok, then bin/rawrr exists (CI runs make check on every PR)
make check-host                    # host integration checks — on this host only; CI cannot run them
bin/rawrr setup                    # creates config/defaults.env and stops
$EDITOR config/defaults.env        # LLM_PORTS = your tunnel ports, check PUBLISH_ADDR and TOP_MEMORY
bin/rawrr setup                    # prints the certificate fingerprint: note it once
make images IMAGES="forwarder fedora"   # the others later; arch and ubuntu work the same way
```

Expect: `setup` lists folders and units it wrote; `podman images | grep rawrr` shows two images.

## 2. One plain session

```bash
bin/rawrr new --name t1 --project demo --yes
bin/rawrr ls                       # t1 active, with a https:// address
bin/rawrr logs t1                  # "[discover-models] llm-<port>: <your models>"
```

Open the address in a browser, compare the fingerprint, accept, log in as `opencode` with the
password from `bin/rawrr show t1`, and send a prompt.

Isolation, from inside:

```bash
bin/rawrr shell t1 curl -sS -m 5 https://example.com            # must fail
bin/rawrr shell t1 curl -sS -m 5 127.0.0.1:<llm port>/v1/models # must list your models
bin/rawrr shell t1 git -C /workspace/demo status                 # the cloned project
```

## 3. A head and a child

```bash
bin/rawrr new --name lead --project demo --spawn 1 --memory 4G --yes
bin/rawrr shell lead bash -c 'echo "{\"name\":\"kid\",\"memory\":\"1G\",\"task\":\"Say hello in /shared/hello.txt\"}" > /run/rawrr/spawn/drafts/r.json && mv /run/rawrr/spawn/drafts/r.json /run/rawrr/spawn/requests/'
sleep 5
bin/rawrr shell lead cat /run/rawrr/spawn/responses/r.json    # {"ok": true, "id": "kid", ...}
bin/rawrr ls                                            # kid, parent lead
bin/rawrr shell lead ls /shared/kid                     # TASK.md, outbox.git, later RESULT.md
```

Then ask `lead` through its web UI to split a small job across two children; it reads the
`rawrr-swarm` skill and the session's AGENTS.md.

## 4. Cockpit

The tested VM sets this up through cloud-init. On another host, once:

```bash
sudo dnf install cockpit cockpit-podman firewalld
sudo systemctl enable --now cockpit.socket
# firewalld blocks everything not listed: open ssh, Cockpit and the session ports first
# (firewall-offline-cmd takes one kind of option per call)
sudo firewall-offline-cmd --add-service=ssh --add-service=cockpit
sudo firewall-offline-cmd --add-port=18000-18099/tcp
sudo systemctl enable --now firewalld
sudo firewall-cmd --list-all        # ssh, cockpit and 18000-18099/tcp listed
```

Open `https://<host>:9090` (its own self-signed certificate) and log in as the user that owns
the sessions. Under **Podman containers**, click "Start podman" once if asked; you see each
session and its forwarder. Under **Services**, switch to **User** to see the `rawrr-*` units.
Cockpit's Podman page talks to your user's Podman API socket; sessions never get that socket.

## 5. Clean up

```bash
bin/rawrr diff t1                  # what the agent changed in its opencode config
bin/rawrr rm t1 --yes
bin/rawrr rm lead --yes            # takes kid along
```

## If it fails

Collect these and bring them back:

```bash
bin/rawrr logs <id> --no-pager
journalctl --user -u 'rawrr-broker@*' -n 50 --no-pager
/usr/libexec/podman/quadlet -dryrun -user 2>&1 | grep -B2 -A2 -i -E 'error|warn|rawrr'
systemctl --user status rawrr-<id>.service rawrr-<id>-fwd.service --no-pager
```

Most likely to need a fix, because they could not be tested without the real thing:

- the opencode installer's binary location (`images/common/install-opencode.sh`),
- opencode's password variable (`OPENCODE_PASSWORD` per its docs; `OPENCODE_SERVER_PASSWORD`
  is set too),
- `opencode run` for `TASK.md` while `opencode serve` runs in the same session.
