#!/usr/bin/env bash
# MON-FR-02 (ST313): the install step 10-gatus over a temp root, a local tarball, and stub mise and go. Builds nothing real.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
S="$ROOT/stacks/monitor/install.d/10-gatus"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Stubs: mise installs nothing and runs what follows "--"; go logs its call and writes a stub binary to -o.
mkdir -p "$T/bin" "$T/src/gatus-5.38.0"
cat > "$T/bin/mise" <<'STUB'
#!/usr/bin/env bash
echo "mise $*" >> "$MON_TEST_LOG"
[ "$1" = install ] && exit 0
[ "$1" = exec ] || exit 2
shift
while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
shift
exec "$@"
STUB
cat > "$T/bin/go" <<'STUB'
#!/usr/bin/env bash
echo "go $*" >> "$MON_TEST_LOG"
if [ "$1" = version ]; then [ -n "${MON_TEST_GO:-}" ] || exit 2; echo "go version go$MON_TEST_GO linux/amd64"; exit 0; fi
[ "$1" = build ] || exit 2
out=""
while [ $# -gt 0 ]; do if [ "$1" = -o ]; then out="$2"; shift; fi; shift; done
printf '%s\n' '#!/bin/sh' 'echo stub gatus' > "$out"
chmod +x "$out"
STUB
chmod +x "$T/bin/mise" "$T/bin/go"
echo 'package main' > "$T/src/gatus-5.38.0/main.go"
tar -czf "$T/gatus.tar.gz" -C "$T/src" gatus-5.38.0
GOOD="$(sha256sum "$T/gatus.tar.gz" | cut -d' ' -f1)"
WRONG="$(printf '0%.0s' $(seq 64))"

# Drop every PATH folder that holds a go (the host's own and its mise shims): the test sets the only go.
CLEAN=""
IFS=: read -ra DIRS <<< "$PATH"
for d in "${DIRS[@]}"; do [ -x "$d/go" ] || CLEAN="${CLEAN:+$CLEAN:}$d"; done
export PATH="$T/bin:$CLEAN" MON_TEST_LOG="$T/calls" MON_ROOT="$T/root/monitor" MON_SUDO=""
export MON_GATUS_URL="file://$T/gatus.tar.gz"

# (1) A wrong checksum stops with one line, and builds nothing.
if MON_GATUS_SHA256="$WRONG" "$S" apply > "$T/out" 2> "$T/err"; then fail "apply accepted a wrong checksum"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "wrong checksum did not stop with one line"
[ ! -e "$MON_ROOT" ] || fail "wrong checksum left files under the root"
[ ! -e "$T/calls" ] || fail "wrong checksum ran mise or go"

export MON_GATUS_SHA256="$GOOD"

# (2) Plan on an empty root: two changes, nothing written.
"$S" plan > "$T/plan"
[ "$(tail -n 1 "$T/plan")" = "changes: 2" ] || fail "plan did not end changes: 2"
[ ! -e "$MON_ROOT" ] || fail "plan wrote under the root"

# (3) Apply with the right checksum: the Go pin from mise.toml is used, the binary and the link are in place.
"$S" apply > "$T/apply" || fail "apply with the right checksum failed"
[ "$(tail -n 1 "$T/apply")" = "changes: 2" ] || fail "apply did not end changes: 2"
[ -x "$MON_ROOT/v5.38.0/gatus" ] || fail "no executable at $MON_ROOT/v5.38.0/gatus"
[ "$(readlink "$MON_ROOT/current")" = "$MON_ROOT/v5.38.0" ] || fail "current does not point at v5.38.0"
grep -Fq 'mise install go@1.26.3' "$T/calls" || fail "mise did not install the pinned go"
grep -Fq 'mise exec go@1.26.3 -- go build' "$T/calls" || fail "build did not run through the pinned go"

# (4) A rerun and the plan after it change nothing, and build nothing again.
[ "$("$S" apply)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$("$S" plan | tail -n 1)" = "changes: 0" ] || fail "plan after the rerun did not end changes: 0"
[ "$(grep -c '^go build' "$T/calls")" -eq 1 ] || fail "a rerun built again"

# (5) A go on the PATH at the pin or newer builds, with no mise call; an older one falls back to mise.
for case in 1.26.11:none 1.26.3:none 1.25.9:mise; do
  v="${case%%:*}"; want="${case##*:}"
  rm -rf "$MON_ROOT"; rm -f "$T/calls"
  MON_TEST_GO="$v" "$S" apply > "$T/apply5" || fail "apply with go $v on the PATH failed"
  grep -Fq 'go build' "$T/calls" || fail "go $v: no build with the go on the PATH"
  if [ "$want" = none ]; then
    ! grep -q '^mise ' "$T/calls" || fail "go $v: mise was called"
  else
    grep -Fq 'mise install go@1.26.3' "$T/calls" || fail "go $v: mise did not install the pin"
    grep -Fq 'mise exec go@1.26.3 -- go build' "$T/calls" || fail "go $v: build did not run through the pin"
  fi
  [ -x "$MON_ROOT/v5.38.0/gatus" ] || fail "go $v: no executable built"
done

# (6) Bad arguments exit non-zero.
if "$S" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if "$S" > /dev/null 2>&1; then fail "accepted no argument"; fi

# (7) The host's shape: a mise shim first on the PATH fails (no global go from /), then a newer real go builds with no mise call.
mkdir -p "$T/opt/mise/shims"
cat > "$T/opt/mise/shims/go" <<STUB
#!/usr/bin/env bash
echo "mise: no go pinned here" >&2; exit 1
STUB
chmod +x "$T/opt/mise/shims/go"
rm -rf "$MON_ROOT"; rm -f "$T/calls"
(cd "$ROOT/stacks/monitor" && PATH="$T/opt/mise/shims:$PATH" MON_TEST_GO=1.26.11 "$S" apply > "$T/apply7") || fail "shim-first apply failed"
! grep -q '^mise ' "$T/calls" || fail "shim-first: mise was called"
grep -Fq 'go build' "$T/calls" || fail "shim-first: no build with the go outside the folder"
[ -x "$MON_ROOT/v5.38.0/gatus" ] || fail "shim-first: no executable built"

echo "ok: monitor-gatus.test"
