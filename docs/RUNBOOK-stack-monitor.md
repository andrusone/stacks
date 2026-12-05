# Runbook: the monitor stack (install and check)

**Serves:** workbench:OC21 (MON-FR-01). The design is in [SPEC-monitor.md](SPEC-monitor.md); the stack is `stacks/monitor/`.

The monitor is Gatus on its own VM, run as a systemd unit (no Docker). It reads one checks file and shows the results on a page on port 8080, reachable from the LAN only.

## Before you start

The VM needs git, mise, Go, ufw and systemd, and `/svr` mounted. The `machine` repo's server profile (`--profile server`) sets these up. Run the commands below as your normal user in a shell on the VM, not as root; the installer calls `sudo` itself.

## 1. Clone and plan

```bash
git clone https://github.com/andrusone/stacks.git ~/src/stacks
cd ~/src/stacks
./setup-stacks.sh --stack monitor      # the plan: "would:" lines, and "changes: n"; changes nothing
```

## 2. Install

```bash
./setup-stacks.sh --stack monitor --apply   # builds Gatus (a few minutes), starts it
./setup-stacks.sh --stack monitor --apply   # run it again: the last line is "changes: 0"
```

The first run creates the `monitor` user and the `/svr/monitor` folders, builds Gatus v5.38.0 from its pinned source tarball (the install stops if the tarball's SHA-256 differs), writes `gatus.service`, copies the checks file, starts the unit and allows port 8080 from `10.10.0.0/16`.

**Nothing goes in `/etc/stacks/monitor.env`.** The stack has `env = []` in `stacks/monitor/stack.toml`, so the installer reads no env file and you create none. The chrony checks are plain UDP reachability checks on the two core nodes, so they need no token and no file.

## 3. Check

```bash
./setup-stacks.sh --check --stack monitor   # "monitor: ok" when every check passes
curl -i http://127.0.0.1:8080/health        # HTTP 200 and "status":"UP"
```

When something is wrong, `--check` prints `monitor: not ok` with the failing check and a fix line. From another machine on the LAN, the page is `http://<VM address>:8080`.

## Which network the monitor must be on

The monitor must sit on a network that reaches VLANs 8 and 20: the management addresses (`10.10.8.x`) and the servers (`10.10.20.x`) that its suites watch. The monitor does not probe VLAN 70 (the storage network). A test VM on VLAN 30 reaches only some of them, so the suites on the others stay red from there. That is expected and is not an outage.

`bash stacks/monitor/tools/reach.sh` lists which targets this VM cannot reach: `reach  <address>:<port>  unreachable from here (timeout)` or `refused`, then `n of m targets reachable from this VM (<its address>, subnet <its network>)`. It is a note, never a fault, and it is not part of `--check` yet (a run probes every target, which takes minutes).

From a VLAN 30 test VM, the targets expected red are the Proxmox suite (`mpcx01`), the TrueNAS suite (`mpsx01`), and the Omada switch, controller and AP entries (`mpno02` to `mpno04`, at `10.10.8.2`, `10.10.8.3` and `10.10.8.10`). The gateway (`mpno01`, `10.10.8.1`) answers from there. `vpnx01 - DNS and time` (`10.10.20.21`) is also red from there, but fast: nothing answers on port 53, which is the server being replaced, not a dropped route.

- `refused` means something answered at once that the port is closed. Usually the host, so the route is open; a router that rejects the traffic reads the same, so confirm with the manual check below.
- `timeout` means no answer at all: the packets were dropped on the way. A `timeout` on a `mp*` suite is a dropped route, not a closed service.

To check one target by hand from the monitor's VM:

```bash
ping -c2 10.10.8.2                 # the Omada switch: a reply means the route is open
nc -vz -w3 10.10.8.21 8006         # the Proxmox API: "succeeded" means the port answers
```

A test VM that cannot reach a `mp*` target is not the production monitor: run the monitor on the VLAN that reaches them, or have the router allow the traffic (the router is the owner's to change; this stack does not change it).

## 4. Where things are

| What | Where |
|---|---|
| Gatus binary | `/opt/monitor/v5.38.0/gatus`, linked from `/opt/monitor/current` |
| Unit | `/etc/systemd/system/gatus.service`: user `monitor`, one capability (`CAP_NET_RAW`), enabled at boot |
| Checks | `/svr/monitor/config/config.yaml`, a copy of `stacks/monitor/config.yaml` |
| Storage setting | `/svr/monitor/config/storage.yaml` (SQLite) |
| History | `/svr/monitor/data/data.db` |
| Logs and backup folders | `/svr/monitor/logs` and `/svr/monitor/backup`: made, and no step writes to them yet |
| Firewall | one ufw rule: 8080/tcp from `10.10.0.0/16` |

To change the checks, edit `stacks/monitor/config.yaml` in git, then run the `--apply` command again. It copies the file over the one on the VM and counts one change. Gatus reloads the file without a restart.

Gatus keys its history by suite name, so renaming a suite deletes that suite's history: after the first apply that renames one (ST495: `Omada Network`, `TrueNAS`, `Proxmox`, `Plex`, `Media Automation`), its bars on the page start empty. That is expected, not a fault.

## 5. Check that history survives a restart

```bash
cd ~/src/stacks
bash stacks/monitor/prove-restart.sh        # prints "ok restart"
```

This restarts `gatus.service`, so the page is down for a few seconds. It proves that a result from before the restart is still on the page.

## Left rough on purpose

- **Backup:** not in the monitor stack yet; [SPEC-monitor.md](SPEC-monitor.md) adds it at a later MVP.
- **Phone alert and the outside heartbeat:** not in the monitor stack at MVP 1 (SPEC-monitor.md).
