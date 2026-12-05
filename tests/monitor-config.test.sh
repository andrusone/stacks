#!/usr/bin/env bash
# MON-FR-04 (ST315): the monitor's config step. config.yaml is the owner's file (hash pinned), storage.yaml
# holds the sqlite line; apply, rerun and a changed copy, in a temp folder. chown is skipped when not root.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
M="$ROOT/stacks/monitor"
STEP="$M/install.d/30-config"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export MON_CONFIG_DIR="$T/config"
# Root commands run without sudo here, so chown to monitor is a stub that logs its arguments.
S="$T/stub"; mkdir "$S"; export STUB_LOG="$T/log" MON_SUDO='' PATH="$S:$PATH"
# shellcheck disable=SC2016 # the stub scripts read $* at run time
printf '%s\n' '#!/usr/bin/env bash' 'echo "chown $*" >> "$STUB_LOG"' > "$S/chown"; chmod +x "$S/chown"
# ST496: systemctl is logged, not run, so a restart is one line in the log.
# shellcheck disable=SC2016 # the stub scripts read $* at run time
printf '%s\n' '#!/usr/bin/env bash' 'echo "systemctl $*" >> "$STUB_LOG"' > "$S/systemctl"; chmod +x "$S/systemctl"

fail() { echo "FAIL: $*" >&2; exit 1; }

# (1) The copy is the owner's file as of 2026-12-05 (ST496 version 6; the prototype is PRO001's file, see SPEC-monitor.md).
want_hash='8f909d4fb64383cd97691beea0debfe9f864e3c02160d2dbfbbea59dbe338d0c'
[ "$(sha256sum "$M/config.yaml" | cut -d' ' -f1)" = "$want_hash" ] || fail "config.yaml hash differs from the owner's file"

# (1a) ST474: no Forgejo suite; one Omada network suite holding every old Omada address; the Gatus probe is loopback;
# endpoint names are unique within each group; every alias used is defined. No gatus binary runs here, so this is structure only.
CFG="$M/config.yaml"
grep -Eq '^ *- ?\{?name: Forgejo|^  - name: Forgejo' "$CFG" && fail "a Forgejo suite is still in config.yaml"
[ "$(grep -c '^  - name: Omada Network$' "$CFG")" = 1 ] || fail "want exactly one Omada Network suite"
omada="$(awk '/^  - name: /{on = ($0 == "  - name: Omada Network")} on' "$CFG")"
for n in 1 2 3; do
  printf '%s\n' "$omada" | grep -Fq "10.10.8.$n" || fail "the Omada Network suite does not hold 10.10.8.$n"
done
printf '%s\n' "$omada" | grep -Fq "icmp://10.10.8.10'" || fail "mpno04 does not probe 10.10.8.10 (ST495)"
printf '%s\n' "$omada" | grep -Fq "10.10.8.4" && fail "mpno04 still probes 10.10.8.4 (ST495)"
# (1a') ST495: the Gatus suite is gone (no loopback probe, no 10.10.20.29), the iSCSI endpoint is gone (the monitor does not probe VLAN 70),
# and the five renamed suites carry their new names with no device code.
body="$(grep -v '^ *#' "$CFG")"   # the header comments may name what was removed
printf '%s\n' "$body" | grep -Fq 'Gatus' && fail "config.yaml still names Gatus (the Gatus suite and its probe must be removed)"
printf '%s\n' "$body" | grep -Eq '127\.0\.0\.1|10\.10\.20\.29' && fail "config.yaml still probes loopback or 10.10.20.29"
printf '%s\n' "$body" | grep -Eq '10\.10\.70\.|3260' && fail "config.yaml still probes the storage network (iSCSI, VLAN 70)"
for name in 'Omada Network' 'TrueNAS' 'Proxmox' 'Plex' 'Media Automation' 'Network Core Services'; do
  [ "$(grep -c "^  - name: $name\$" "$CFG")" = 1 ] || fail "want exactly one suite named '$name'"
done
for old in 'Omada network' 'mpsx01 - TrueNAS' 'mpcx01 - Proxmox' 'Plex and media storage' 'Downloads and automation'; do
  printf '%s\n' "$body" | grep -Fq "name: $old" && fail "config.yaml still has the old suite name '$old'"
done
dups="$(awk '
  /^    group: / { g = substr($0, 12) }
  /^      - [{]?name: / { n = $0; sub(/^      - [{]?name: /, "", n); sub(/[,}].*$/, "", n); sub(/ +$/, "", n); k = g "|" n; if (k in seen) print k; seen[k] = 1 }
' "$CFG")"
[ -z "$dups" ] || fail "endpoint names repeat within a group: $dups"
suites="$(grep -c '^  - name: ' "$CFG")"
[ "$suites" = "$(grep -c '^    group: ' "$CFG")" ] && [ "$suites" = "$(grep -c '^    endpoints:' "$CFG")" ] || fail "a suite lacks its group or endpoints"
for a in $(grep -oE '(: |, )[*][a-z]+' "$CFG" | sed -E 's/^(: |, )[*]//' | sort -u); do
  grep -Fq "&$a " "$CFG" || fail "alias *$a is used but not defined"
done
# (1b) ST483: the core DNS suites are one suite, Network Core Services, group Core services, holding both nodes' DNS checks and a
# udp://<node>:123 NTP endpoint for each node, all always-run. No external endpoints (no push, no token) remain.
[ "$(grep -c '^  - name: Network Core Services$' "$CFG")" = 1 ] || fail "want exactly one Network Core Services suite"
core="$(awk '/^  - name: /{on = ($0 == "  - name: Network Core Services")} on' "$CFG")"
printf '%s\n' "$core" | grep -Fxq '    group: Core services' || fail "Network Core Services is not in group Core services"
! grep -q '^  - name: vpnx0' "$CFG" || fail "a vpnx suite is still in config.yaml"
for pair in ns1:10.10.20.21 ns2:10.10.20.24; do
  n="${pair%%:*}"; ip="${pair##*:}"
  printf '%s\n' "$core" | grep -Fq "name: $n NTP listener, url: 'udp://$ip:123', always-run: true" || fail "no $n NTP listener udp://$ip:123 always-run in the core suite"
  printf '%s\n' "$core" | grep -Fq "url: 'tcp://$ip:53'" || fail "no $n TCP 53 endpoint in the core suite"
  printf '%s\n' "$core" | grep -Fq "url: '$ip'" || fail "no $n DNS endpoints in the core suite"
done
[ "$(printf '%s\n' "$core" | grep -c 'always-run: true')" = "$(printf '%s\n' "$core" | grep -c '      - ')" ] || fail "an endpoint in Network Core Services is not always-run"
! grep -q '^external-endpoints:' "$CFG" || fail "config.yaml still has an external-endpoints section (ST475 push design)"

# (1c) ST496: every Omada Network endpoint has a 2s client timeout; 21 endpoints at 2s is 42s, under the 1m interval.
omada_eps="$(printf '%s\n' "$omada" | grep -c '^      - {name: ')"
omada_to="$(printf '%s\n' "$omada" | grep '^      - {name: ' | grep -c 'client: {[^}]*timeout: 2s[^}]*}')"
[ "$omada_eps" = "$omada_to" ] || fail "$((omada_eps - omada_to)) Omada Network endpoint(s) without a 2s client timeout"
[ "$((omada_eps * 2))" -lt 60 ] || fail "Omada Network worst case $((omada_eps * 2))s is not under the 1m interval"
printf '%s\n' "$body" | grep -Fq 'ignore-redirect' || fail "the web checks lost ignore-redirect"

echo "ok config structure: no Forgejo, one Omada Network suite (mpno04 at 10.10.8.10), no Gatus or iSCSI, unique names, aliases defined, one Network Core Services suite with NTP udp endpoints"

# (2) plan on an empty folder: two files would be written, nothing is.
out="$(bash "$STEP" plan)"
[ "$out" = "$(printf 'would: config.yaml\nwould: storage.yaml\nwould: restart gatus\nchanges: 3')" ] || fail "plan output wrong: $out"
[ ! -e "$MON_CONFIG_DIR" ] || fail "plan wrote the folder"

# (3) apply: config.yaml identical, storage.yaml has the line, mode 640.
out="$(bash "$STEP" apply)"
[ "$out" = "$(printf 'wrote: config.yaml\nwrote: storage.yaml\ndone: restart gatus (config.yaml changed)\nchanges: 3')" ] || fail "apply output wrong: $out"
[ "$(grep -c '^systemctl restart gatus.service$' "$STUB_LOG")" = 1 ] || fail "a first install did not restart gatus exactly once"
: > "$STUB_LOG"
cmp "$M/config.yaml" "$MON_CONFIG_DIR/config.yaml" || fail "config.yaml differs from the stack copy"
[ "$(cat "$MON_CONFIG_DIR/storage.yaml")" = 'storage: {type: sqlite, path: /svr/monitor/data/data.db}' ] || fail "storage.yaml line wrong"
for f in config.yaml storage.yaml; do
  [ "$(stat -c %a "$MON_CONFIG_DIR/$f")" = 640 ] || fail "$f is not mode 640"
done

# (4) a rerun and the plan after it end changes: 0.
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ ! -s "$STUB_LOG" ] || fail "an unchanged rerun ran a command: $(cat "$STUB_LOG")"

# (4a) ST496: a changed storage.yaml alone is written and counted, and gatus is not restarted (only config.yaml restarts it).
rm -f "$MON_CONFIG_DIR/storage.yaml"
[ "$(bash "$STEP" apply)" = "$(printf 'wrote: storage.yaml\nchanges: 1')" ] || fail "a missing storage.yaml did not give one change"
! grep -q 'systemctl' "$STUB_LOG" || fail "a storage.yaml-only change restarted gatus"
: > "$STUB_LOG"

# (5) a changed copy is rewritten and counted; plan shows it first.
printf 'edited: true\n' >> "$MON_CONFIG_DIR/config.yaml"
[ "$(bash "$STEP" plan)" = "$(printf 'would: config.yaml\nwould: restart gatus\nchanges: 2')" ] || fail "plan missed a changed config.yaml"
[ ! -s "$STUB_LOG" ] || fail "plan ran a command: $(cat "$STUB_LOG")"
[ "$(bash "$STEP" apply)" = "$(printf 'wrote: config.yaml\ndone: restart gatus (config.yaml changed)\nchanges: 2')" ] || fail "apply did not rewrite a changed config.yaml"
cmp "$M/config.yaml" "$MON_CONFIG_DIR/config.yaml" || fail "rewritten config.yaml differs from the stack copy"
[ "$(grep -c '^systemctl restart gatus.service$' "$STUB_LOG")" = 1 ] || fail "a changed config.yaml did not restart gatus exactly once"
: > "$STUB_LOG"

# (6) no plan or apply argument exits 1.
if bash "$STEP" > /dev/null 2>&1; then fail "accepted no argument"; fi
if bash "$STEP" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi

# (7) root commands go through MON_SUDO: a sudo stub logs each one, then runs it.
# shellcheck disable=SC2016 # the stub scripts read $* and $@ at run time
printf '%s\n' '#!/usr/bin/env bash' 'echo "sudo $*" >> "$STUB_LOG"' 'exec "$@"' > "$S/sudo"; chmod +x "$S/sudo"
rm -rf "$MON_CONFIG_DIR"; : > "$STUB_LOG"
[ "$(MON_SUDO=sudo bash "$STEP" apply | tail -n 1)" = "changes: 3" ] || fail "apply through sudo did not end changes: 3"
for c in 'sudo mkdir -p' 'sudo install -m 640' 'sudo chown monitor:monitor' 'sudo systemctl restart gatus.service'; do
  grep -Fq "$c" "$STUB_LOG" || fail "no '$c' through MON_SUDO"
done
: > "$STUB_LOG"
[ "$(MON_SUDO=sudo bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "sudo rerun did not end changes: 0"
! grep -q '^sudo install' "$STUB_LOG" || fail "a rerun installed through sudo"
! grep -q 'systemctl' "$STUB_LOG" || fail "a rerun restarted gatus"

echo "ok"
