#!/bin/bash
# run_pipeline.sh — best-way recon pipeline, Steps 1-4 (PASSIVE only).
# Runs on a GitHub Actions ubuntu-latest runner (fresh IP) OR locally.
# Usage: bash run_pipeline.sh <domain> [<domain> ...]
# Output: results/<domain>/ (raw outputs + index.md per domain)
set -u
export PATH="$HOME/tools/bin:$HOME/.local/bin:$PATH"

UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36'

get() { # get <outfile> <url>
  local out="$1" url="$2" code
  code=$(curl -s -o "$out" -w '%{http_code}' --max-time 20 -A "$UA" "$url" 2>/dev/null || echo 000)
  echo "$(date -u +%H:%M:%S) $code $url -> $out ($(stat -c%s "$out" 2>/dev/null || echo 0) bytes)"
  if [ "$code" = "000" ] || [ "$code" = "429" ]; then
    sleep 5
    code=$(curl -s -o "$out" -w '%{http_code}' --max-time 20 -A "$UA" "$url" 2>/dev/null || echo 000)
    echo "$(date -u +%H:%M:%S) RETRY $code $url -> $out ($(stat -c%s "$out" 2>/dev/null || echo 0) bytes)"
  fi
  sleep 2
}

run_domain() {
  local D="${1:-}"
  if [ -z "$D" ]; then echo "ERROR: run_domain called with no domain argument" >&2; return 1; fi
  local W="results/$D"
  mkdir -p "$W/js" "$W/hosts"
  cd "$W" || return 1
  echo "===== $D $(date -u +%FT%TZ) =====" | tee step.log

  # ---- Step 1: subdomains + historical URLs ----
  get hackertarget_hostsearch.txt "https://api.hackertarget.com/hostsearch/?q=$D" | tee -a step.log
  get subdomain_center.json    "https://api.subdomain.center/?domain=$D" | tee -a step.log
  get certspotter.json         "https://api.certspotter.com/v1/issuances?domain=$D&include_subdomains=true&expand=dns_names" | tee -a step.log
  get robtex_pdns.json         "https://freeapi.robtex.com/pdns/forward/$D" | tee -a step.log
  get ctlogs.json              "https://api.ctlogs.dev/v1/hosts/$D" | tee -a step.log
  get otx_urllist.json         "https://otx.alienvault.com/api/v1/indicators/domain/$D/url_list?limit=100" | tee -a step.log
  get rapiddns.html            "https://rapiddns.io/subdomain/$D" | tee -a step.log
  get arquivo_textsearch.json  "https://arquivo.pt/textsearch?versionHistory=$D&maxItems=50" | tee -a step.log
  get arquivo_cdx_js.json      "https://arquivo.pt/wayback/cdx?url=$D/*&output=json&filter=statuscode:200&filter=mimetype:application/javascript&collapse=urlkey&limit=200" | tee -a step.log
  get urlscan_search.json      "https://urlscan.io/api/v1/search/?q=domain%3A$D" | tee -a step.log
  get hackertarget_pagelinks.txt "https://api.hackertarget.com/pagelinks/?q=$D" | tee -a step.log

  DE="${D//./\\.}"
  { cat hackertarget_hostsearch.txt subdomain_center.json certspotter.json robtex_pdns.json ctlogs.json otx_urllist.json rapiddns.html urlscan_search.json 2>/dev/null; } \
    | grep -oE '[a-zA-Z0-9_.-]+\.'"${DE}" | tr 'A-Z' 'a-z' | sed 's/^\.//; s/^\*\.//' | sort -u > subs_all.txt
  echo "SUBDOMAINS total: $(wc -l < subs_all.txt)" | tee -a step.log

  : > subs_live.txt; : > subs_dead.txt
  while read -r s; do
    [ -z "$s" ] && continue
    r=$(curl -s --max-time 15 "https://dns.google/resolve?name=$s&type=A" 2>/dev/null)
    if echo "$r" | grep -q '"Answer"'; then echo "$s" >> subs_live.txt; else echo "$s" >> subs_dead.txt; fi
    sleep 1
  done < subs_all.txt
  echo "LIVE: $(wc -l < subs_live.txt) DEAD: $(wc -l < subs_dead.txt)" | tee -a step.log

  # ---- Step 2: live hosts -> JS bundles -> endpoints/secrets ----
  # Cap hosts: root + www + first 10 live subdomains
  { echo "$D"; echo "www.$D"; head -10 subs_live.txt; } | sort -u > hosts_to_check.txt
  : > js_urls.txt
  for h in $(cat hosts_to_check.txt); do
    code=$(curl -s -o "hosts/$h.html" -w '%{http_code}' --max-time 20 -A "$UA" "https://$h/" 2>/dev/null || echo 000)
    echo "HOST $h homepage: $code" | tee -a step.log
    [ "$code" = "200" ] || continue
    grep -oE '(src|href)="[^"]+\.js[^"]*"' "hosts/$h.html" | sed -E 's/^(src|href)="//; s/"$//' >> js_urls.txt || true
    # Obscura assets if available
    if command -v obscura >/dev/null 2>&1; then
      obscura --allow-private-network fetch --dump assets "https://$h/" --timeout 90 > "hosts/$h.assets.jsonl" 2>"hosts/$h.assets.err" || true
      grep -oE '"[^"]+\.js[^"]*"' "hosts/$h.assets.jsonl" 2>/dev/null | tr -d '"' >> js_urls.txt || true
    fi
    sleep 2
  done
  # archived JS from arquivo CDX
  grep -oE 'https?://[^"\\ ]+\.js[^"\\ ]*' arquivo_cdx_js.json 2>/dev/null >> js_urls.txt || true
  # urlscan JS/XHR lists (first scan result uuids)
  grep -oE 'https?://[^"\\ ]+\.js[^"\\ ]*' urlscan_search.json 2>/dev/null >> js_urls.txt || true
  # normalise: make relative URLs absolute, dedupe, cap 40
  sed -i -E "s#^//#https://#; s#^/#https://$D/#" js_urls.txt
  grep -E '^https?://' js_urls.txt | sort -u | head -40 > js_urls_clean.txt
  echo "JS URLS: $(wc -l < js_urls_clean.txt)" | tee -a step.log

  : > jsluice_endpoints.txt; : > scriptlens_out.txt; : > js_grep_endpoints.txt
  i=0
  while read -r u; do
    i=$((i+1))
    f="js/js_$(printf %02d $i).js"
    code=$(curl -s -o "$f" -w '%{http_code}' --max-time 15 -A "$UA" "$u" 2>/dev/null || echo 000)
    echo "JS $i $code $u ($(stat -c%s "$f" 2>/dev/null || echo 0) bytes)" >> step.log
    [ "$code" = "200" ] || continue
    if command -v jsluice >/dev/null 2>&1; then
      { echo "### $u"; jsluice urls "$f" 2>/dev/null || true; jsluice secrets "$f" 2>/dev/null || true; } >> jsluice_endpoints.txt
    fi
    # cheap pattern grep fallback (always runs)
    grep -oE '(https?://[a-zA-Z0-9./_-]+)?/(api|v1|v2|v3|graphql|json|rest)[a-zA-Z0-9./_?=&-]*' "$f" 2>/dev/null | sort -u >> js_grep_endpoints.txt || true
    sleep 1
  done < js_urls_clean.txt
  sort -u -o js_grep_endpoints.txt js_grep_endpoints.txt 2>/dev/null || true
  # ScriptLens on the homepage(s) if installed
  if command -v scriptlens >/dev/null 2>&1; then
    for h in $(head -2 hosts_to_check.txt); do
      timeout 180 scriptlens -u "https://$h/" -o "scriptlens_$h.json" >> scriptlens_out.txt 2>&1 || echo "scriptlens failed for $h" >> scriptlens_out.txt
      sleep 2
    done
  else
    echo "scriptlens not installed" >> scriptlens_out.txt
  fi

  # ---- Step 3: API spec probes (deterministic curl) + api-to-tools best effort ----
  : > spec_paths_found.txt
  for h in $(cat hosts_to_check.txt); do
    for p in openapi.json swagger.json swagger/v1/swagger.json api/openapi.json api/swagger.json graphql api/graphql .well-known/openapi.json; do
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -A "$UA" "https://$h/$p" 2>/dev/null || echo 000)
      [ "$code" = "200" ] && echo "https://$h/$p ($code)" >> spec_paths_found.txt
      sleep 1
    done
  done
  if command -v api-to-tools >/dev/null 2>&1; then
    while read -r s; do
      u="${s% (*}"; echo "### $u" >> api_to_tools_out.txt
      timeout 60 api-to-tools list "$u" >> api_to_tools_out.txt 2>&1 || echo "list failed for $u" >> api_to_tools_out.txt
      timeout 60 api-to-tools info "$u" >> api_to_tools_out.txt 2>&1 || true
    done < spec_paths_found.txt
  else
    echo "api-to-tools not installed" > api_to_tools_out.txt
  fi

  # ---- Step 4: verify ONLY the confirmed surface (curl + Nuclei) ----
  : > nuclei_out.txt
  if command -v nuclei >/dev/null 2>&1; then
    nuclei -update-templates -silent >/dev/null 2>&1 || true
    if [ -d "$HOME/nuclei-templates/http/exposures/apis" ]; then
      nuclei -l hosts_to_check.txt -t "$HOME/nuclei-templates/http/exposures/apis/" -severity info,low,medium,high,critical -silent -o nuclei_out.txt 2>/dev/null || echo "nuclei run failed" >> nuclei_out.txt
    else
      echo "nuclei api-exposure templates not found, skipped" >> nuclei_out.txt
    fi
  else
    echo "nuclei not installed" >> nuclei_out.txt
  fi

  # ---- Step 5: per-domain index ----
  {
    echo "# Index — $D (runner: $(hostname), $(date -u +%FT%TZ))"
    echo
    echo "## Subdomains: $(wc -l < subs_all.txt) total, $(wc -l < subs_live.txt) live (DoH), $(wc -l < subs_dead.txt) dead"
    echo
    echo "### Live subdomains"
    cat subs_live.txt
    echo
    echo "### Dead / no-answer subdomains"
    cat subs_dead.txt
    echo
    echo "### Hosts checked: $(wc -l < hosts_to_check.txt)"
    cat hosts_to_check.txt
    echo
    echo "### JS bundles analysed: $(wc -l < js_urls_clean.txt)"
    cat js_urls_clean.txt
    echo
    echo "### Spec paths found (200):"
    cat spec_paths_found.txt
    echo
    echo "### jsluice endpoints (raw in jsluice_endpoints.txt):"
    grep -E 'https?://|/api|/v[123]/|graphql' jsluice_endpoints.txt 2>/dev/null | sort -u | head -100
    echo
    echo "### JS pattern-grep endpoints:"
    cat js_grep_endpoints.txt
    echo
    echo "### Nuclei findings:"
    cat nuclei_out.txt
  } > index.md
  echo "DONE $D" | tee -a step.log
  cd ../.. || return 1
}

mkdir -p results
if [ "$#" -eq 0 ]; then
  echo "Usage: bash run_pipeline.sh <domain> [<domain> ...]" >&2
  echo "Example: bash run_pipeline.sh tbsnews.net prothomalo.com bd-pratidin.com" >&2
  exit 1
fi
for d in "$@"; do run_domain "$d"; done
echo "ALL DONE"
