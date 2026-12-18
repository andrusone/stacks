# Core stack (DNS and time)

**Value:** one machine gives the LAN its names and the right time. Install it on as many machines as you like, one per machine. Each node works alone.

## Facts
- One standalone node per machine. A node knows no other node: no shared state, no zone transfer, no traffic between nodes.
- Nothing to fill in. Setup asks for nothing but sudo, and prints the node's read-only deploy key for `andrusone/zone`.
- Each node pulls `andrusone/zone` every 2 minutes with its own read-only deploy key. A zone file that passes `named-checkzone` replaces the served one; a file that fails keeps the last good copy, and validate names the file and line.
- Zones are served from local disk, so after a reboot the node answers LAN names from its last good zone even with GitHub unreachable.
- BIND is authoritative on 127.0.0.1:5353 only, with zone transfer (AXFR) refused. Unbound is the only resolver the LAN reaches, on 53 (UDP and TCP) and 853 (TLS).
- Internet names are forwarded to Cloudflare over TLS (1.1.1.1 and 1.0.0.1, port 853) and DNSSEC-validated. If TLS is blocked, internet names fail; nothing falls back to plain DNS.
- Time comes from time.cloudflare.com over NTS, the only source. chrony serves it to the private LAN ranges on 123/UDP.
- The firewall denies incoming and allows only 22/tcp, 53/udp, 53/tcp, 853/tcp and 123/udp, from 10/8, 172.16/12 and 192.168/16.
- systemd-resolved's stub listener is turned off so Unbound can bind port 53.

## Traps already hit
- Ubuntu's Unbound package already sets the root trust anchor: do not set it twice.
- Do not bind `::1:53`. Unbound needs `do-not-query-localhost: no` to reach the local BIND.
- AppArmor limits where `named` may read the zone.
- A fresh VM has a stale apt index. The `bind` user exists only after bind9 is installed.
- ufw rules do nothing until ufw is enabled; allow ssh first.
- After the first apply chrony can sit unsynced until restarted.

## Rules every MVP keeps
- One folder, standing alone: `setup-core.sh`, `validate-core.sh mvpN`, `zone-sync.sh`. No other stack's code and no shared installer.
- Ubuntu 26.04 after `machine` `setup.sh --profile server` and `--for development`. No Docker.
- Run from any clone in any folder; no hard-coded clone path. Setup installs what it needs and asks for sudo itself.
- A rerun changes nothing and ends `changes: 0`. A rerun after a failure recovers (failed units are reset).
- A failure shows the service's own error.
- Setup clones no other repository onto the host.
- No secret in git, on the NAS unencrypted, or in output.
- Proof comes from a real VM with real packages, not only from stubbed tests.
