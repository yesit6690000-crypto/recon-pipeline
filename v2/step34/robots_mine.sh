#!/bin/bash
# robots_mine.sh — Pipeline v2 Step 3 (robots.txt / sitemap lead mining).
# Usage: bash robots_mine.sh <domain-dir>
#   Fetches /robots.txt (and /sitemap.xml if robots.txt links one) for every
#   host in hosts_to_check.txt, extracts Disallow/Allow paths that look
#   API-ish (/api/..., /graphql, *.json, /v1, /v2, /rest, /openapi, /swagger),
#   then curl-verifies each candidate with a GET and records the status.
#   Output: robots_leads.txt in the domain dir; raw files robots_<host>.txt
#   and sitemap_<host>.xml kept alongside.
# PASSIVE ONLY: GETs only. Sequential, sleep 1. Free, no signup.
# Verdict rule: a lead is VERIFIED only on HTTP 200 with a non-trivial body
#   (>100 bytes). Anything else is UNCONFIRMED (e.g. needs query params) or
#   dead — never recorded as found.
set -u
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36'
UA2='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36'

W="${1:-}"
[ -n "$W" ] || { echo "Usage: bash robots_mine.sh <domain-dir>" >&2; exit 1; }
[ -f "$W/hosts_to_check.txt" ] || { echo "ERROR: $W/hosts_to_check.txt not found" >&2; exit 1; }
cd "$W" || exit 1
mkdir -p robots

echo "===== robots_mine $W $(date -u +%FT%TZ) =====" | tee -a step34_v2.log
: > robots_leads_raw.txt
for h in $(cat hosts_to_check.txt); do
  [ -z "$h" ] && continue
  code=$(curl -s -o "robots/$h.robots.txt" -w '%{http_code}' --max-time 15 -A "$UA" "https://$h/robots.txt" 2>/dev/null || true); code=${code:-000}
  echo "ROBOTS $h: $code ($(stat -c%s "robots/$h.robots.txt" 2>/dev/null || echo 0) bytes)" | tee -a step34_v2.log
  [ "$code" = "200" ] || { sleep 1; continue; }
  # sitemap link inside robots.txt (first one only)
  sm=$(grep -i '^Sitemap:' "robots/$h.robots.txt" | head -1 | awk '{print $2}' || true)
  if [ -n "$sm" ]; then
    smcode=$(curl -s -o "robots/$h.sitemap.xml" -w '%{http_code}' --max-time 15 -A "$UA" "$sm" 2>/dev/null || true); smcode=${smcode:-000}
    echo "SITEMAP $h: $smcode $sm" | tee -a step34_v2.log
  fi
  # API-ish Disallow/Allow paths -> candidate URLs on the same host
  grep -iE '^(Disallow|Allow):' "robots/$h.robots.txt" \
    | sed -E 's/^[Dd]isallow:[[:space:]]*//; s/^[Aa]llow:[[:space:]]*//' \
    | grep -iE '/(api|graphql|v1|v2|v3|rest|openapi|swagger)|[.]json' \
    | sed -E 's/[?].*$//; s/[*]$//' \
    | grep -E '^/' \
    | sed "s#^#https://$h#" | sort -u >> robots_leads_raw.txt || true
  sleep 1
done
sort -u -o robots_leads_raw.txt robots_leads_raw.txt 2>/dev/null || true
echo "ROBOTS raw API-ish candidates: $(wc -l < robots_leads_raw.txt)" | tee -a step34_v2.log

: > robots_leads.txt
while read -r u; do
  [ -z "$u" ] && continue
  body="/tmp/robots_lead_body_$$.bin"
  code=$(curl -s -o "$body" -w '%{http_code}' --max-time 15 -A "$UA2" "$u" 2>/dev/null || true); code=${code:-000}
  size=$(stat -c%s "$body" 2>/dev/null || echo 0)
  rm -f "$body"
  if [ "$code" = "200" ] && [ "$size" -gt 100 ]; then
    echo "VERIFIED $code ${size}B $u" >> robots_leads.txt
  elif [ "$code" = "200" ]; then
    echo "UNCONFIRMED $code ${size}B $u (200 but trivial/empty body)" >> robots_leads.txt
  else
    echo "UNCONFIRMED $code ${size}B $u" >> robots_leads.txt
  fi
  echo "LEAD $code ${size}B $u" | tee -a step34_v2.log
  sleep 1
done < robots_leads_raw.txt
echo "ROBOTS leads: $(grep -c '^VERIFIED' robots_leads.txt 2>/dev/null || true) verified, $(grep -c '^UNCONFIRMED' robots_leads.txt 2>/dev/null || true) unconfirmed" | tee -a step34_v2.log
echo "DONE robots_mine $W" | tee -a step34_v2.log
