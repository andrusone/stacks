# qBittorrent stack (qBittorrent, Prowlarr, Sonarr, Radarr behind Mullvad)

**Value:** downloads run through Mullvad and never leak; Sonarr, Radarr and Prowlarr find and file them. A lost VM is rebuilt and resumes.

## Facts
- One VM, one stack. This replaces the earlier advice (workbench PRO006) to keep the three apps separate.
- Mullvad daemon from its apt repository (2026.5 on the live VM); qBittorrent-nox 5.1.4; Prowlarr 2.6.5.5623, Sonarr 4.0.20.3014, Radarr 6.4.4.10685 from vendor tarballs into `/opt`.
- Lockdown mode covers the whole VM, so the three apps cannot reach the internet outside the tunnel either.
- qBittorrent is bound to `wg0-mullvad` and waits for that interface, not only for the daemon. `RequiresMountsFor=/nas/plex/qbt`.
- Service users are in group `nas` (gid 983) with a group-writable umask, so imports can move files.
- Ports: qBittorrent 8080, Prowlarr 9696, Sonarr 8989, Radarr 7878. LAN only.
- Arr apps reach qBittorrent and each other on localhost; qBittorrent needs no login from localhost. Log level info.
- Relay rollover follows `ops/mullvad-health.sh`; the relay list is an editable file.
- Live reference VM: vpcx2 (10.10.20.23). Read it, never copy its secrets or its `dave` user setup. Details: workbench `prototypes/pro006-qbt-discovery.md`.

## Rules every MVP keeps
- One folder, standing alone: `setup-qbt.sh`, `validate-qbt.sh mvpN`, and later `backup-qbt.sh` and `restore-qbt.sh`. No `setup-stacks.sh`, no `stack.toml`, no other stack's code. Setup makes its own user, folders and env file.
- Ubuntu 26.04 after `machine` `setup.sh --profile server` and `--for development`. No Docker.
- Run from any clone in any folder; no hard-coded clone path. Setup installs what it needs and asks for sudo itself.
- A rerun changes nothing and ends `changes: 0`. A rerun after a failure recovers (failed units are reset).
- A bad or placeholder value is refused before anything changes.
- A failure shows the service's own error.
- Setup clones no other repository onto the host.
- No secret in git, on the NAS unencrypted, or in output.
- Proof comes from a real VM with real packages, not only from stubbed tests.

The existing `install.d` and `check.d` steps here are reference and may be reused.
