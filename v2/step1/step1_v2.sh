#!/bin/bash
# step1_v2.sh — Step 1 driver v2 (PASSIVE ONLY, sequential, no bursts)
# Usage: step1_v2.sh <domain> [--skip-v1]
#   Runs v1 step1.sh first (unless --skip-v1), then the v2 additions:
#     1. crt.name CT list            -> crtname.json / crtname_new.txt
#     2. DoH record sweep TXT/MX/CAA/TLSA/SRV -> doh_records.json / doh_vendor_map.txt
#     3. GitHub code search (gh_api.py v2)      -> github_codesearch.json
#     4. subfinder v2.17.0 (pinned, checksum-verified) -s crtname,subdomaincenter
#     5. urlfinder v0.0.3 (pinned, checksum-verified) -s alienvault,commoncrawl,waybackarchive
#   All new names get DoH A-record liveness and are merged into
#   subs_all.txt / subs_live.txt / subs_dead.txt (dead names are RECORDED, never dropped).
# Output dir is the v1 per-domain dir: ~/workspace/documents/best-way-pipeline/<domain>/
# Tools (pinned binaries + checksums) live in this script's own dir.
# Free only, no signups, no card, no API keys. DoH TXT strings are VERIFICATION
# TOKENS, not secrets — never use them to log in anywhere.
set -u
D="${1:-}"
[ -z "$D" ] && { echo "Usage: step1_v2.sh <domain> [--skip-v1]" >&2; exit 1; }
SKIP_V1=0; [ "${2:-}" = "--skip-v1" ] && SKIP_V1=1

# V1DIR: repo root, derived from this script's own location — the old
# hardcoded $HOME/workspace/... path does not exist on the runner, so
# v1 step1.sh failed there (Actions run 46566205850: WARNING + baseline 0).
# Works on the VM and the runner; override with V1DIR env if needed.
V1DIR="${V1DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
V2DIR="${STEP1_V2_DIR:-$V1DIR/v2/step1}"
W="${STEP1_V2_WORKDIR:-$V1DIR/$D}"
GH_API="${GH_API:-$V1DIR/tools/gh_api.py}"
mkdir -p "$W"; cd "$W" || exit 1
LOG="$W/step1_v2.log"
: > "$LOG"
# Coordinator hardening: temp proxy configs hold the rotating egress-proxy
# token (mode 0600, deleted after each Go run) — make sure a mid-run kill
# can never leave one behind in the domain dir.
trap 'rm -f "$W/.subfinder_proxy.yaml" "$W/.urlfinder_proxy.yaml" 2>/dev/null' EXIT
say() { echo "$(date -u +%H:%M:%S) $*" | tee -a "$LOG"; }

# get_v2 <outfile> <url> — same retry semantics as v1 get(), but retries TWICE
# on 000/429 (the egress proxy flaps; one retry is not always enough).
get_v2() {
  local out="$1" url="$2" code attempt
  : > "$out"
  code=000
  for attempt in 1 2 3; do
    code=$(curl -s -o "$out" -w '%{http_code}' --max-time 20 -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36' "$url" 2>/dev/null || echo 000)
    say "$code $url -> $out ($(stat -c%s "$out" 2>/dev/null || echo 0) bytes)"
    if [ "$code" != "000" ] && [ "$code" != "429" ]; then break; fi
    [ "$attempt" = "3" ] && break
    sleep 5
    say "RETRY $attempt $url"
  done
  sleep 2
}

# doh_live <name> — 1 = Answer present, 0 = no answer (uses dns.google, like v1)
doh_live() {
  local r
  r=$(curl -s --max-time 15 "https://dns.google/resolve?name=$1&type=A" 2>/dev/null)
  echo "$r" | grep -q '"Answer"' && echo 1 || echo 0
}

# split_new <source_new_file> <live_out> <dead_out> — DoH-check each name, sleep 1 between
split_new() {
  local src="$1" live_out="$2" dead_out="$3"
  : > "$live_out"; : > "$dead_out"
  [ -s "$src" ] || return 0
  while read -r s; do
    [ -z "$s" ] && continue
    if [ "$(doh_live "$s")" = "1" ]; then echo "$s" >> "$live_out"; else echo "$s" >> "$dead_out"; fi
    sleep 1
  done < "$src"
}

# ---- Step A: v1 sources (full refresh) ----
if [ "$SKIP_V1" = "1" ]; then
  say "SKIP_V1=1 — v1 step1.sh NOT re-run; using existing subs_*.txt in $W"
else
  say "=== Step A: v1 step1.sh ==="
  STEP1_WORKDIR="$PWD" bash "$V1DIR/step1.sh" "$D" >> "$LOG" 2>&1 || say "WARNING: v1 step1.sh exited non-zero"
fi
# Coordinator fix: a fresh/--skip-v1 workdir may have no subs_*.txt yet —
# create them so the baseline reads below are clean, no stderr noise.
touch subs_all.txt subs_live.txt subs_dead.txt
BASE_ALL=$(wc -l < subs_all.txt 2>/dev/null || echo 0)
BASE_LIVE=$(wc -l < subs_live.txt 2>/dev/null || echo 0)
BASE_DEAD=$(wc -l < subs_dead.txt 2>/dev/null || echo 0)
say "V1 BASELINE $D: all=$BASE_ALL live=$BASE_LIVE dead=$BASE_DEAD"
DE="${D//./\\.}"

# ---- 1. crt.name ----
say "=== 1. crt.name ==="
get_v2 crtname.json "https://crt.name/v1/search?apex=$D"
# crt.name returns a plain-text list (one hostname per line) on 200; fall back to JSON parse
if [ -s crtname.json ] && grep -qiE '^[a-z0-9_.-]+\.'"${DE}"'$' crtname.json; then
  grep -oiE '[a-zA-Z0-9_.-]+\.'"${DE}" crtname.json | tr 'A-Z' 'a-z' | sed 's/^\.//; s/^\*\.//' | sort -u > crtname_all.txt
else
  python3 -c "
import json,sys,re,os
de = sys.argv[1]
names=set()
try:
    d=json.load(open('crtname.json'))
    def walk(o):
        if isinstance(o,dict):
            for v in o.values(): walk(v)
        elif isinstance(o,list):
            for v in o: walk(v)
        elif isinstance(o,str):
            names.update(re.findall(r'[a-zA-Z0-9_.-]+\.'+re.escape(de),o))
    walk(d)
except Exception as e:
    print('crt.name parse failed (empty/missing file):',e,file=sys.stderr)
print('\n'.join(sorted(n.lower().lstrip('.') for n in names)))
" "$D" | sort -u > crtname_all.txt
fi
grep -vxF -f subs_all.txt crtname_all.txt 2>/dev/null | sort -u > crtname_new.txt || : > crtname_new.txt
say "crt.name: total=$(wc -l < crtname_all.txt 2>/dev/null || echo 0) new=$(wc -l < crtname_new.txt)"
split_new crtname_new.txt crtname_new_live.txt crtname_new_dead.txt
say "crt.name new: live=$(wc -l < crtname_new_live.txt) dead=$(wc -l < crtname_new_dead.txt)"

# ---- 2. DoH record sweep: TXT + MX + CAA + TLSA + SRV ----
say "=== 2. DoH record sweep ==="
: > doh_records.jsonl
for t in TXT MX CAA TLSA SRV; do
  curl -s --max-time 15 "https://dns.google/resolve?name=$D&type=$t" -o "doh_$t.json" 2>/dev/null
  say "DoH $t -> doh_$t.json ($(stat -c%s "doh_$t.json" 2>/dev/null || echo 0) bytes)"
  sleep 1
done
python3 - "$D" <<'PYEOF' > doh_vendor_map.txt 2>doh_vendor_map.err
import json, sys, re
d = sys.argv[1]
out = {"domain": d, "records": {}}
for t in ("TXT","MX","CAA","TLSA","SRV"):
    try:
        out["records"][t] = json.load(open(f"doh_{t}.json"))
    except Exception as e:
        out["records"][t] = {"error": str(e)}
json.dump(out, open("doh_records.json","w"), indent=1)
# vendor map: human-readable summary of the interesting strings
def answers(t):
    r = out["records"].get(t, {})
    return [a.get("data","") for a in r.get("Answer", [])] if isinstance(r, dict) else []
print(f"DoH record sweep — {d}")
print(f"TXT ({len(answers('TXT'))} records):")
for a in answers("TXT"):
    tag = a
    if "google-site-verification" in a: tag += "  [Google site-verification TOKEN — not a secret]"
    if a.startswith("MS="): tag += "  [Microsoft verification TOKEN — not a secret]"
    if "detectify" in a.lower(): tag += "  [Detectify verification TOKEN — not a secret]"
    if "firebase" in a.lower() or "google" in a.lower(): tag += "  [Google/Firebase]"
    if "v=spf1" in a: tag += "  [SPF — origin IPs/hosts listed]"
    print(f"  {tag}")
print(f"MX ({len(answers('MX'))} records):")
for a in answers("MX"): print(f"  {a}  [mail stack]")
for t in ("CAA","TLSA","SRV"):
    a = answers(t)
    print(f"{t} ({len(a)} records): {'none' if not a else ''}")
    for x in a: print(f"  {x}")
PYEOF
say "DoH sweep done; vendor map in doh_vendor_map.txt ($(wc -l < doh_vendor_map.txt) lines)"
[ -s doh_vendor_map.err ] && { say "doh vendor-map stderr:"; cat doh_vendor_map.err | tee -a "$LOG"; }

# ---- 3. GitHub code search via gh_api.py v2 ----
say "=== 3. GitHub code search (gh_api.py v2) ==="
: > github_codesearch.json
if [ -f "$GH_API" ]; then
  python3 - "$D" "$GH_API" "$W" <<'PYEOF' 2>github_codesearch.err
import json, subprocess, sys, urllib.parse, time, re
domain, gh, work = sys.argv[1], sys.argv[2], sys.argv[3]
queries = [f'"{domain}"', f'"api.{domain}"']
result = {"domain": domain, "queries": {}}
for q in queries:
    enc = urllib.parse.quote(q)
    path = f"/search/code?q={enc}&per_page=10"
    p = subprocess.run(["python3", gh, "GET", path], capture_output=True, text=True, timeout=180)
    raw = p.stdout
    fn = f"github_codesearch_{'api' if q.startswith('\"api.') else 'domain'}.json"
    open(f"{work}/{fn}", "w").write(raw)
    try:
        d = json.loads(raw)
        total = d.get("total_count")
        items = d.get("items", [])
        hits = [{"repository": it["repository"]["full_name"],
                 "path": it["path"],
                 "html_url": it["html_url"]} for it in items]
    except Exception as e:
        total, hits = None, [{"error": str(e), "raw_head": raw[:300]}]
    result["queries"][q] = {"total_count": total, "returned": len(hits), "hits": hits}
    print(f"query {q}: total={total} returned={len(hits)}", file=sys.stderr)
    time.sleep(7)  # code search: 10/min authenticated — stay well under
json.dump(result, open(f"{work}/github_codesearch.json","w"), indent=1)
# extract candidate subdomains from the raw search JSON text
names = set()
for fn in ("github_codesearch_domain.json","github_codesearch_api.json"):
    try:
        txt = open(f"{work}/{fn}").read()
        names.update(m.lower().lstrip('.') for m in re.findall(r'[a-zA-Z0-9_.-]+\.' + re.escape(domain), txt))
    except Exception:
        pass
names.discard(domain)
open(f"{work}/github_new_all.txt","w").write("\n".join(sorted(names)) + ("\n" if names else ""))
PYEOF
  cat github_codesearch.err | tee -a "$LOG" || true
  grep -vxF -f subs_all.txt github_new_all.txt 2>/dev/null | sort -u > github_new.txt || : > github_new.txt
  say "GitHub code search: candidates=$(wc -l < github_new_all.txt 2>/dev/null || echo 0) new=$(wc -l < github_new.txt)"
  split_new github_new.txt github_new_live.txt github_new_dead.txt
  say "GitHub new: live=$(wc -l < github_new_live.txt) dead=$(wc -l < github_new_dead.txt)"
else
  say "BLOCKED: gh_api.py not found at $GH_API — GitHub code search skipped"
  echo "BLOCKED: gh_api.py missing/not executable" > github_codesearch.json
  : > github_new.txt; : > github_new_live.txt; : > github_new_dead.txt
fi

# make_proxy_config <tool> <outpath> — ProjectDiscovery Go binaries IGNORE the
# https_proxy/HTTPS_PROXY env vars. Without an explicit proxy they fail every
# source in ~3 ms with "tls: first record does not look like a TLS handshake"
# (verified live 2026-11-30). Fix: write a temp config (mode 0600) holding the
# CURRENT proxy URL from the environment and pass it with -config.
# The proxy token rotates, so it is read fresh at run time — NEVER hard-code it,
# NEVER pass it on a command line (argv is visible in /proc), NEVER log it.
# Prints the config path, or nothing when no proxy is set (runner: direct net).
# Caller must delete the file after the run.
make_proxy_config() {
  local tool="$1" out="$2" proxy=""
  proxy="${https_proxy:-${HTTPS_PROXY:-}}"
  [ -z "$proxy" ] && return 0
  if [ "$tool" = "subfinder" ]; then
    cp "$HOME/.config/subfinder/config.yaml" "$out" 2>/dev/null || : > "$out"
  else
    : > "$out"
  fi
  python3 -c "
import os,sys
p = os.environ.get('https_proxy') or os.environ.get('HTTPS_PROXY')
open(sys.argv[1],'a').write('\nproxy: \"' + p.replace('\"','\\\\\"') + '\"\n')
os.chmod(sys.argv[1], 0o600)
" "$out"
  echo "$out"
}
# verify_bin <name> <version> <checksums_file> <zip_file> <binary_path> -> 0 ok, 1 fail
# Verifies the PINNED release zip's published SHA-256 before the binary is trusted.
verify_bin() {
  local name="$1" ver="$2" sums="$3" zip="$4" bin="$5"
  if [ ! -x "$bin" ]; then say "$name binary missing at $bin"; return 1; fi
  if [ ! -f "$zip" ]; then say "$name release zip missing ($zip) — cannot verify checksum"; return 1; fi
  if [ ! -f "$sums" ]; then say "$name checksums file missing ($sums)"; return 1; fi
  local want got
  want=$(grep -F "  $(basename "$zip")" "$sums" | awk '{print $1}')
  got=$(sha256sum "$zip" | awk '{print $1}')
  if [ -n "$want" ] && [ "$want" = "$got" ]; then
    say "$name $ver checksum OK: $(basename "$zip") sha256=$got"
    return 0
  fi
  say "$name $ver CHECKSUM FAILED (want=${want:-?} got=$got)"
  return 1
}

# ---- 4. subfinder v2.17.0 (pinned) ----
say "=== 4. subfinder v2.17.0 ==="
SF_BIN="$V2DIR/subfinder"; SF_SUMS="$V2DIR/subfinder_2.17.0_checksums.txt"
if verify_bin subfinder v2.17.0 "$SF_SUMS" "$V2DIR/subfinder_2.17.0_linux_amd64.zip" "$SF_BIN"; then
  # Proxy freshness probe: the egress-proxy token rotates (stale token -> 407,
  # sources fail silently with 0 results). 200 here means the token is live.
  PROBE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://crt.name/v1/search?apex=$D" 2>/dev/null || echo 000)
  if [ "$PROBE" = "200" ]; then say "proxy probe before Go tools: HTTP 200 (egress-proxy token live)"; elif [ "$PROBE" = "407" ]; then say "proxy probe before Go tools: HTTP 407 — STALE shell token, re-run the driver in a fresh shell"; else say "proxy probe before Go tools: HTTP $PROBE (transient upstream error, not a token problem — tools run anyway)"; fi
  : > subfinder_raw.txt
  for attempt in 1 2; do
    SF_CFG=$(make_proxy_config subfinder "$W/.subfinder_proxy.yaml")
    if [ -n "$SF_CFG" ]; then say "subfinder: using explicit proxy config (VM egress proxy; value not logged)"; SF_CFG_ARG="-config $SF_CFG"; else SF_CFG_ARG=""; say "subfinder: no proxy in env, direct network"; fi
    # shellcheck disable=SC2086
    timeout 300 "$SF_BIN" -d "$D" -s crtname,subdomaincenter -silent -nc -duc $SF_CFG_ARG -o "subfinder_raw_attempt$attempt.txt" > "subfinder_attempt$attempt.log" 2>&1
    SF_RC=$?
    [ -n "$SF_CFG" ] && rm -f "$SF_CFG"
    say "subfinder attempt $attempt exit=$SF_RC raw=$(wc -l < "subfinder_raw_attempt$attempt.txt" 2>/dev/null || echo 0)"
    if [ -s "subfinder_raw_attempt$attempt.txt" ]; then
      cp "subfinder_raw_attempt$attempt.txt" subfinder_raw.txt; cp "subfinder_attempt$attempt.log" subfinder.log; break
    fi
    if [ "$attempt" = "1" ]; then say "subfinder attempt 1 empty — retrying once after 10s (sources flap through the VM proxy)"; sleep 10; fi
  done
  say "subfinder raw=$(wc -l < subfinder_raw.txt 2>/dev/null || echo 0) (log: subfinder.log)"
  if [ ! -s subfinder_raw.txt ]; then
    if grep -qiE 'tls:|proxy|deadline exceeded|connection refused|no such host' subfinder.log 2>/dev/null; then
      say "subfinder produced 0 results after 2 attempts AND its log shows a transport error — VM network path failed, see subfinder.log (runner re-test required)"
      grep -iE 'tls:|proxy|deadline|refused|no such host' subfinder.log | head -5 | tee -a "$LOG" || true
    else
      say "subfinder produced 0 results after 2 attempts with a clean log — genuinely empty for -s crtname,subdomaincenter on $D"
    fi
  fi
  grep -oiE '[a-zA-Z0-9_.-]+\.'"${DE}" subfinder_raw.txt 2>/dev/null | tr 'A-Z' 'a-z' | sed 's/^\.//; s/^\*\.//' | sort -u > subfinder_all.txt || : > subfinder_all.txt
  grep -vxF -f subs_all.txt subfinder_all.txt 2>/dev/null | sort -u > subfinder_new.txt || : > subfinder_new.txt
else
  say "BLOCKED/RUNNER-ONLY: subfinder binary missing or checksum failed — runner commands in subfinder_runner.txt"
  cat > subfinder_runner.txt <<'RUNEOF'
# RUNNER-ONLY fallback — subfinder v2.17.0 (pinned, checksum-verified)
# Run on the GitHub Actions runner (ubuntu-latest); NOT on the VM if the binary above failed.
curl -sL -o subfinder_2.17.0_linux_amd64.zip https://github.com/projectdiscovery/subfinder/releases/download/v2.17.0/subfinder_2.17.0_linux_amd64.zip
curl -sL -o subfinder_2.17.0_checksums.txt https://github.com/projectdiscovery/subfinder/releases/download/v2.17.0/subfinder_2.17.0_checksums.txt
sha256sum -c subfinder_2.17.0_checksums.txt --ignore-missing   # MUST print OK for linux_amd64 before running
unzip -o -q subfinder_2.17.0_linux_amd64.zip subfinder
# expected sha256 (linux_amd64): a39c3e5c7a26ef3c430915c4d6cbf7716a00f26769a75e9405aba796142eba37
./subfinder -d <DOMAIN> -s crtname,subdomaincenter -silent -nc -duc -o subfinder_raw.txt
RUNEOF
  sed -i "s/<DOMAIN>/$D/" subfinder_runner.txt
  : > subfinder_new.txt; : > subfinder_all.txt
fi
say "subfinder: total=$(wc -l < subfinder_all.txt 2>/dev/null || echo 0) new=$(wc -l < subfinder_new.txt)"
split_new subfinder_new.txt subfinder_new_live.txt subfinder_new_dead.txt
say "subfinder new: live=$(wc -l < subfinder_new_live.txt) dead=$(wc -l < subfinder_new_dead.txt)"

# ---- 5. urlfinder v0.0.3 (pinned) ----
say "=== 5. urlfinder v0.0.3 ==="
UF_BIN="$V2DIR/urlfinder"; UF_SUMS="$V2DIR/urlfinder_0.0.3_checksums.txt"
if verify_bin urlfinder v0.0.3 "$UF_SUMS" "$V2DIR/urlfinder_0.0.3_linux_amd64.zip" "$UF_BIN"; then
  # Keyless sources only: alienvault, commoncrawl, waybackarchive.
  # NOTE: Wayback CDX is 000 from the VM (known, runner-only); Common Crawl half verified 200 from VM.
  # FLAKE FIX (2026-12-01, senior fix): urlfinder raw counts flap wildly across
  # identical runs (60 vs 44,563 on TBS) because OTX/Common Crawl flap through
  # the VM proxy. First-non-empty-wins LOSES data. Run both attempts and take
  # the UNION — a missed URL is lost data, an extra URL is filtered downstream
  # by the new-name diff anyway. Per-attempt counts are logged for audit.
  : > urlfinder_raw.txt
  for attempt in 1 2; do
    UF_CFG=$(make_proxy_config urlfinder "$W/.urlfinder_proxy.yaml")
    if [ -n "$UF_CFG" ]; then say "urlfinder: using explicit proxy config (VM egress proxy; value not logged)"; UF_CFG_ARG="-config $UF_CFG"; else UF_CFG_ARG=""; say "urlfinder: no proxy in env, direct network"; fi
    # shellcheck disable=SC2086
    timeout 600 "$UF_BIN" -d "$D" -s alienvault,commoncrawl,waybackarchive -silent -nc -duc $UF_CFG_ARG -o "urlfinder_raw_attempt$attempt.txt" > "urlfinder_attempt$attempt.log" 2>&1
    UF_RC=$?
    [ -n "$UF_CFG" ] && rm -f "$UF_CFG"
    say "urlfinder attempt $attempt exit=$UF_RC raw URLs=$(wc -l < "urlfinder_raw_attempt$attempt.txt" 2>/dev/null || echo 0)"
    if [ "$attempt" = "1" ] && [ ! -s "urlfinder_raw_attempt$attempt.txt" ]; then say "urlfinder attempt 1 empty — retrying once after 10s (OTX/Common Crawl flap through the VM proxy)"; sleep 10; fi
  done
  N1=$(wc -l < urlfinder_raw_attempt1.txt 2>/dev/null | tr -d ' '); N1=${N1:-0}
  N2=$(wc -l < urlfinder_raw_attempt2.txt 2>/dev/null | tr -d ' '); N2=${N2:-0}
  cat urlfinder_raw_attempt1.txt urlfinder_raw_attempt2.txt 2>/dev/null | sort -u > urlfinder_raw.txt
  if [ "$N1" -ge "$N2" ]; then cp urlfinder_attempt1.log urlfinder.log 2>/dev/null || true; else cp urlfinder_attempt2.log urlfinder.log 2>/dev/null || true; fi
  say "urlfinder union: attempt1=$N1 attempt2=$N2 union=$(wc -l < urlfinder_raw.txt 2>/dev/null | tr -d ' ') (log: urlfinder.log, from the bigger attempt)"
  say "urlfinder raw URLs=$(wc -l < urlfinder_raw.txt 2>/dev/null || echo 0) (log: urlfinder.log)"
  if [ ! -s urlfinder_raw.txt ]; then
    if grep -qiE 'tls:|proxy|deadline exceeded|connection refused|no such host' urlfinder.log 2>/dev/null; then
      say "urlfinder produced 0 URLs after 2 attempts AND its log shows a transport error — VM network path failed, see urlfinder.log (runner re-test required)"
      grep -iE 'tls:|proxy|deadline|refused|no such host' urlfinder.log | head -5 | tee -a "$LOG" || true
    else
      say "urlfinder produced 0 URLs after 2 attempts with a clean log — genuinely empty for -s alienvault,commoncrawl,waybackarchive on $D"
    fi
  fi
  grep -oiE '[a-zA-Z0-9_.-]+\.'"${DE}" urlfinder_raw.txt 2>/dev/null | tr 'A-Z' 'a-z' | sed 's/^\.//; s/^\*\.//' | sort -u > urlfinder_all.txt || : > urlfinder_all.txt
  grep -vxF -f subs_all.txt urlfinder_all.txt 2>/dev/null | sort -u > urlfinder_new.txt || : > urlfinder_new.txt
else
  say "BLOCKED/RUNNER-ONLY: urlfinder binary missing or checksum failed — runner commands in urlfinder_runner.txt"
  cat > urlfinder_runner.txt <<'RUNEOF'
# RUNNER-ONLY fallback — urlfinder v0.0.3 (pinned, checksum-verified)
# Run on the GitHub Actions runner (ubuntu-latest); NOT on the VM if the binary above failed.
curl -sL -o urlfinder_0.0.3_linux_amd64.zip https://github.com/projectdiscovery/urlfinder/releases/download/v0.0.3/urlfinder_0.0.3_linux_amd64.zip
curl -sL -o urlfinder_0.0.3_checksums.txt https://github.com/projectdiscovery/urlfinder/releases/download/v0.0.3/urlfinder_0.0.3_checksums.txt
sha256sum -c urlfinder_0.0.3_checksums.txt --ignore-missing   # MUST print OK for linux_amd64 before running
unzip -o -q urlfinder_0.0.3_linux_amd64.zip urlfinder
# expected sha256 (linux_amd64): 655ea7378a0555149831dcc4c3f6aef34f3ce27eda0ce2f2721e2ca5526015d4
./urlfinder -d <DOMAIN> -s alienvault,commoncrawl,waybackarchive -silent -nc -duc -o urlfinder_raw.txt
RUNEOF
  sed -i "s/<DOMAIN>/$D/" urlfinder_runner.txt
  : > urlfinder_new.txt; : > urlfinder_all.txt
fi
say "urlfinder: total=$(wc -l < urlfinder_all.txt 2>/dev/null || echo 0) new=$(wc -l < urlfinder_new.txt)"
split_new urlfinder_new.txt urlfinder_new_live.txt urlfinder_new_dead.txt
say "urlfinder new: live=$(wc -l < urlfinder_new_live.txt) dead=$(wc -l < urlfinder_new_dead.txt)"

# ---- Merge ALL new names into subs_all / subs_live / subs_dead ----
say "=== Merge ==="
# Coordinator fix: a fresh/--skip-v1 workdir may have no subs_*.txt yet
# (baseline 0) — create them so the merge below reads clean, no stderr noise.
touch subs_all.txt subs_live.txt subs_dead.txt
cat crtname_new.txt github_new.txt subfinder_new.txt urlfinder_new.txt 2>/dev/null | sort -u > v2_new_names.txt
cat crtname_new_live.txt github_new_live.txt subfinder_new_live.txt urlfinder_new_live.txt 2>/dev/null | sort -u > v2_new_live.txt
cat crtname_new_dead.txt github_new_dead.txt subfinder_new_dead.txt urlfinder_new_dead.txt 2>/dev/null | sort -u > v2_new_dead.txt
cat subs_all.txt v2_new_names.txt | sort -u > subs_all.txt.new && mv subs_all.txt.new subs_all.txt
cat subs_live.txt v2_new_live.txt | sort -u > subs_live.txt.new && mv subs_live.txt.new subs_live.txt
cat subs_dead.txt v2_new_dead.txt | sort -u > subs_dead.txt.new && mv subs_dead.txt.new subs_dead.txt
NEW_ALL=$(wc -l < v2_new_names.txt); NEW_LIVE=$(wc -l < v2_new_live.txt); NEW_DEAD=$(wc -l < v2_new_dead.txt)
FIN_ALL=$(wc -l < subs_all.txt); FIN_LIVE=$(wc -l < subs_live.txt); FIN_DEAD=$(wc -l < subs_dead.txt)
{
  echo "Step 1 v2 summary — $D ($(date -u +%FT%TZ))"
  echo "v1 baseline: all=$BASE_ALL live=$BASE_LIVE dead=$BASE_DEAD"
  echo "v2 new names: $NEW_ALL (live=$NEW_LIVE dead=$NEW_DEAD)"
  echo "  crt.name:       new=$(wc -l < crtname_new.txt) live=$(wc -l < crtname_new_live.txt) dead=$(wc -l < crtname_new_dead.txt)"
  echo "  GitHub search:  new=$(wc -l < github_new.txt) live=$(wc -l < github_new_live.txt) dead=$(wc -l < github_new_dead.txt)"
  echo "  subfinder:      new=$(wc -l < subfinder_new.txt) live=$(wc -l < subfinder_new_live.txt) dead=$(wc -l < subfinder_new_dead.txt)"
  echo "  urlfinder:      new=$(wc -l < urlfinder_new.txt) live=$(wc -l < urlfinder_new_live.txt) dead=$(wc -l < urlfinder_new_dead.txt)"
  echo "FINAL: all=$FIN_ALL live=$FIN_LIVE dead=$FIN_DEAD"
} | tee step1_v2_summary.txt | tee -a "$LOG"
say "DONE $D"
