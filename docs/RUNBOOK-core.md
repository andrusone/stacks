# Runbook: one core node (CORE-FR-10)

Bring up one core node (DNS, time and the zone) on a VM with `setup-stacks.sh --stack core`. Each step says where it runs. This replaces the Docker-based runbook, which is retired. Written from the first two real deployments (u2604-base and the prod node vpnx02, 2026-12-04); the faults those met are fixed in the stack, and this page covers what no script can do for you.

## 1. Before you start the VM

Do these first; each cost the owner time on 2026-12-04.

- **Name and address.** Prod is VLAN 20 (`10.10.20.0/24`, gateway `10.10.20.1`), dev is VLAN 30. On the clone's console run `mise run machine -- --profile server --stage-clone` (from `machine`, not `setup.sh`): it sets the host name and the static address.
- **DNS servers on the node: `1.1.1.1` and `9.9.9.9`, never itself.** Core must not need DNS to start. Core's own resolver is for the LAN.
- **The VM's switch port must carry its VLAN.** From the console, `ping 10.10.20.1` (the gateway). If it gets no answer: `ip -s link show <nic>.<vlan>` shows nothing received, and `sudo tcpdump -ni <bridge> arp` shows requests and no replies. The usual cause: the switch port to the hypervisor has the service VLAN as its Native Network, so the VLAN leaves untagged while the host's sub-interface expects it tagged. Set the port's native network to the default (1).
- `/svr` must be a local disk, never a NAS LUN.

## 2. Get the stacks onto the node

On the node, from `machine`'s server profile (git, mise, ufw and systemd installed):

```
[ -d stacks/.git ] && git -C stacks pull -q --ff-only || git clone -q https://github.com/andrusone/stacks.git stacks
cd stacks
./setup-stacks.sh --help | grep core
```

## 3. The env file

`sudo mkdir -p /etc/stacks`, then copy `stacks/core/example.env` to `/etc/stacks/core.env` and fill in the three keys it asks for: `CORE_ZONE_URL` (what `git clone` takes for the zone repository; a path or an `https://` address, committed first, no key), `CORE_LAN` (e.g. `10.10.0.0/16`) and `CORE_ADMIN` (the address or range that may SSH in). Each has a comment in the file.

## 4. Plan, apply, check

```
./setup-stacks.sh --stack core                  # the plan: would: lines, changes: n, nothing changes
./setup-stacks.sh --stack core --apply
./setup-stacks.sh --stack core --apply          # changes: 0
./setup-stacks.sh --check --stack core          # core: ok
stacks/core/tools/check-core.sh                 # the service check, run last: every line ok, core: ok
```

If the node's address changes later, `--check` says `unbound is configured for <old> but this host has <new>: rerun --apply`. `check-core.sh` waits for chrony and says `sudo systemctl restart chrony` when it has no source.

## 5. Prove it from a LAN client

From another machine on `CORE_LAN`: `dig @<node> <a name in the zone>` answers, flagged authoritative; `dig @<node> example.com` resolves; `dig @<node> dnssec-failed.org` is SERVFAIL; `ssh` works only from `CORE_ADMIN`. Prove each node this way before changing DHCP.

## 6. Cutover (the owner)

Change DHCP (Omada) to hand out the node's address as a DNS server. Keep the old server until a LAN client has resolved through the new one.

## If it stops

Rerun `--apply`: every step acts only on what is missing or wrong. `check-core.sh` names the failing service. Backup and restore are a later rung (OC22 MVP 4 and 5).
