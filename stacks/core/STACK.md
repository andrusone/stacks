# Core stack (DNS and time)

**Value:** every device gets names and the right time from two small nodes. A bad zone commit never takes DNS down, and either node is lost or rebuilt without the other.

## Facts
- BIND is authoritative and not reachable from the LAN; Unbound is the validating resolver the LAN asks; chrony serves time.
- Two identical nodes on two VMs. No primary or secondary, no zone transfer, no traffic between them.
- `/svr` is a local disk. DNS never depends on the NAS, the monitor or any other stack.
- Each node pulls the zone from `andrusone/zone` every 5 minutes with its own read-only deploy key; only a zone that passes `named-checkzone` replaces the served one.
- The nodes can differ for up to 5 minutes after a change, or longer if one cannot reach git.
- Env: `CORE_ZONE_URL`, `CORE_LAN`, `CORE_ADMIN`. No role or peer setting; the existing steps have both to remove.
- The node's own resolvers are public (1.1.1.1, 9.9.9.9), never itself. Address set when the VM is made; no netplan writes.
- Prod is VLAN 20 (nodes 10.10.20.21 and .24), dev is VLAN 30.

## Traps already hit
- Ubuntu's Unbound package already sets the root trust anchor: do not set it twice.
- Do not bind `::1:53`. Unbound needs `do-not-query-localhost: no` to reach the local BIND.
- AppArmor limits where `named` may read the zone.
- A fresh VM has a stale apt index. The `bind` user exists only after bind9 is installed.
- ufw rules do nothing until ufw is enabled; allow ssh first.
- After the first apply chrony can sit unsynced until restarted.

## Rules every MVP keeps
- One folder, standing alone: `setup-core.sh`, `validate-core.sh mvpN`, and later `backup-core.sh` and `restore-core.sh`. No `setup-stacks.sh`, no `stack.toml`, no other stack's code. Setup makes its own user, folders and env file.
- Ubuntu 26.04 after `machine` `setup.sh --profile server` and `--for development`. No Docker.
- Run from any clone in any folder; no hard-coded clone path. Setup installs what it needs and asks for sudo itself.
- A rerun changes nothing and ends `changes: 0`. A rerun after a failure recovers (failed units are reset).
- A bad or placeholder value is refused before anything changes.
- A failure shows the service's own error.
- Setup clones no other repository onto the host.
- No secret in git, on the NAS unencrypted, or in output.
- Proof comes from a real VM with real packages, not only from stubbed tests.

The existing `install.d` and `check.d` steps here are reference and may be reused.
