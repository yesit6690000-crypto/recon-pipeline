#!/bin/bash
# twopass_verify.sh — Pipeline v2 Step 4 (two-pass verification).
# Usage: bash twopass_verify.sh <domain-dir> [<claimed-endpoints-file>]
#   <claimed-endpoints-file> defaults to js_grep_endpoints.txt in the domain
#   dir (one URL per line; relative /api/... paths are resolved against the
#   domain root). Also accepts jsluice_endpoints.txt / sourcemap outputs —
#   any line containing a URL or /api|/v1|/v2|/v3|/graphql|/json|/rest path.
#   The FIRST pass is whatever tool claimed the endpoint (jsluice, js_grep,
#   sourcemap, jshound...). THIS script is the SECOND, independent pass:
#   a fresh curl with a DIFFERENT User-Agent string re-fetches every URL.
#   An endpoint only enters verified_endpoints.txt if the second fetch
#   returns HTTP 200 with a non-trivial body (>100 bytes). Everything else
#   goes to unverified_endpoints.txt with its status/size as the reason.
#   The agent/tool that finds an endpoint is never the one that confirms it.
# PASSIVE ONLY: GETs only. Sequential, sleep 1. Free, no signup.
# Bound: first 200 candidate lines (keeps a run bounded; raise with env
#   TWOPASS_MAX=N if a domain genuinely needs more).
set -u
UA2='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36'
MAX="${TWOPASS_MAX:-200}"

W="${1:-}"
LIST="${2:-}"
[ -n "$W" ] || { echo "Usage: bash twopass_verify.sh <domain-dir> [<claimed-endpoints-file>]" >&2; exit 1; }
[ -d "$W" ] || { echo "ERROR: $W not a directory" >&2; exit 1; }
cd "$W" || exit 1
D="$(basename "$PWD")"
[ -z "$LIST" ] && LIST="js_grep_endpoints.txt"
[ -f "$LIST" ] || { echo "ERROR: claimed-endpoint list $LIST not found in $W" >&2; exit 1; }

echo "===== twopass_verify $W list=$LIST $(date -u +%FT%TZ) =====" | tee -a step34_v2.log
# Normalise: absolute URLs kept; protocol-relative //host/... resolved to
# https://host/...; relative /... paths resolved vs domain root;
# bare host-relative paths dropped; dedupe; cap at $MAX.
: > twopass_candidates.txt
grep -oE 'https?://[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+' "$LIST" 2>/dev/null | sort -u >> twopass_candidates.txt || true
grep -oE '//[A-Za-z0-9._-]+/[A-Za-z0-9./_?=&-]*' "$LIST" 2>/dev/null | sed 's#^//#https://#' | sort -u >> twopass_candidates.txt || true
grep -oE '(^|[^A-Za-z0-9:/._-])/(api|v1|v2|v3|graphql|json|rest)[A-Za-z0-9./_?=&-]*' "$LIST" 2>/dev/null \
  | grep -oE '/(api|v1|v2|v3|graphql|json|rest)[A-Za-z0-9./_?=&-]*' \
  | sed "s#^#https://$D#" | sort -u >> twopass_candidates.txt || true
sort -u -o twopass_candidates.txt twopass_candidates.txt 2>/dev/null || true
head -"$MAX" twopass_candidates.txt > twopass_candidates_capped.txt && mv twopass_candidates_capped.txt twopass_candidates.txt
echo "TWOPASS candidates: $(wc -l < twopass_candidates.txt) (cap $MAX)" | tee -a step34_v2.log

: > verified_endpoints.txt; : > unverified_endpoints.txt
while read -r u; do
  [ -z "$u" ] && continue
  body="/tmp/twopass_body_$$.bin"
  code=$(curl -s -o "$body" -w '%{http_code}' --max-time 15 -A "$UA2" "$u" 2>/dev/null || true); code=${code:-000}
  size=$(stat -c%s "$body" 2>/dev/null || echo 0)
  rm -f "$body"
  if [ "$code" = "200" ] && [ "$size" -gt 100 ]; then
    echo "VERIFIED $code ${size}B $u" >> verified_endpoints.txt
  else
    echo "UNVERIFIED $code ${size}B $u" >> unverified_endpoints.txt
  fi
  sleep 1
done < twopass_candidates.txt
echo "TWOPASS verified: $(wc -l < verified_endpoints.txt), unverified: $(wc -l < unverified_endpoints.txt)" | tee -a step34_v2.log
echo "DONE twopass_verify $W" | tee -a step34_v2.log
