#!/bin/bash
# step34_v2.sh — Pipeline v2 Steps 3–4 drop-in driver.
# Usage: bash step34_v2.sh <domain-dir>
#   <domain-dir> is a v1 domain dir (e.g. ~/workspace/documents/best-way-pipeline/tbsnews.net).
# Runs, in order, into the domain dir:
#   1. vulnapi_discover.sh  (Step 3 primary spec discovery + v1 probes kept)
#   2. robots_mine.sh       (Step 3 robots.txt / sitemap lead mining)
#   3. twopass_verify.sh    (Step 4 two-pass verification of js_grep_endpoints.txt;
#                            pass a different list file as $2 to verify another source,
#                            e.g. jsluice_endpoints.txt or a sourcemap endpoint list)
#   4. favicon_hash.py      (Step 4 favicon MMH3 hash pivot — queries recorded only)
#   5. checkov_spec.sh      (Step 3 spec audit — "no spec to audit" if none exists)
# PASSIVE ONLY: GETs only (except the single GraphQL introspection attempt,
# which is documented in graphql_retry_note.md and is NOT run by this driver).
# Sequential curls, sleep 1 between requests. Free, no signup, no card.
# Each step logs to step34_v2.log in the domain dir; a step that fails twice
# is marked BLOCKED in the log and the driver moves on to the next step.
set -u
S34="$(cd "$(dirname "$0")" && pwd)"

W="${1:-}"
LIST="${2:-}"
[ -n "$W" ] || { echo "Usage: bash step34_v2.sh <domain-dir> [<claimed-endpoints-file>]" >&2; exit 1; }
[ -d "$W" ] || { echo "ERROR: $W not a directory" >&2; exit 1; }

echo "===== step34_v2 $W $(date -u +%FT%TZ) =====" | tee -a "$W/step34_v2.log"
run_step() { # run_step <name> <cmd...>
  local name="$1"; shift
  echo "--- step34_v2: $name ---" | tee -a "$W/step34_v2.log"
  # No output redirect here: the step scripts tee their own lines into
  # step34_v2.log themselves; redirecting as well would duplicate every line.
  if "$@"; then
    echo "OK $name" | tee -a "$W/step34_v2.log"
  else
    echo "BLOCKED $name (exit $?) — moving on" | tee -a "$W/step34_v2.log"
  fi
}
run_step vulnapi_discover bash "$S34/vulnapi_discover.sh" "$W"
run_step robots_mine     bash "$S34/robots_mine.sh" "$W"
if [ -n "$LIST" ]; then
  run_step twopass_verify bash "$S34/twopass_verify.sh" "$W" "$LIST"
else
  run_step twopass_verify bash "$S34/twopass_verify.sh" "$W"
fi
run_step favicon_hash    python3 "$S34/favicon_hash.py" "$W"
run_step checkov_spec    bash "$S34/checkov_spec.sh" "$W"
echo "===== step34_v2 DONE $W $(date -u +%FT%TZ) =====" | tee -a "$W/step34_v2.log"
