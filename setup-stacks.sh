#!/usr/bin/env bash
# SI-FR-01 MVP 1 (ST280): the stacks installer. Run from the stacks clone: ./setup-stacks.sh [flags]
# It finds Go (the one on the PATH, or mise's Go for this folder's mise.toml), then runs cmd/setup-stacks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

GO=()
if command -v go >/dev/null 2>&1; then
  GO=(go)
elif command -v mise >/dev/null 2>&1 && (cd "$ROOT" && mise where go >/dev/null 2>&1); then
  GO=(mise x go -- go)
elif [ -x "${MACHINE_MISE_SHIMS:-/opt/mise/shims}/go" ]; then
  # SI-NFR-01 (ST556): machine's setup puts Go in the machine-wide shims, which a throwaway user's PATH may lack.
  GO=("${MACHINE_MISE_SHIMS:-/opt/mise/shims}/go")
fi

missing=()
[ "${#GO[@]}" -gt 0 ] || missing+=("Go")
command -v git >/dev/null 2>&1 || missing+=("git")
command -v sudo >/dev/null 2>&1 || missing+=("sudo")
if [ "${#missing[@]}" -gt 0 ]; then
  echo "error: missing ${missing[*]}. Run ./setup.sh --profile server from your machine clone, then run this again." >&2
  exit 1
fi

# SI-FR-10 (ST498): a run that reads or changes root-owned state needs sudo, and the steps call sudo themselves.
# Check it here, before any step, so the password is asked once, up front, and never in the middle of a run.
needs_root=""
for arg in "$@"; do
  case "$arg" in
    --help) needs_root=""; break ;;
    --stack | --apply | --check) needs_root=1 ;;
  esac
done
if [ -n "$needs_root" ] && ! sudo -n true 2>/dev/null; then
  if [ ! -t 0 ]; then
    printf 'no terminal to ask for the sudo password; run: sudo -v && %s%s\n' "$ROOT/setup-stacks.sh" "$(printf ' %q' "$@")" >&2
    exit 1
  fi
  echo "setup-stacks.sh needs sudo: its steps read root-owned files and change system files. Asking for your password once." >&2
  sudo -v || exit 1
fi

cd "$ROOT"
# The program finds every location that is this clone through STACKS_CLONE (SI-FR-05); nothing else is computed from home.
export STACKS_CLONE="$ROOT"
# Build into a temp folder and run that binary, so its exit code (0, 1 or 2) is the script's exit code.
# (go run exits 1 whenever the program exits non-zero.) Nothing is cached between calls.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"${GO[@]}" build -o "$tmp/setup-stacks" ./cmd/setup-stacks
"$tmp/setup-stacks" "$@"
