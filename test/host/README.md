# Host checks

Each script tests one assumption of the design on a real host, with throwaway containers and
units, and cleans up after itself. Run them as the `rawrr` user after setting up a host
(`tested-host-vm/README.md`), and again after Podman, systemd or opencode updates.

```bash
for f in ./*-check.sh; do "$f" || echo "FAILED: $f"; done
```

Exit code 0 means every check passed. `--keep` (where offered) leaves things behind for a look.

| Script | Needs | Proves | Decision |
|---|---|---|---|
| `host-check.sh` | `--ports` of a model server, or none | prerequisites; only pasta `-T` reaches host loopback; the socket design works | 0003 |
| `quadlet-check.sh` | — | Quadlet options rawrr will write work on this Podman version | 0002 |
| `cgroup-check.sh` | — | nested slices cap the sum; kill switch; symlinked unit folder | 0006 |
| `isolation-check.sh` | `--addr` = VLAN address | trees can't see each other; TLS on published ports | 0003, 0010 |
| `broker-check.sh` | — | SELinux blocks container → host sockets; request files work | 0005 |
| `config-check.sh` | an image with opencode (`--image`) | `/etc/opencode` is loaded last and wins | 0009 |
| `pool-check.sh` | ~400M free RAM | several trees under one cap; children die first; orphans | 0006, 0012 |
| `device-check.sh` | a device (`--device`) | a granted device works hardened; others don't see it | 0011 |

All eight passed on Fedora 42, Podman 5.8.2, SELinux enforcing, opencode 2.2.6.

These scripts are tests, not part of rawrr. They may run anything needed to probe the host, so
they are allowed to be longer than the 100-line limit in `AGENTS.md`.
