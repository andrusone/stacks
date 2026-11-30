#!/usr/bin/env bash
# MON-FR-06 (ST318, ST358): restarts gatus and proves its history survived. Prints "ok restart", or one FAIL: line on stderr.
# Usage: prove-restart.sh. PROVE_URL is the page (default http://127.0.0.1:8080). PROVE_WAIT is the seconds to poll
# /health, and to wait for a result before the restart (default 30). MON_SUDO is as in 10-gatus (default sudo, empty means none). Writes nothing and never reboots.
set -euo pipefail

URL="${PROVE_URL:-http://127.0.0.1:8080}"
WAIT="${PROVE_WAIT:-30}"
SUDO="${MON_SUDO-sudo}"
root_run() { ${SUDO:+"$SUDO"} "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
suites() { curl -fsS "$URL/api/v1/suites/statuses" 2>/dev/null || true; }

# A result must exist before the restart, or there is no history to prove: wait up to WAIT seconds for the suites list to hold one.
for _ in $(seq "$WAIT"); do
  case "$(suites)" in *'"timestamp"'*) break ;; esac
  sleep 1
done

start="$(date -u +%s)"
root_run systemctl restart gatus.service || fail "systemctl restart gatus.service exited non-zero"

code=000
for _ in $(seq "$WAIT"); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "$URL/health" || true)"
  [ "$code" = 200 ] && break
  sleep 1
done
[ "$code" = 200 ] || fail "/health on $URL did not answer 200 within $WAIT seconds (last answer $code)"

body="$(suites)"
[ -n "$body" ] || fail "/api/v1/suites/statuses on $URL gave no answer"

# A result stamped before the restart is history that survived it. Gatus writes ISO 8601 timestamps in UTC.
old=0
while read -r ts; do
  t="$(date -u -d "$ts" +%s 2>/dev/null || echo 0)"
  if [ "$t" -gt 0 ] && [ "$t" -lt "$start" ]; then old=1; break; fi
done < <(printf '%s\n' "$body" | grep -o '"timestamp":"[^"]*"' | cut -d'"' -f4)
[ "$old" -eq 1 ] || fail "no result on $URL is older than the restart; the history did not survive it"

echo "ok restart"
