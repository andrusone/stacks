# ST421: a dry run asks for no password

**Story:** ST421 (workbench, OC20, SI-FR-05)
**Result:** review

## Before: the steps that ran sudo in plan

Found by running each `install.d` step with `plan` under a stub `sudo` on `PATH` (the stub records each call and fails on any call whose first argument is not `-n`). Calls without `-n` in the baseline:

| Step | Plan-time root calls (why) |
|---|---|
| core/40-chrony | `test -f` the conf, `cmp` its content (reads `/etc/chrony/conf.d`, root-owned) |
| core/50-firewall | `ufw status` (reads the firewall rules) |
| monitor/20-unit | `test -f`, `cmp` the unit file (`/etc/systemd/system`) |
| monitor/30-config | `test -f`, `cmp` each config file (`/svr/monitor/config`, mode 750 root) |
| monitor/40-listen | `ufw status` (checks the LAN rule for 8080) |
| plex/10-plex | `test -f`, `cmp` the drop-in (`/etc/systemd/system/plexmediaserver.service.d`) |
| plex/30-kometa-timer | `test -e` the config, `cmp` the unit and timer, `test -d` the state folder |
| plex/40-plexcurator | `diff -rq` the folder, `cmp` the unit and timer files, `test -e` the config |
| plex/50-firewall | `ufw status verbose` |
| qbt/10-mullvad | `mullvad account get`, `auto-connect get`, `lockdown-mode get`, `lan get` (read Mullvad's state as root) |
| qbt/40-firewall | `ufw status verbose` |

The other eight steps make no root call in plan: core 05-zone, 10-packages, 20-bind, 30-unbound; monitor 10-gatus; plex 20-kometa; qbt 20-qbittorrent, 30-unit.

## What changed

- Every plan-time root call runs as `sudo -n`. Apply is unchanged: `-n` is added only when `mode` is `plan`.
- `-n` is added only to words that start with `sudo` and do not already have `-n`. An override such as `QBT_SUDO="rootcmd -n"` runs as given.
- Each step with a plan-time root read gets one probe, before its first read at top level: `sudo -n true`. If it fails (no cached login), the step prints `blocked: needs sudo to read <path>` (or `ufw status` / `mullvad settings`) and exits 1 without a prompt.
- The probe runs only when the words start with `sudo`. Probing an override would add a call the override's own stub records, and those tests check exact call logs.
- Each step changes three lines: the `sudo_n` line (with a trailing comment), the `root_run` line, and one probe line. Lines added per stack (`git diff --numstat`): core 6, monitor 9, plex 12, qbt 6, all under the 30 ceiling. `plex/30-kometa-timer` stays at 120 lines, its cap.

## After: the check

- `tests/dryrun-no-sudo.test.sh` (71 lines): for each stack, `install plan` with the stub on `PATH` and every `*_SUDO` unset. Passes when every recorded call starts with `-n`, nothing prints `password` or a stub line, and `sudo -n true` succeeds. Then with `STUB_PASSWORD=1` (no cached login), each stack's plan must print a `blocked: needs sudo to read` line, exit non-zero, and print no password text. Result: `PASS: dryrun-no-sudo`.
- Against the unmodified steps the same test fails on the first `ufw status` without `-n` (`core`), which is the baseline above.
- Per-step inventory after the change: every root call in plan starts with `-n`; `without -n` is 0 for all 11 steps.
- Blocked example (qbt/40-firewall, sudo that refuses): `blocked: needs sudo to read ufw status`, exit 1.
- All existing tests (`tests/core-*`, `monitor-*`, `plex-*`, `qbt-*`): 28 of 28 pass, same as before the change.
- `shellcheck` over all changed steps and the new test: clean.

## Left rough on purpose

- Overrides that do not start with `sudo` (a wrapper or a test stub) run as given. A plan with such an override does not add `-n` and does not probe, so a wrapper that prompts still prompts. The default `sudo` is covered; a wrapper must include `-n` itself.
- A read that needs root but is readable without it still goes through `sudo -n`. The blocked line is what the story allows instead of a plain read.
- The probe means a plan on a machine with no cached login stops at the first root read of that step, not at each read. Its later reads are not listed.
- `tests/dryrun-no-sudo.test.sh` is not wired into `mise run check`: `mise.toml` is not in this story's Touches. Run it with `bash tests/dryrun-no-sudo.test.sh`.
- ST420 (the installer takes every location from its folder) is `blocked` and its result is not on `main`. This story does not touch its files.
