#!/bin/bash
# secret_voters.sh — Step 2 v2: 3-engine secret vote over the saved JS dirs.
# Engines: jsluice `secrets` (v1, kept) + Betterleaks v1.10.1 + Trivy
# v0.69.3 `fs --scanners secret`. "0 secrets" becomes a triple-confirmed
# verdict instead of one engine's opinion.
#
# SUPPLY-CHAIN GUARD (Trivy hijack CVE-2026-28353, CVSS 10.0): both
# binaries are pinned by version AND SHA-256-verified before every run.
# Install only from official GitHub releases, never mirrors/OpenVSX.
#   Betterleaks 1.10.1: github.com/betterleaks/betterleaks/releases/download/
#     v1.10.1/betterleaks_1.10.1_linux_x64.tar.gz
#     sha256 c174b42d7aa60caf58c0c3e555c0e4bed01fe6b0d99a412bce777b5af4ce913e
#     (checksums file shipped here: betterleaks_1.10.1_checksums.txt)
#   Trivy 0.69.3: github.com/aquasecurity/trivy/releases/download/v0.69.3/
#     trivy_0.69.3_Linux-64bit.tar.gz
#     sha256 1816b632dfe529869c740c0913e36bd1629cb7688bd5634f4a858c1d57c88b75
#     (checksums file shipped here: trivy_0.69.3_checksums.txt)
# A failed checksum = that engine BLOCKED (never run), the others continue.
#
# Betterleaks `generic-password` FALSE POSITIVE filter: the rule fires on UI
# strings such as "Please enter password" (prothomalo js_18.js:2). Those
# matches are dropped before reporting; the raw JSON is kept for audit.
#
# Outputs (into the domain dir):
#   betterleaks.json / betterleaks_filtered.json / trivy.json
#   jsluice_secrets.txt / secret_votes.md / secret_voters.log
#
# Usage: bash secret_voters.sh <domain-dir> [bundle-list-file]
#   bundle-list-file (optional): js filenames, one per line — scan ONLY
#   those (the changed set). Without it, the whole js/ dir is scanned.
#   On a warm run (0 changed) the voters scan nothing and the vote table
#   says so explicitly, pointing at the previous full-scan verdict.
# Env: PIPELINE (default ~/workspace/documents/best-way-pipeline),
#      ALT_TESTS (round-4 evidence dir with pre-downloaded tarballs),
#      BIN_CACHE (default $PIPELINE/tools/v2-bin).
set -u
PIPELINE="${PIPELINE:-$HOME/workspace/documents/best-way-pipeline}"
STEP2_DIR="$(cd "$(dirname "$0")" && pwd)"
ALT_TESTS="${ALT_TESTS:-$HOME/workspace/documents/better-tools-hunt/round4/alt_tests}"
BIN_CACHE="${BIN_CACHE:-$PIPELINE/tools/v2-bin}"
D="${1:-}"
BUNDLES_FILE="${2:-}"
[ -n "$D" ] && [ -d "$D/js" ] || { echo "secret_voters.sh: need <domain-dir> with js/ (got '$D')" >&2; exit 2; }
D="$(cd "$D" && pwd)"
LOG="$D/secret_voters.log"
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }

# ---- scan set: changed bundles only when a list is given ----
SCAN_DIR="$D/js"
TOTAL_BUNDLES=$(ls "$D"/js/js_*.js 2>/dev/null | wc -l)
if [ -n "$BUNDLES_FILE" ] && [ -f "$BUNDLES_FILE" ]; then
  SCAN_DIR="$(mktemp -d "$D/.secret_scan_XXXXXX")"
  SCANNED=0
  while read -r b; do
    [ -z "$b" ] && continue
    [ -f "$D/js/$b" ] && cp "$D/js/$b" "$SCAN_DIR/" && SCANNED=$((SCANNED+1))
  done < "$BUNDLES_FILE"
  say "secret voters: scanning $SCANNED changed bundles ($((TOTAL_BUNDLES-SCANNED)) unchanged, verdict carried from previous run)"
else
  SCANNED="$TOTAL_BUNDLES"
  say "secret voters: scanning all $TOTAL_BUNDLES bundles"
fi

sha_of() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }

# ensure_tool <name> <tarball-name> <expected-sha> <release-url> <alt-tarball-path>
# Prints ONLY the extracted binary path on stdout (progress goes to
# stderr + log, so $(ensure_tool ...) captures just the path). Empty on failure.
ensure_tool() {
  local name="$1" tar="$2" want="$3" url="$4" alt="$5"
  local dir="$BIN_CACHE/$name" bin=""
  elog() { echo "$*" >>"$LOG"; echo "$*" >&2; }
  mkdir -p "$BIN_CACHE"
  # 1) cached tarball
  if [ -f "$BIN_CACHE/$tar" ] && [ "$(sha_of "$BIN_CACHE/$tar")" = "$want" ]; then
    elog "$name: cached tarball checksum OK"
  elif [ -n "$alt" ] && [ -f "$alt" ] && [ "$(sha_of "$alt")" = "$want" ]; then
    elog "$name: round-4 tarball checksum OK ($alt)"
    cp "$alt" "$BIN_CACHE/$tar"
  else
    elog "$name: downloading $url ..."
    if curl -sL --max-time 120 -o "$BIN_CACHE/$tar" "$url" 2>/dev/null \
       && [ "$(sha_of "$BIN_CACHE/$tar")" = "$want" ]; then
      elog "$name: download checksum OK"
    else
      elog "BLOCKED: $name checksum FAILED (want $want) — engine skipped, binary never run"
      rm -f "$BIN_CACHE/$tar"
      echo ""
      return 0
    fi
  fi
  # Extract fresh from the verified tarball (the extracted binary itself
  # has no published hash; the tarball hash is the verification).
  # --no-same-owner: release tarballs carry the releaser's uid/gid, which
  # a non-root runner cannot chown to (tar would fail otherwise).
  rm -rf "$dir"; mkdir -p "$dir"
  tar --no-same-owner -xzf "$BIN_CACHE/$tar" -C "$dir" 2>>"$LOG" || { elog "BLOCKED: $name extract failed"; echo ""; return 0; }
  bin="$(find "$dir" -maxdepth 1 -type f -name "$name" | head -1)"
  [ -n "$bin" ] && chmod +x "$bin"
  echo "$bin"
}

BL_SHA="$(awk '/betterleaks_1.10.1_linux_x64.tar.gz/ {print $1}' "$STEP2_DIR/betterleaks_1.10.1_checksums.txt")"
TR_SHA="$(awk '/trivy_0.69.3_Linux-64bit.tar.gz/ {print $1}' "$STEP2_DIR/trivy_0.69.3_checksums.txt")"
BL_URL="https://github.com/betterleaks/betterleaks/releases/download/v1.10.1/betterleaks_1.10.1_linux_x64.tar.gz"
TR_URL="https://github.com/aquasecurity/trivy/releases/download/v0.69.3/trivy_0.69.3_Linux-64bit.tar.gz"

# ---- Engine 1: jsluice secrets (v1, kept) ----
JSLUICE_N="n/a"; JSLUICE_NOTE=""
JSLUCE_BIN="$(command -v jsluice || echo "$PIPELINE/tools/bin/jsluice")"
: > "$D/jsluice_secrets.txt"
if [ -x "$JSLUCE_BIN" ]; then
  for f in "$SCAN_DIR"/js_*.js; do
    [ -f "$f" ] || continue
    { echo "### $(basename "$f")"; "$JSLUCE_BIN" secrets "$f" 2>/dev/null || true; } >> "$D/jsluice_secrets.txt"
  done
  JSLUICE_N=$(grep -vc -e '^###' -e '^$' "$D/jsluice_secrets.txt" 2>/dev/null || true)
  JSLUICE_NOTE="raw lines in jsluice_secrets.txt"
else
  JSLUICE_NOTE="jsluice not installed — engine skipped"
  say "jsluice: not installed, skipped"
fi

# ---- Engine 2: Betterleaks ----
BL_N="n/a"; BL_RAW="n/a"; BL_NOTE=""
BL_BIN="$(ensure_tool betterleaks betterleaks_1.10.1_linux_x64.tar.gz "$BL_SHA" "$BL_URL" "$ALT_TESTS/betterleaks.tgz")"
if [ -n "$BL_BIN" ] && [ -x "$BL_BIN" ]; then
  "$BL_BIN" dir -f json -r "$D/betterleaks.json" "$SCAN_DIR" >>"$LOG" 2>&1 || true
  if [ -f "$D/betterleaks.json" ]; then
    BL_RAW=$(python3 -c "import json;print(len(json.load(open('$D/betterleaks.json'))))" 2>/dev/null || echo "?")
    # FP filter: drop generic-password matches whose secret is a UI label.
    python3 - "$D/betterleaks.json" "$D/betterleaks_filtered.json" <<'PYEOF' >>"$LOG" 2>&1
import json, sys
raw = json.load(open(sys.argv[1]))
UI_LABELS = {
    "please enter password", "enter password", "enter your password",
    "password is required", "please enter your password",
    "please enter a password", "enter a password", "type your password",
}
kept, dropped = [], []
for f in raw:
    secret = str(f.get("Secret", "")).strip().lower()
    if f.get("RuleID") == "generic-password" and secret in UI_LABELS:
        dropped.append(f)
    else:
        kept.append(f)
json.dump(kept, open(sys.argv[2], "w"), indent=1)
print(f"betterleaks filter: raw={len(raw)} dropped_ui_labels={len(dropped)} kept={len(kept)}")
PYEOF
    BL_N=$(python3 -c "import json;print(len(json.load(open('$D/betterleaks_filtered.json'))))" 2>/dev/null || echo "?")
    BL_NOTE="raw $BL_RAW in betterleaks.json, filtered in betterleaks_filtered.json"
  else
    BL_NOTE="betterleaks produced no report file — engine failed"
    say "betterleaks: no report file produced"
  fi
else
  BL_NOTE="BLOCKED (checksum/download) — engine skipped"
fi

# ---- Engine 3: Trivy secret scan ----
TR_N="n/a"; TR_NOTE=""
TR_BIN="$(ensure_tool trivy trivy_0.69.3_Linux-64bit.tar.gz "$TR_SHA" "$TR_URL" "$ALT_TESTS/trivy.tgz")"
if [ -n "$TR_BIN" ] && [ -x "$TR_BIN" ]; then
  "$TR_BIN" fs --scanners secret --format json -o "$D/trivy.json" --quiet "$SCAN_DIR" >>"$LOG" 2>&1 || true
  if [ -f "$D/trivy.json" ]; then
    TR_N=$(python3 -c "
import json
d = json.load(open('$D/trivy.json'))
n = 0
for r in (d.get('Results') or []):
    n += len(r.get('Secrets') or [])
print(n)" 2>/dev/null || echo "?")
    TR_NOTE="raw JSON in trivy.json"
  else
    TR_NOTE="trivy produced no report file — engine failed"
    say "trivy: no report file produced"
  fi
else
  TR_NOTE="BLOCKED (checksum/download) — engine skipped"
fi

# ---- Vote table ----
{
  echo "# Secret votes — $(basename "$D") ($(date -u +%FT%TZ))"
  echo
  echo "Three engines over $SCANNED of $TOTAL_BUNDLES saved JS bundles. A finding counts only"
  echo "after the Betterleaks UI-label filter (see below)."
  if [ "$SCANNED" -lt "$TOTAL_BUNDLES" ]; then
    echo "($((TOTAL_BUNDLES-SCANNED)) unchanged bundles were not re-scanned; their"
    echo "verdict carries over from the previous full run — see that run's"
    echo "secret_votes.md. A finding in ANY run must be investigated.)"
  fi
  echo
  echo "| Engine | Version | Findings (after filter) | Raw | Notes |"
  echo "|---|---|---|---|---|"
  echo "| jsluice secrets | v1 (kept) | $JSLUICE_N | $JSLUICE_N | $JSLUICE_NOTE |"
  echo "| Betterleaks | 1.10.1 | $BL_N | $BL_RAW | $BL_NOTE |"
  echo "| Trivy secret scan | 0.69.3 | $TR_N | $TR_N | $TR_NOTE |"
  echo
  echo "## Betterleaks UI-label filter"
  echo
  echo "Rule \`generic-password\` false-positives on UI strings (e.g. \"Please"
  echo "enter password\" in prothomalo.com js_18.js:2). Matches whose secret is"
  echo "exactly such a UI label are dropped from the filtered count; the raw"
  echo "JSON is kept in \`betterleaks.json\` for audit."
  echo
  echo "## Verdict"
  echo
  if [ "$BL_N" = "0" ] && [ "$TR_N" = "0" ] && [ "$JSLUICE_N" = "0" ]; then
    if [ "$SCANNED" -eq "$TOTAL_BUNDLES" ]; then
      echo "0 secrets — triple-confirmed (all three engines agree, full corpus)."
    else
      echo "0 secrets in the $SCANNED changed bundles — triple-confirmed for the"
      echo "changed set; $((TOTAL_BUNDLES-SCANNED)) unchanged bundles carry their"
      echo "previous full-run verdict."
    fi
  else
    echo "Non-zero or incomplete vote — see the table above; investigate the"
    echo "filtered findings before claiming any secret."
  fi
} > "$D/secret_votes.md"
# Clean up the temp scan dir (only when one was created).
if [ "$SCAN_DIR" != "$D/js" ]; then rm -rf "$SCAN_DIR"; fi
say "SECRET VOTES: jsluice=$JSLUICE_N betterleaks=$BL_N (raw $BL_RAW) trivy=$TR_N scanned=$SCANNED/$TOTAL_BUNDLES — see $D/secret_votes.md"
