#!/bin/bash
# jshound_run.sh — Step 2 v2: jshound as the primary JS endpoint engine.
# jshound (AmbitSecurity/jshound, MIT, NOT on PyPI) parses saved JS bundles
# offline and emits method+URL+body+headers+GraphQL + openapi.json.
# jsluice stays as the fast cross-check (run by step2_v2.sh, never removed).
#
# Install (once): python3 -m venv + pip install git+https://github.com/
#   AmbitSecurity/jshound@<pinned commit below>. No signup, no card, free.
# Pinned commit (verified 2026-11-30, jshound 0.1.0):
#   f34f9c5dcfa0f30816a66881ea9a8d8573c24f05
#
# Modes:
#   default      single jshound run over the whole js/ dir (the mode proven
#                in round4: 15 endpoints + openapi.json on prothomalo.com),
#                guarded by an overall timeout (default 900 s).
#   --per-bundle run jshound once per bundle and merge endpoints/requests/
#                urls/openapi paths. THE layered-driver mode: outputs live
#                in jshound/per_bundle/<bundle>/ so unchanged bundles are
#                REUSED across runs (only changed bundles re-run). Each
#                invocation is under a hard timeout (default 600 s) and
#                runs in parallel via xargs -P (2 on the VM, 4 on the
#                GitHub runner). Parallelism here is LOCAL CPU work on
#                already-downloaded files only — no network involved.
#   --bundles <file>  only these js filenames (one per line), e.g. the
#                changed set from the hash-skip. Without it, per-bundle
#                mode runs every js_*.js bundle.
#   --parallel N  xargs parallelism for --per-bundle (default: 2 on the VM,
#                4 when GITHUB_ACTIONS=true — the VM has only 1.5 effective
#                cores, so -P 8 thrashes and is no faster than sequential).
#   --fast       cap the bundle set at 15 (first 15 js_*.js, numeric order).
#                Smoke tests only.
#
# Outputs (into the domain dir):
#   jshound/endpoints.txt  jshound/requests.jsonl  jshound/urls.txt
#   jshound/openapi.json   jshound/per_bundle/<bundle>/*  jshound_run.log
# Exit 0 with empty outputs when the js/ dir holds no bundles (e.g.
# bd-pratidin.com) — that is a result, not a failure.
#
# Usage: bash jshound_run.sh <domain-dir> [--fast] [--per-bundle]
#        [--bundles <file>] [--parallel N] [--timeout 900] [--bundle-timeout 600]
# Env: JSHOUND_VENV (default $PIPELINE/tools/jshound-venv),
#      JSHOUND_BIN (explicit jshound binary — skips install),
#      PIPELINE (default ~/workspace/documents/best-way-pipeline).
set -u
PIPELINE="${PIPELINE:-$HOME/workspace/documents/best-way-pipeline}"
STEP2_DIR="$(cd "$(dirname "$0")" && pwd)"
JSHOUND_COMMIT="f34f9c5dcfa0f30816a66881ea9a8d8573c24f05"
JSHOUND_VENV="${JSHOUND_VENV:-$PIPELINE/tools/jshound-venv}"
JSHOUND_BIN="${JSHOUND_BIN:-}"

D="${1:-}"; shift || true
FAST=0; PER_BUNDLE=0; TIMEOUT=900; BUNDLE_TIMEOUT=600; BUNDLES_FILE=""; PARALLEL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --fast) FAST=1 ;;
    --per-bundle) PER_BUNDLE=1 ;;
    --timeout) TIMEOUT="$2"; shift ;;
    --bundle-timeout) BUNDLE_TIMEOUT="$2"; shift ;;
    --bundles) BUNDLES_FILE="$2"; shift ;;
    --parallel) PARALLEL="$2"; shift ;;
    *) echo "jshound_run.sh: unknown arg $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$D" ] && [ -d "$D/js" ] || { echo "jshound_run.sh: need <domain-dir> with js/ (got '$D')" >&2; exit 2; }
D="$(cd "$D" && pwd)"
LOG="$D/jshound_run.log"
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }
# Parallelism: 2 on the VM, 4 max on the GitHub runner. The VM's effective
# CPU quota is 1.5 cores — -P 8 thrashes and gets SLOWER, not faster
# (measured: -P 8 wall 360 s ≈ sequential whole-dir 354 s). Hash-skip is
# the primary speedup; parallelism is secondary.
if [ -z "$PARALLEL" ]; then
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then PARALLEL=4; else PARALLEL=2; fi
fi

# ---- install / locate jshound ----
if [ -n "$JSHOUND_BIN" ] && [ -x "$JSHOUND_BIN" ]; then
  JH="$JSHOUND_BIN"
elif [ -x "$JSHOUND_VENV/bin/jshound" ]; then
  JH="$JSHOUND_VENV/bin/jshound"
elif [ -x "$HOME/workspace/documents/better-tools-hunt/round4/alt_tests/jshound_env/bin/jshound" ]; then
  # Round-4 test venv (same pinned commit). Reused on the VM only; the
  # runner path below is the reproducible install.
  JH="$HOME/workspace/documents/better-tools-hunt/round4/alt_tests/jshound_env/bin/jshound"
  say "jshound: reusing round-4 venv $JH"
else
  say "jshound: installing into $JSHOUND_VENV (commit $JSHOUND_COMMIT)..."
  python3 -m venv "$JSHOUND_VENV" >>"$LOG" 2>&1 || { say "BLOCKED: venv create failed"; exit 1; }
  "$JSHOUND_VENV/bin/pip" install -q "git+https://github.com/AmbitSecurity/jshound@${JSHOUND_COMMIT}" >>"$LOG" 2>&1 \
    || { say "BLOCKED: pip install git+https://github.com/AmbitSecurity/jshound failed"; exit 1; }
  JH="$JSHOUND_VENV/bin/jshound"
fi
"$JH" --version >>"$LOG" 2>&1 || { say "BLOCKED: jshound binary does not run"; exit 1; }
say "jshound: $($JH --version 2>&1 | head -1)"

# ---- bundle set ----
# The list to run: --bundles file wins; else every js_*.js; --fast caps at 15.
ALL_BUNDLES="$(ls "$D/js"/js_*.js 2>/dev/null | xargs -n1 basename 2>/dev/null | sort)"
if [ -n "$BUNDLES_FILE" ] && [ -f "$BUNDLES_FILE" ]; then
  RUN_LIST="$(grep -v '^#' "$BUNDLES_FILE" 2>/dev/null | grep -v '^$' | sort -u)"
  say "jshound: bundle list $BUNDLES_FILE ($(echo "$RUN_LIST" | grep -c . || true) entries)"
elif [ "$FAST" = 1 ]; then
  RUN_LIST="$(echo "$ALL_BUNDLES" | head -15)"
  say "jshound: --fast, capped at 15 bundles"
else
  RUN_LIST="$ALL_BUNDLES"
fi
NB=$(echo "$RUN_LIST" | grep -c . || true)
[ -z "$RUN_LIST" ] && NB=0
OUT="$D/jshound"
mkdir -p "$OUT"

if [ "$NB" -eq 0 ]; then
  # Legitimate empty result (e.g. bd-pratidin.com ships 0 JS bundles, or a
  # warm run with 0 changed bundles): keep any existing outputs (they are
  # the reused results for unchanged bundles) and exit 0.
  say "jshound: 0 bundles to run — nothing new to analyse (empty result)"
  if [ ! -f "$OUT/openapi.json" ]; then
    : > "$OUT/endpoints.txt"; : > "$OUT/requests.jsonl"; : > "$OUT/urls.txt"
    printf '%s\n' '{"openapi":"3.1.0","info":{"title":"'"$(basename "$D")"'","version":"0.0.0"},"paths":{}}' > "$OUT/openapi.json"
  fi
  say "JSHOUND: bundles=0 endpoints_lines=$(grep -c . "$OUT/endpoints.txt" 2>/dev/null || true) openapi_paths=$(python3 -c "import json;print(len(json.load(open('$OUT/openapi.json')).get('paths',{})))" 2>/dev/null || echo "?") runtime=0s out=$OUT (reused)"
  exit 0
fi
say "jshound: $NB bundles to run"

START=$(date +%s)

if [ "$PER_BUNDLE" = 1 ]; then
  # Per-bundle runs, parallel, each under a hard timeout.
  # NOTE: jshound refuses a bare file target ("reads a site, or a folder
  # of files") — so each bundle is run inside its own one-file directory.
  # Existing per_bundle/ outputs for UNCHANGED bundles are PRESERVED
  # (that is the whole point of the hash-skip); only the listed bundles'
  # dirs are cleared so stale results cannot survive a re-run.
  WORK="$D/jshound_work"
  rm -rf "$WORK"; mkdir -p "$WORK/per_bundle_dirs" "$OUT/per_bundle"
  for b in $RUN_LIST; do
    [ -f "$D/js/$b" ] || { say "  SKIP $b: file missing"; continue; }
    bn="${b%.js}"
    rm -rf "$OUT/per_bundle/$bn"
    bdir="$WORK/per_bundle_dirs/$bn"; mkdir -p "$bdir"; cp "$D/js/$b" "$bdir/"
  done
  say "jshound: per-bundle parallel xargs -P $PARALLEL, timeout ${BUNDLE_TIMEOUT}s each"
  # Worker: jshound_one.sh <jshound-bin> <bundle-dir> <out-dir> <timeout> <log>
  echo "$RUN_LIST" | grep -v '^$' | sed 's/\.js$//' | \
    xargs -P "$PARALLEL" -I{} bash "$STEP2_DIR/jshound_one.sh" "$JH" "$WORK/per_bundle_dirs/{}" "$OUT/per_bundle/{}" "$BUNDLE_TIMEOUT" "$LOG" || true
  # Merge ALL per_bundle/*/ outputs (this run's + reused unchanged ones).
  : > "$OUT/endpoints.txt"; : > "$OUT/requests.jsonl"; : > "$OUT/urls.txt"
  for pb in "$OUT"/per_bundle/*/; do
    [ -d "$pb" ] || continue
    [ -f "$pb/endpoints.txt" ] && cat "$pb/endpoints.txt" >> "$OUT/endpoints.txt"
    [ -f "$pb/requests.jsonl" ] && cat "$pb/requests.jsonl" >> "$OUT/requests.jsonl"
    [ -f "$pb/urls.txt" ] && cat "$pb/urls.txt" >> "$OUT/urls.txt"
  done
  sort -u -o "$OUT/endpoints.txt" "$OUT/endpoints.txt"
  sort -u -o "$OUT/urls.txt" "$OUT/urls.txt"
  # jshound pads endpoint columns per run, so the SAME endpoint from two
  # bundles arrives with different spacing and sort -u cannot dedupe it
  # (e.g. /register-fcm-topic from js_17 + js_18). Collapse whitespace
  # runs before the final dedupe so each endpoint appears once.
  sed -i -E 's/[[:space:]]+/ /g' "$OUT/endpoints.txt"
  sort -u -o "$OUT/endpoints.txt" "$OUT/endpoints.txt"
  # jshound writes a single blank line (not zero lines) when a bundle has
  # no endpoints — strip blanks so "0 endpoints" really means an empty file.
  sed -i '/^$/d' "$OUT/endpoints.txt" "$OUT/urls.txt"
  python3 - "$OUT" <<'PYEOF' >>"$LOG" 2>&1 || echo "openapi merge failed (see log)" | tee -a "$LOG"
import glob, json, os, sys
out = sys.argv[1]
paths, merged = {}, None
for p in sorted(glob.glob(os.path.join(out, "per_bundle", "*", "openapi.json"))):
    try:
        d = json.load(open(p))
    except Exception:
        continue
    if merged is None:
        merged = {k: v for k, v in d.items() if k != "paths"}
        merged["paths"] = {}
    merged["paths"].update(d.get("paths", {}))
if merged is None:
    merged = {"openapi": "3.1.0", "info": {"title": os.path.basename(out), "version": "0.0.0"}, "paths": {}}
json.dump(merged, open(os.path.join(out, "openapi.json"), "w"), indent=1)
print("openapi merged paths:", len(merged["paths"]))
PYEOF
  # A bundle that timed out or errored leaves no per_bundle/<b>/ dir:
  # that is a hard failure under the standing order — report it loudly.
  MISSING=""
  for b in $RUN_LIST; do
    bn="${b%.js}"
    [ -d "$OUT/per_bundle/$bn" ] || MISSING="$MISSING $bn"
  done
  if [ -n "$MISSING" ]; then
    say "JSHOUND INCOMPLETE: no output for:$MISSING — re-run with a bigger --bundle-timeout, do NOT ship as PENDING"
    rm -rf "$WORK"
    exit 1
  fi
else
  # Whole-dir single run (one-shot mode; wipes previous outputs).
  WORK="$D/jshound_work"
  rm -rf "$WORK" "$OUT"; mkdir -p "$WORK" "$OUT"
  for b in $RUN_LIST; do cp "$D/js/$b" "$WORK/" 2>/dev/null || true; done
  say "jshound: whole-dir run (overall timeout ${TIMEOUT}s)..."
  timeout "$TIMEOUT" "$JH" -q "$WORK" -o "$OUT" >>"$LOG" 2>&1
  rc=$?
  if [ $rc -eq 124 ]; then say "BLOCKED: jshound whole-dir run timed out after ${TIMEOUT}s"; rm -rf "$WORK"; exit 1; fi
  [ $rc -ne 0 ] && say "jshound exited $rc (outputs below may be partial)"
fi

END=$(date +%s)
EP=$(grep -c . "$OUT/endpoints.txt" 2>/dev/null || true)
OP=$(python3 -c "import json;print(len(json.load(open('$OUT/openapi.json')).get('paths',{})))" 2>/dev/null || echo "?")
say "JSHOUND: bundles=$NB endpoints_lines=$EP openapi_paths=$OP runtime=$((END-START))s out=$OUT"
rm -rf "$WORK"
