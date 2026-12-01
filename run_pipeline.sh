#!/bin/bash
# run_pipeline.sh — best-way recon pipeline, Steps 1-4 (PASSIVE only).
# Runs on a GitHub Actions ubuntu-latest runner (fresh IP) OR locally.
# Usage: bash run_pipeline.sh <domain> [<domain> ...]
# Output: results/<domain>/ (raw outputs + index.md per domain)
set -u
export PATH="$HOME/tools/bin:$HOME/tools/venv-v2/bin:$HOME/.local/bin:$PATH"
# Repo root at invocation (run_pipeline.sh is run from the repo root);
# run_domain() cd's into results/<domain>, so v2 paths use $ROOT as the
# local fallback when $GITHUB_WORKSPACE is unset (runner).
ROOT="$PWD"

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
  # W is now ABSOLUTE (cwd). The v2 drivers below are called AFTER this cd,
  # and a relative $W would resolve UNDER the domain dir itself — Actions
  # run 46566205850: step2_v2.sh got 'results/<domain>' and failed with
  # "need <domain-dir> with js/", and all step34 drivers BLOCKED the same way.
  W="$PWD"
  echo "===== $D $(date -u +%FT%TZ) =====" | tee step.log

  # ---- Step 1 (v2): subdomains + historical URLs + crt.name + DoH sweep
  #      + GitHub code search + subfinder + urlfinder ----
  # step1_v2.sh runs the v1 sources itself (Step A), then the v2 additions,
  # and merges everything into subs_all/live/dead in this directory.
  # It probes proxy freshness before the Go tools and retries each Go tool
  # once if it returns empty (OTX/Common Crawl flap through the VM proxy).
  # On the runner, GitHub code search uses the workflow-token wrapper
  # (gh_api_token.sh); on the VM it uses tools/gh_api.py (surrogate).
  if [ -n "${GITHUB_WORKSPACE:-}" ]; then
    STEP1_V2_DIR="$GITHUB_WORKSPACE/v2/step1" STEP1_V2_WORKDIR="$PWD" \
      GH_API="$GITHUB_WORKSPACE/v2/step1/gh_api_token.sh" \
      bash "$GITHUB_WORKSPACE/v2/step1/step1_v2.sh" "$D" | tee -a step.log
  else
    STEP1_V2_DIR="$ROOT/v2/step1" STEP1_V2_WORKDIR="$PWD" \
      bash "$ROOT/v2/step1/step1_v2.sh" "$D" | tee -a step.log
  fi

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
    sleep 1
  done < js_urls_clean.txt
  sort -u -o js_grep_endpoints.txt js_grep_endpoints.txt 2>/dev/null || true
  # ---- Step 2 v2 layered (see v2/step2/) ----
  # Phase A hash-skip + sourcemaps + fast sweep; Phase B parallel jshound
  # + secret voters on changed bundles only; Phase C merge + hash store.
  # (The jsluice+grep sweep above was removed from the loop — the driver
  # re-runs it in the fast sweep with the identical commands.)
  bash "${GITHUB_WORKSPACE:-$ROOT}/v2/step2/step2_v2.sh" "$W" >> step.log 2>&1 || echo "STEP2 v2 driver failed (see step2_v2.log)" >> step.log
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

  # ---- Step 3 (v2): VulnAPI discover + robots mining + spec audit ----
  # Primary spec discovery; the v1 probe loop above stays as cheap baseline.
  V2D="${GITHUB_WORKSPACE:-$ROOT}/v2/step34"
  bash "$V2D/vulnapi_discover.sh" "$W" || echo "v2 step3 discover BLOCKED" | tee -a step.log
  bash "$V2D/robots_mine.sh" "$W" || echo "v2 robots BLOCKED" | tee -a step.log
  bash "$V2D/checkov_spec.sh" "$W" || echo "v2 checkov BLOCKED" | tee -a step.log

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

  # ---- Step 4 (v2): two-pass verification + favicon hash pivot ----
  bash "$V2D/twopass_verify.sh" "$W" || echo "v2 twopass BLOCKED" | tee -a step.log
  python3 "$V2D/favicon_hash.py" "$W" || echo "v2 favicon BLOCKED" | tee -a step.log
  # GraphQL introspection retry: RUNNER ONLY, per v2/step34/graphql_retry_note.md
  # (VM result was INCONCLUSIVE — POST timed out twice while GETs worked).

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
    echo "### Step 1 v2 additions (crt.name / DoH sweep / GitHub / subfinder / urlfinder):"
    cat step1_v2_summary.txt
    echo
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
    echo "### Step 2 v2 layered summary:"
    grep -E '^(HASH-SKIP|SOURCEMAPS|FAST SWEEP|JSHOUND|SECRET VOTES|MERGED)' step2_v2.log 2>/dev/null || echo none
    echo
    echo "### Merged endpoints (all engines, deduped):"
    cat endpoints_merged.txt 2>/dev/null || echo none
    echo
    echo "### Source-map harvest:"
    cat sourcemaps_found.txt 2>/dev/null || echo none
    echo
    echo "### jshound endpoints (openapi.json in jshound/):"
    cat jshound/endpoints.txt 2>/dev/null || echo none
    echo
    echo "### Secret votes:"
    cat secret_votes.md 2>/dev/null || echo none
    echo
    echo
    echo "### Nuclei findings:"
    cat nuclei_out.txt
    echo
    echo "### VulnAPI discover (v2):"
    cat vulnapi_discover.txt
    echo
    echo "### Robots.txt leads (v2):"
    cat robots_leads.txt
    echo
    echo "### Two-pass verified endpoints (v2):"
    cat verified_endpoints.txt
    echo
    echo "### Two-pass unverified endpoints (v2):"
    cat unverified_endpoints.txt
    echo
    echo "### Favicon hashes (v2):"
    cat favicon_hashes.txt
    echo
    echo "### Checkov spec audit (v2):"
    cat checkov_spec_out.txt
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
