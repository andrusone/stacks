#!/usr/bin/env bash
# PLEX-FR-03 (ST406): the plex stack's install step 20-kometa, with a local tarball, a temp root and stubs for sudo, getent, useradd, python3 and chown.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/20-kometa"
STEP30="$ROOT/stacks/plex/install.d/30-kometa-timer"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fq -- "$2" "$1" || fail "$1 lacks: $2"; }

# Nothing here may touch the real system: a fixture tarball, every root command through a sudo stub that logs and runs
# its command, and the user, venv and owner commands are stubs. Settings come from the temp env file, not the caller's.
unset PLEX_KOMETA_URL PLEX_KOMETA_SHA256 PLEX_KOMETA_REQ_SHA256
mkdir -p "$T/src/Kometa-2.4.8" "$T/bin"
echo "fixture-requirement==1.0" > "$T/src/Kometa-2.4.8/requirements.txt"
tar -czf "$T/kometa.tar.gz" -C "$T/src" Kometa-2.4.8
TAR_SHA="$(sha256sum "$T/kometa.tar.gz" | cut -d' ' -f1)"
REQ_SHA="$(sha256sum "$T/src/Kometa-2.4.8/requirements.txt" | cut -d' ' -f1)"
WRONG="$(printf '%064d' 0)"

export STUB_CALLS="$T/calls" PLEX_ROOT="$T/root" PLEX_ENV="$T/plex.env" PLEX_SUDO="$T/bin/sudo -n"
export PATH="$T/bin:$PATH"
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
echo "sudo $*" >> "$STUB_CALLS"
[ "$1" = -n ] && shift
exec "$@"
STUB
cat > "$T/bin/getent" <<'STUB'
#!/usr/bin/env bash
[ -e "$T_USER" ] && { echo "kometa:x:990:990::/opt/plex/kometa:/usr/sbin/nologin"; exit 0; }
exit 2
STUB
cat > "$T/bin/useradd" <<'STUB'
#!/usr/bin/env bash
echo "useradd $*" >> "$STUB_CALLS"
touch "$T_USER"
STUB
cat > "$T/bin/chown" <<'STUB'
#!/usr/bin/env bash
echo "chown $*" >> "$STUB_CALLS"
STUB
cat > "$T/bin/apt-get" <<'STUB'
#!/usr/bin/env bash
echo "apt-get $*" >> "$STUB_CALLS"
rm -f "$T_NOVENV" # installing python3-venv makes ensurepip and venv importable
STUB
cat > "$T/bin/python3" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = -c ]; then [ -e "$T_NOVENV" ] && exit 1; exit 0; fi # the venv prerequisite probe: not logged
echo "python3 $*" >> "$STUB_CALLS"
[ "$1" = -m ] && [ "$2" = venv ] || exit 1
[ -e "$T_VENVFAIL" ] && { rm -f "$T_VENVFAIL"; exit 1; } # ST412: the venv build fails once
mkdir -p "$3/bin"
printf '#!/usr/bin/env bash\necho "pip $*" >> "$STUB_CALLS"\n' > "$3/bin/pip"
printf '#!/usr/bin/env bash\nexit 0\n' > "$3/bin/python"
chmod +x "$3/bin/pip" "$3/bin/python"
STUB
cat > "$T/bin/install" <<'STUB'
#!/usr/bin/env bash
cp "${@: -2:1}" "${@: -1}" # the step's install -o root -g kometa: only the copy, owners need root
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_CALLS"
case "$1" in enable) touch "$T_TIMER" ;; is-enabled) [ -e "$T_TIMER" ] ;; esac
STUB
chmod +x "$T"/bin/*
export T_USER="$T/user-exists" T_NOVENV="$T/no-venv" T_VENVFAIL="$T/venv-fails" T_TIMER="$T/timer-enabled"
: > "$STUB_CALLS"

# The env file has the fixture checksums with quotes, spaces and CRLF, so the file's values are the ones read.
{
  printf 'PLEX_CLAIM=\n'
  printf 'PLEX_KOMETA_URL= "file://%s"\r\n' "$T/kometa.tar.gz"
  printf "PLEX_KOMETA_SHA256='%s'\r\n" "$TAR_SHA"
  printf 'PLEX_KOMETA_REQ_SHA256="%s"  \r\n' "$REQ_SHA"
} > "$T/plex.env"

# (1) A wrong tarball checksum is refused with one line before anything is created; the process variable beats the file.
if PLEX_KOMETA_SHA256="$WRONG" bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted a wrong tarball checksum"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a wrong tarball checksum did not give one line"
[ ! -e "$T/root" ] || fail "a wrong tarball wrote under the root"
[ ! -e "$T_USER" ] || fail "a wrong tarball created the user"

# (2) A right tarball with a wrong requirements.txt checksum is refused with one line and unpacks nothing into place.
if PLEX_KOMETA_REQ_SHA256="$WRONG" bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted a wrong requirements checksum"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a wrong requirements checksum did not give one line"
[ ! -e "$T/root/opt/plex/kometa/v2.4.8/app" ] || fail "a wrong requirements file was unpacked into place"
[ ! -e "$T/root" ] || fail "a wrong requirements file wrote under the root"

# (3) plan writes nothing and says what it would do: the user and the install, two changes.
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 2" ] || fail "plan did not end changes: 2"
[ ! -e "$T/root" ] || fail "plan wrote under the root"

# (4) apply with the right checksums from the env file: user, unpack, venv, pip, current, owner, in that shape.
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 2" ] || fail "apply did not end changes: 2"
V="$T/root/opt/plex/kometa/v2.4.8"
[ -f "$V/app/requirements.txt" ] || fail "apply did not unpack requirements.txt"
[ -x "$V/venv/bin/python" ] || fail "apply did not build the venv"
[ "$(readlink "$T/root/opt/plex/kometa/current")" = v2.4.8 ] || fail "current does not point at v2.4.8"
has "$STUB_CALLS" "sudo -n useradd --system --no-create-home --home-dir $T/root/opt/plex/kometa --shell /usr/sbin/nologin kometa"
has "$STUB_CALLS" "sudo -n python3 -m venv $V/venv"
has "$STUB_CALLS" "pip install -r $V/app/requirements.txt"
has "$STUB_CALLS" "chown -R kometa:kometa $T/root/opt/plex/kometa"
! grep -q apt-get "$STUB_CALLS" || fail "python3-venv was present but apt-get ran"

# (5) A rerun with the venv present changes nothing and calls nothing.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan after apply did not end changes: 0"
[ ! -s "$STUB_CALLS" ] || fail "a rerun called a command"

# (5b) ST429: no python3-venv. Plan says it would install it and counts it; apply installs it with apt-get before the venv build.
rm -rf "$T/root"; rm -f "$T_USER"; touch "$T_NOVENV"; : > "$STUB_CALLS"
plan_out="$(bash "$STEP" plan)"
grep -Fxq "would: install python3-venv" <<< "$plan_out" || fail "plan did not say would: install python3-venv"
[ "$(tail -n 1 <<< "$plan_out")" = "changes: 3" ] || fail "plan without python3-venv did not end changes: 3"
[ ! -e "$T/root" ] || fail "plan wrote under the root"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 3" ] || fail "apply without python3-venv did not end changes: 3"
has "$STUB_CALLS" "sudo -n apt-get install -y python3-venv"
[ "$(grep -n -m1 'apt-get' "$STUB_CALLS" | cut -d: -f1)" -lt "$(grep -n -m1 'python3 -m venv' "$STUB_CALLS" | cut -d: -f1)" ] || fail "apt-get ran after the venv build"
[ -x "$T/root/opt/plex/kometa/v2.4.8/venv/bin/python" ] || fail "apply without python3-venv did not build the venv"

# (5c) ST412's path: the venv build fails once and apply stops; the second apply runs 20 then 30 on the same root, and a third plan ends changes: 0.
rm -rf "$T/root"; rm -f "$T_USER" "$T_NOVENV" "$T_TIMER"; touch "$T_VENVFAIL"; : > "$STUB_CALLS"
bash "$STEP" apply > /dev/null 2>&1 && fail "a failed venv build did not stop apply"
[ ! -e "$V/venv/bin/python" ] || fail "a failed venv build left a venv"
bash "$STEP" apply > /dev/null || fail "the second apply of 20 failed"
bash "$STEP30" apply > /dev/null || fail "the second apply of 30 failed"
[ -f "$T/root/svr/plex/config/kometa.yml" ] || fail "30 did not write kometa.yml on the second apply"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "third plan of 20 did not end changes: 0"
[ "$(bash "$STEP30" plan | tail -n 1)" = "changes: 0" ] || fail "third plan of 30 did not end changes: 0"

# (6) The pins are the spec's, and the step and this test stay small.
has "$STEP" "ae5e4582ceca947285686df8e46889f8fcade5f393b1aa562013416db8dafc8b"
has "$STEP" "24c66945b05ff19cc2ffe57be36b8bf4bbae660a27f4c62cec46e2f391728a63"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "20-kometa is over 120 lines"
[ "$(wc -l < "$0")" -le 150 ] || fail "plex-kometa.test.sh is over 150 lines"

echo "ok: plex-kometa.test"
