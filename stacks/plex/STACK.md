# Plex stack

**Value:** movies and shows play on the Roku, phones and browsers on my LAN from `plex.core.andrusonline.com`.

## Facts
- Plex from its own `.deb` at a pinned version with SHA-256 (its apt repository keeps only the newest). Kometa 2.4.8 in a virtual environment.
- plexcurator (`plexcurator/` here) is installed but disabled. If ever enabled it starts in `observe` mode, never `reclaim`.
- Media on the NAS by SMB automount with `nofail`; database and settings on the local disk under `/svr/plex`.
- LAN only. Setup enables ufw (deny incoming, ssh from my admin range, 32400 from 10.10.0.0/16).
- Keys (`TMDB_API_KEY`, `MDBLIST_API_KEY`, `RADARR_URL`, `RADARR_API_KEY`) live in `/etc/stacks/plex.env`, needed from MVP 2.
- Radarr is on the qbt VM and only Kometa uses it: Plex works without it.
- I claim the server myself in the web page.
- `README.md` here is plexcurator's own and describes the older install.

## Rules every MVP keeps
- One folder, standing alone: `setup-plex.sh`, `validate-plex.sh mvpN`, and later `backup-plex.sh` and `restore-plex.sh`. No `setup-stacks.sh`, no `stack.toml`, no other stack's code. Setup makes its own user, folders and env file.
- Ubuntu 26.04 after `machine` `setup.sh --profile server` and `--for development`. No Docker.
- Run from any clone in any folder; no hard-coded clone path. Setup installs what it needs and asks for sudo itself.
- A rerun changes nothing and ends `changes: 0`. A rerun after a failure recovers (failed units are reset).
- A bad or placeholder value is refused before anything changes.
- A failure shows the service's own error.
- Setup clones no other repository onto the host.
- No secret in git, on the NAS unencrypted, or in output.
- Proof comes from a real VM with real packages, not only from stubbed tests.

The existing `install.d` and `check.d` steps here are reference and may be reused.
