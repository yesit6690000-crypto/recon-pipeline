#!/bin/bash
# Step 1 — subdomain + historical-URL pulls (PASSIVE, sequential, no bursts)
# Usage: step1.sh <domain>
set -u
D="$1"
# STEP1_WORKDIR: caller override (step1_v2.sh passes its own domain dir, so
# the v1 baseline lands where the merge reads it — on the VM this is the
# same path as the default below; on the runner it is results/<domain>).
W="${STEP1_WORKDIR:-$HOME/workspace/documents/best-way-pipeline/$D}"
mkdir -p "$W"
cd "$W" || exit 1
LOG="$W/step1.log"
: > "$LOG"

get() { # get <outfile> <url>
  local out="$1" url="$2" code
  code=$(curl -s -o "$out" -w '%{http_code}' --max-time 20 -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36' "$url" 2>/dev/null || echo 000)
  echo "$(date -u +%H:%M:%S) $code $url -> $out ($(stat -c%s "$out" 2>/dev/null || echo 0) bytes)" | tee -a "$LOG"
  if [ "$code" = "000" ] || [ "$code" = "429" ]; then
    sleep 5
    code=$(curl -s -o "$out" -w '%{http_code}' --max-time 20 -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36' "$url" 2>/dev/null || echo 000)
    echo "$(date -u +%H:%M:%S) RETRY $code $url -> $out ($(stat -c%s "$out" 2>/dev/null || echo 0) bytes)" | tee -a "$LOG"
  fi
  sleep 2
}

get hackertarget_hostsearch.txt "https://api.hackertarget.com/hostsearch/?q=$D"
get subdomain_center.json    "https://api.subdomain.center/?domain=$D"
get certspotter.json         "https://api.certspotter.com/v1/issuances?domain=$D&include_subdomains=true&expand=dns_names"
get robtex_pdns.json         "https://freeapi.robtex.com/pdns/forward/$D"
get ctlogs.json              "https://api.ctlogs.dev/v1/hosts/$D"
get otx_urllist.json         "https://otx.alienvault.com/api/v1/indicators/domain/$D/url_list?limit=100"
get rapiddns.html            "https://rapiddns.io/subdomain/$D"
get arquivo_textsearch.json  "https://arquivo.pt/textsearch?versionHistory=$D&maxItems=50"
get arquivo_cdx_js.json      "https://arquivo.pt/wayback/cdx?url=$D/*&output=json&filter=statuscode:200&filter=mimetype:application/javascript&collapse=urlkey&limit=200"
get urlscan_search.json      "https://urlscan.io/api/v1/search/?q=domain%3A$D"
get hackertarget_pagelinks.txt "https://api.hackertarget.com/pagelinks/?q=$D"

# Extract subdomains from all text sources
DE="${D//./\\.}"
{ cat hackertarget_hostsearch.txt subdomain_center.json certspotter.json robtex_pdns.json ctlogs.json otx_urllist.json rapiddns.html urlscan_search.json 2>/dev/null; } \
  | grep -oE '[a-zA-Z0-9_.-]+\.'"${DE}" | tr 'A-Z' 'a-z' | sort -u > subs_all.txt
# strip leading dots / wildcards
sed -i 's/^\.//; s/^\*\.//' subs_all.txt; sort -u -o subs_all.txt subs_all.txt
echo "SUBDOMAINS total: $(wc -l < subs_all.txt)" | tee -a "$LOG"

# DoH liveness (dns.google), sequential, one per name
: > subs_live.txt; : > subs_dead.txt
while read -r s; do
  [ -z "$s" ] && continue
  r=$(curl -s --max-time 15 "https://dns.google/resolve?name=$s&type=A" 2>/dev/null)
  if echo "$r" | grep -q '"Answer"'; then echo "$s" >> subs_live.txt; else echo "$s" >> subs_dead.txt; fi
  sleep 1
done < subs_all.txt
echo "LIVE: $(wc -l < subs_live.txt)  DEAD/no-answer: $(wc -l < subs_dead.txt)" | tee -a "$LOG"
echo "DONE $D"
