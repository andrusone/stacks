#!/usr/bin/env bash
# SI-NFR-01 (ST556): setup-stacks.sh finds Go in the machine-wide mise shims when the PATH and the folder's mise
# do not. A bare PATH holds no go and no mise; MACHINE_MISE_SHIMS names a folder with a stub go. Nothing real runs:
# the stub go writes a stub program. Runs in a temp folder it removes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# A bare PATH: the tools the script needs (bash, git, sudo, coreutils), and no go and no mise.
mkdir -p "$T/bare" "$T/shims" "$T/empty"
for tool in bash env dirname mktemp rm cat chmod git sudo; do
  real="$(command -v "$tool")" || fail "the host has no $tool"
  ln -s "$real" "$T/bare/$tool"
done
for tool in go mise; do
  [ -e "$T/bare/$tool" ] && fail "the bare PATH holds $tool"
done

# The machine-wide shims folder holds a stub go that says it ran.
cat > "$T/shims/go" <<'STUB'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = -o ]; then out="$2"; shift; fi
  shift
done
printf '#!/usr/bin/env bash\necho "program ran: $*"\n' > "$out"
chmod +x "$out"
STUB
chmod +x "$T/shims/go"

run() { env -i PATH="$T/bare" HOME="$T/empty" MACHINE_MISE_SHIMS="$1" "$T/bare/bash" "$ROOT/setup-stacks.sh" --help; }

# (1) With the shims folder named, the script reaches the program through the shim's go.
run "$T/shims" > "$T/with.out" 2> "$T/with.err" || fail "--help exited non-zero with a shims folder: $(cat "$T/with.err")"
grep -Fq "missing Go" "$T/with.err" "$T/with.out" && fail "the script said missing Go with a shims folder"
grep -Fq "program ran: --help" "$T/with.out" || fail "the script did not build and run the program through the shims go (stdout: $(cat "$T/with.out"))"

# (2) With no shims folder, the same missing Go line as before, and exit 1.
run "$T/none" > "$T/without.out" 2> "$T/without.err"
code=$?
[ "$code" -eq 1 ] || fail "exit with no shims folder was $code, want 1"
grep -Fq "error: missing Go." "$T/without.err" || fail "no shims folder did not print the missing Go line: $(cat "$T/without.err")"

echo "ok find-go"
