# Monitor stack: Gatus on its own VM, installed by `setup-stacks.sh --stack monitor`

**Serves:** workbench:OC21
**Tier:** homelab
**Status:** draft 2026-11-29 (architect), from the owner's Check in `workbench:outcomes/oc21-stack-monitoring.md`; MVP 1 only.

The monitor is a stack of the installer in [SPEC-installer.md](SPEC-installer.md): a folder `stacks/monitor/` holding `stack.toml`, `example.env` and executable steps. The installer knows nothing about it (SI-FR-11). Gatus runs under systemd as the user `monitor`, with no Docker and no compose. It is configured from one file of checks that the owner edits by hand. That file began as `workbench:prototypes/pro001-gatus-config.yaml` (the file PRO001 proved on a dev VM). From ST474 the stack's `stacks/monitor/config.yaml` is the maintained file (version 3, 2026-12-04): the owner edits it there, and the installer copies it to the VM unchanged. The prototype file is no longer the source and is left as it was.

Everything here is new and independent of the older Docker monitor, whose spec is [SPEC-health.md](SPEC-health.md) (OC8), which is reference only: not copied, changed or extended. Its generator, health files, ntfy, Beszel and heartbeat are not part of this stack at MVP 1. New files go only in `stacks/monitor/` and `tests/`.

The stack's own layout (not an installer contract): its `install` step runs the executable files in `stacks/monitor/install.d/` in name order, each taking `plan` or `apply` as the installer's `install` step does and printing `would:` or `done:` lines and `changes: n`; `install` adds the counts. Its `check` step runs `stacks/monitor/check.d/` the same way. One file per concern keeps each file small and lets stories touch separate files.

## Requirements

| ID | P | Requirement | Acceptance |
|---|---|---|---|
| MON-FR-01 | MVP 1 | **The monitor is a stack of the installer** `(contract)`. `stacks/monitor/` holds `stack.toml` (`name = "monitor"`, `user = "monitor"`, `units = ["gatus.service"]`, `ports = [8080]`, `nas_paths = []`, `env = []`), an empty-bodied `example.env` (a comment saying the monitor needs no values), and the executable `install` and `check` steps that run `install.d/` and `check.d/`. `setup-stacks.sh --help` lists `monitor` with its `meaning`. With `install.d/` empty, `install plan` and `install apply` print `changes: 0`. | MVP 1: a test over the folder: `--help` with `STACKS_DIR` pointing at it lists `monitor`; `install plan` ends `changes: 0`; a step that fails makes `install` exit non-zero. |
| MON-FR-02 | MVP 1 | **Gatus is the pinned release, built from its source tarball.** Gatus v5.38.0 publishes no binary and apt has no package (PRO001 H1), so the step downloads the tarball of tag v5.38.0, refuses it unless its SHA-256 equals `31f14f397188e3d1ffcc8917f0d249572ae5fffb99fe7121d122a90adfb65931` (our own pin: the vendor publishes none), builds it with a pinned Go toolchain installed through mise, installs the binary at `/opt/monitor/v5.38.0/gatus` and points `/opt/monitor/current` at that folder. A rerun finds the binary there and changes nothing. | MVP 1: on a machine with Go through mise, `install apply` leaves an executable at `/opt/monitor/v5.38.0/gatus` and the link; a wrong checksum (a test substitutes another file) stops with one line and builds nothing; a rerun and the plan after it end `changes: 0`. |
| MON-FR-03 | MVP 1 | **Gatus runs as `monitor`, with one capability** `(contract)`. `/etc/systemd/system/gatus.service` runs `/opt/monitor/current/gatus` as `User=monitor` with `GATUS_CONFIG_PATH=/svr/monitor/config`, `Restart=on-failure`, `AmbientCapabilities=CAP_NET_RAW` and `CapabilityBoundingSet=CAP_NET_RAW` and no other capability, and is enabled to start at boot. CAP_NET_RAW is what lets `icmp://` endpoints work without root (PRO001 H1). | MVP 1: the written unit is compared with the expected text; `systemd-analyze verify` passes; `systemctl is-enabled gatus` says enabled; a rerun and the plan after it end `changes: 0`. |
| MON-FR-04 | MVP 1 | **The checks and a storage file sit in the configuration folder.** `/svr/monitor/config` (the folder the installer makes) holds `config.yaml`, a byte-for-byte copy of the stack's maintained `stacks/monitor/config.yaml` (version 3 from ST474; its origin is `workbench:prototypes/pro001-gatus-config.yaml`), and `storage.yaml` holding `storage: {type: sqlite, path: /svr/monitor/data/data.db}` (without it, history is lost on every restart, PRO001 H6). Both are owned by `monitor`. Gatus loads every file in the folder and reloads when one changes, so a change needs no restart. A changed copy in the stack is written over the one on the VM and counted as a change. | MVP 1: after `install apply`, `cmp` finds the VM's `config.yaml` identical to the stack's and `storage.yaml` has the line above; with the binary run once as `monitor` against the folder, the log says it validated the suites and shows no error; a rerun ends `changes: 0`. |
| MON-FR-05 | MVP 1 | **The page answers from the LAN, and only the LAN.** The unit starts and Gatus listens on port 8080; ufw allows 8080 from the LAN (`10.10.0.0/16`) only and is not otherwise changed. `GET /health` returns HTTP 200 with status UP, and the page lists the suites of the configuration. | MVP 1: on a test VM, `curl -i http://<VM address>:8080/health` from the VM answers 200 and `UP`; `ss -ltn` shows 8080; `ufw status` shows the one rule. |
| MON-FR-06 | MVP 1 | **It comes back by itself and keeps its history.** After `systemctl restart gatus` and after a reboot of the VM, Gatus is running with no one logging in, the page returns and results from before are still on it. | MVP 1: on a test VM, restart, then reboot; `/health` answers 200 and the page shows results older than the restart. |
| MON-FR-07 | MVP 1 | **The stack's `check` step tells the truth.** It fails with one line each when the binary link, the unit (enabled and active), the two config files or the listener on 8080 is not as above, and prints `ok` otherwise, so `setup-stacks.sh --check` reports the monitor `ok` or `not ok` correctly. | MVP 1: tests with each part missing in turn (a temporary root); on a test VM, `setup-stacks.sh --check` reports `monitor: ok`. |
| MON-NFR-01 | MVP 1 | **Small and plain.** Each step file is at most 120 lines, `install` and `check` at most 40 each, all shellcheck-clean; no change to `setup-stacks.sh`, `cmd/`, `internal/` or any other stack. | MVP 1: `mise run check` is green; a test greps the monitor folder for forbidden names. |

## Suites

The checks in `stacks/monitor/config.yaml` (version 3, 2026-12-04, ST474), by group. Gatus keys an endpoint as group and name, so names are unique within a group.

| Group | Suite | Probes |
|---|---|---|
| Physical appliances | Omada network | mpno01 gateway, mpno02 switch, mpno03 OC200 controller, mpno04 AP: reachability, management, listeners (one suite, device-prefixed names) |
| Physical appliances | mpsx01 - TrueNAS | the NAS: reachability, management, shell, shares, iSCSI |
| Physical appliances | mpcx01 - Proxmox | the hypervisor: reachability, API, shell, SPICE |
| Applications | Gatus | `http://127.0.0.1:8080/health` on the monitor's own host, so it is green wherever the monitor runs |
| Core services | vpnx01 - DNS and time, vpnx02 - DNS and time | the two resolvers: TCP fallback, public lookup, internal zone answer |
| Applications | Plex and media storage | Plex identity, SMB share |
| Applications | Downloads and automation | qBittorrent, Prowlarr, Sonarr, Radarr |

The Forgejo suites were removed (ST474) at the owner's request: the OC21 friction row says they were red for good.

## Homelab scope

Safe shortcuts for a two-person homelab: one VM, one Gatus, no alerts and no outside heartbeat at MVP 1 (the page is the product), no backup or restore until MVP 3 and 4, a build from source with our own checksum pin because the vendor offers none, targets written by hand in the owner's file, LAN-only access with no login on the page, history in the local SQLite file and nothing kept long. Never skipped: Gatus runs as `monitor` and never as root, with `CAP_NET_RAW` as its only capability; the pinned tarball is refused if its checksum differs; the checks file on the VM is the stack's `config.yaml` copied unchanged, and the installer never rewrites it there; a rerun changes nothing; nothing is mounted or formatted; the installer asks for no secret and none is in git.

## Boundaries

**Owns:** the folder `stacks/monitor/` in this repo, the user `monitor`, `/svr/monitor` (its `config`, `data`, `logs` and `backup` folders), `/opt/monitor`, the unit `gatus.service` and the ufw rule for 8080. **Needs, hard:** the machine set up by `machine` `setup.sh --profile server` (mise, git, sudo, ufw); `/svr` mounted by the standard image; the installer of SPEC-installer.md as the way it is installed; the network path to the addresses it checks, and GitHub for the source tarball and Go modules while building. **Needs, soft:** `monitor.core.andrusonline.com` resolving to 10.10.20.29 (neither the DNS nor the VM exists yet, so development uses the VM's own address). **Never needs:** Docker, compose, DNS to run (its checks use addresses), the forge, `network` at run time, any stack it watches. **Needed by:** nothing; the owner's browser is the only reader. Rebuild alone: a new VM, `machine` `setup.sh --profile server`, a clone of `stacks` and `setup-stacks.sh --stack monitor --apply` bring it back; its history is not restored until MVP 4.
