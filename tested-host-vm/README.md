# tested-host-vm/ — the host the design was tested on

The host all checks in `test/host/` passed on: a small headless Fedora VM on Proxmox VE,
hardened so that an agent that escapes its container still lands somewhere boring.

**Other hosts can work too.** Any Linux with rootless Podman 5, pasta, systemd and cgroup v2
should do; run `test/host/host-check.sh` there and see. This folder is just the one setup known
to work.

**One caveat:** the checks ran on the original VM. This copy has private details removed and adds
the `rawrr` user; it hasn't been rebuilt from scratch yet. Run the checks after the first boot.

| Path | What |
|---|---|
| `proxmox/create-vm.sh` | Creates (or rebuilds) the VM on a Proxmox node. Keeps the data disk across rebuilds. |
| `cloud-init/user-data.yaml.in` | First-boot setup. Placeholders (`@...@`) are filled in by the script. |

Model servers are **not** part of this host. They run elsewhere and arrive through SSH
reverse tunnels on the host's `127.0.0.1` (see *Model servers*).

## Create the VM

On the Proxmox node, as root:

```bash
SSH_KEYS_FILE=~/.ssh/id_ed25519.pub VLAN_TAG=<your tag or empty> ./tested-host-vm/proxmox/create-vm.sh
qm start 9100
```

The script asks for two passwords and stores only their hashes, in a root-only snippet on the
node. Defaults (8 GiB RAM, 4 cores, 20 GiB system disk, 40 GiB data disk) are variables at the
top of the script. Never commit a rendered user-data file.

## After the first boot

```bash
ssh admin@<vm>                         # key only; sudo asks for the admin password
findmnt /data                          # data disk mounted (nodev,nosuid)
getenforce                             # Enforcing - and it stays that way
sudo firewall-cmd --list-all           # ssh, cockpit, 18000-18099/tcp

sudo machinectl shell rawrr@           # a real login for rawrr (with its systemd --user session;
                                       # 'su - rawrr' does not give you one)
git clone <rawrrness repo> /data/rawrrness
cd /data/rawrrness && make check && for f in test/host/*-check.sh; do "$f"; done
```

Then build and start sessions: `docs/first-run.md`.

Cockpit: `https://<vm>:9090`, log in as **rawrr** (its containers are the ones you want to see).

## Model servers

Each model server reaches the host through its own reverse tunnel, e.g. from the GPU box:
`ssh -N -R 7000:127.0.0.1:7000 admin@<vm>`. The tunnel ends on the host's loopback, where each
session's forwarder picks it up with `pasta -T`. List the ports in `config/defaults.env`:

```
LLM_PORTS="7000 7001"      # one entry per tunnel; rawrr relays each into every session
```

Optional hardening for tunnel keys: give each GPU box its own key in `admin`'s
`authorized_keys`, limited to exactly its listen port:

```
restrict,port-forwarding,permitlisten="localhost:7000" ssh-ed25519 AAAA... gpu-box-1
```

`restrict` turns off shells, agent forwarding and PTYs for that key; `permitlisten` allows only
that one remote forward. A stolen tunnel key then can't log in.

## Hardening checklist

Each point says what it protects against. Items marked ✓ are done by the cloud-init setup.

**Users**
- ✓ **Two users.** `admin` is you: SSH key login, `sudo` *with* password. `rawrr` runs every
  session: no sudo, no SSH, a password only for Cockpit. All containers run as `rawrr`, so a
  container escape lands on a user that can't become root. Never give `rawrr` sudo or `wheel`.
- ✓ **Lingering for rawrr.** Sessions keep running without anyone logged in.
- Later, for `userns=auto` (separate UID ranges per session): give `rawrr` a larger subordinate
  ID range than the default 65536 in `/etc/subuid` and `/etc/subgid`.

**SSH**
- ✓ Keys only, no root login, only `admin` may log in (`/etc/ssh/sshd_config.d/40-rawrr-host.conf`).
- ✓ No X11 or agent forwarding.

**SELinux**
- ✓ Enforcing, never disabled. It already blocks containers from talking to host sockets — that
  is why the broker uses request files (decision record 0005).
- ✓ `container_use_devices` on, so devices rawrr *explicitly* passes in (e.g. `/dev/ttyACM0`)
  work. A session without the `device` attribute still sees no devices.
- ✓ Container storage on `/data` carries the same label as the default location
  (`semanage fcontext -e`).

**Network**
- ✓ firewalld allows only SSH, Cockpit (9090) and the session port range 18000–18099.
- ✓ The Proxmox NIC has `firewall=1`. Add rules in the Proxmox GUI (VM → Firewall) so that only
  your admin machines may reach 22 and 9090 — a second layer that the VM itself can't change.
- Sessions have no network of their own (`--network none`); only their forwarder does.

**Cockpit**
- Root logins are refused by default (`/etc/cockpit/disallowed-users`). Keep it that way.
- Its login is a Linux password, so `rawrr`'s password is the key to the web UI: make it long.
- To limit Cockpit to your admin subnet:
  `firewall-cmd --permanent --remove-service=cockpit` then
  `firewall-cmd --permanent --add-rich-rule='rule family=ipv4 source address=<admin-subnet> service name=cockpit accept'`.

**Disks**
- ✓ `/data` is its own disk, mounted `nodev,nosuid`, and survives VM rebuilds.
- Back it up: Proxmox backups include scsi1 unless you set `backup=0` on it.
- Never run `git clean -x` in `/data/rawrrness` — `data/` is gitignored and would be deleted.

**Updates**
- ✓ Security updates install automatically (`dnf5-automatic.timer`,
  `/etc/dnf/dnf5-plugins/automatic.conf`), without automatic reboots — a reboot stops all
  sessions. Reboot when it suits you; sessions come back on their own.

**Secrets**
- Nothing personal lives in this repo. Keys and password hashes exist only in the rendered
  snippet on the Proxmox node (mode 0600).
- `qemu-guest-agent` lets the Proxmox node run commands in the VM. That is fine as long as only
  you are root on the node.
