# Monitor stack

**Value:** at a glance I can see whether each host is healthy, its services are listening, and they answer correctly.

## Facts
- Gatus v5.38.0, built from the source tarball with our own recorded SHA-256 (the vendor ships no binary); Go from mise.
- User `monitor`, only `CAP_NET_RAW`. Config in `/svr/monitor/config`, SQLite history in `/svr/monitor/data`, logs in the journal.
- Targets start from `config.yaml` in this folder. Planned address `monitor.core.andrusonline.com` (10.10.20.29); use the VM address until DNS has it.
- Every check works after setup alone: no secret to pair, no timer or agent on the target.
- Do not probe a network I have closed to the monitor (the storage VLAN).
- Gatus crashed on its own config reload once: setup writes the file, then restarts the unit.
- Forgejo and its runner are not monitored. No self-probe suite.

## Rules every MVP keeps
- One folder, standing alone: `setup-monitor.sh`, `validate-monitor.sh mvpN`, and later `backup-monitor.sh` and `restore-monitor.sh`. No `setup-stacks.sh`, no `stack.toml`, no other stack's code. Setup makes its own user, folders and env file.
- Ubuntu 26.04 after `machine` `setup.sh --profile server` and `--for development`. No Docker.
- Run from any clone in any folder; no hard-coded clone path. Setup installs what it needs and asks for sudo itself.
- A rerun changes nothing and ends `changes: 0`. A rerun after a failure recovers (failed units are reset).
- A bad or placeholder value is refused before anything changes.
- A failure shows the service's own error.
- Setup clones no other repository onto the host.
- No secret in git, on the NAS unencrypted, or in output.
- Proof comes from a real VM with real packages, not only from stubbed tests.

The existing `install.d` and `check.d` steps here are reference and may be reused.
