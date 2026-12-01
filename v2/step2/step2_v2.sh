#!/bin/bash
# step2_v2.sh — Step 2 v2 LAYERED fast pipeline driver (drop-in).
#
#   Phase A (fast, seconds on a warm run):
#     A1 hash-skip — SHA-256 every bundle, compare with the hash store
#        js_hashes.txt (persists in the domain dir). Unchanged bundles are
#        recorded in skipped_unchanged.txt and NOT re-analysed; only
#        new/changed bundles go into js_changed.txt.
#     A2 source-map harvest (sourcemap_harvest.py --use-cached) on every
#        bundle — cached maps are reused, only new bundles' maps are fetched.
#     A3 fast sweep (fast_sweep.sh) — jsluice + grep + GoLinkfinderEVO
#        (local files) + URLFinder (bundle's own URL, -t 1 sequential).
#        Results persist per bundle in sweep/ fragments, so unchanged
#        bundles are never re-swept.
#   Phase B (deep, changed bundles only, parallel):
#     jshound per-bundle, xargs -P (2 on the VM, 4 on the runner), each
#     invocation under a hard timeout 600. Parallelism is LOCAL CPU work
#     on already-downloaded files only — every curl/download in this
#     pipeline stays SEQUENTIAL. Secret voters (Betterleaks + Trivy)
#     run IN PARALLEL with Phase B on the same changed set.
#     Standing order: jshound must COMPLETE on every shortlisted bundle —
#     a bundle with no output fails the run loudly, never ships PENDING.
#   Phase C (merge):
#     endpoints_merged.txt (dedupe across all engines), openapi.json
#     (from jshound), secret_votes.md, sourcemaps inventory, hash-store
#     update. Bundles that FAILED analysis are EXCLUDED from the new
#     hash store so the next run retries them (never marked unchanged).
#
# Works BOTH ways:
#   standalone:  bash step2_v2.sh <domain-dir> [--fast] [--parallel N]
#                (domain-dir = e.g. ~/workspace/documents/best-way-pipeline/prothomalo.com
#                 or a runner results/<domain>/ dir — any dir with js/js_*.js
#                 and js_urls_clean.txt)
#   from run_pipeline.sh: call AFTER the JS download loop, e.g.
#                bash "v2/step2/step2_v2.sh" "$W" >> step.log 2>&1
#                (see MERGE_NOTE.md for the exact lines)
#
# Outputs (all into the domain dir): js_hashes.txt, js_changed.txt,
# skipped_unchanged.txt, jsluice_endpoints.txt, js_grep_endpoints.txt,
# golinkfinder_endpoints.txt, urlfinder_endpoints.txt,
# sourcemaps_found.txt, sourcemap_endpoints.txt, sibling_domains.txt,
# jshound/* (+ per_bundle/<bundle>/ reused across runs),
# secret_votes.md (+ raw JSONs), endpoints_merged.txt, step2_v2.log
# Exit 0 only when every phase completed; otherwise exit 1 AFTER Phase C
# merges whatever exists, so failures are loud AND diagnosable.
set -u
set -o pipefail
STEP2_DIR="$(cd "$(dirname "$0")" && pwd)"
PIPELINE="${PIPELINE:-$HOME/workspace/documents/best-way-pipeline}"
export PIPELINE
D="${1:-}"; shift || true
FAST=0; PARALLEL_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --fast) FAST=1 ;;
    --parallel) PARALLEL_ARG="--parallel $2"; shift ;;
    --per-bundle) ;; # layered driver always uses per-bundle jshound
    *) echo "step2_v2.sh: unknown arg $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$D" ] && [ -d "$D/js" ] || { echo "step2_v2.sh: need <domain-dir> with js/ (got '$D')" >&2; exit 2; }
D="$(cd "$D" && pwd)"
cd "$D" || exit 1
LOG="$D/step2_v2.log"
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }
T_TOTAL=$(date +%s)
FAILURES=""

# ================= Phase A1: hash-skip =================
say "===== STEP2 v2 LAYERED $(basename "$D") $(date -u +%FT%TZ) ====="
say "--- Phase A1: hash-skip ---"
T0=$(date +%s)
STORE="$D/js_hashes.txt"
NEW_STORE="$D/.js_hashes_new.txt"
: > "$NEW_STORE"
if ls js/js_*.js >/dev/null 2>&1; then
  (cd js && sha256sum js_*.js) > "$NEW_STORE" 2>/dev/null || true
fi
: > "$D/js_changed.txt"; : > "$D/skipped_unchanged.txt"
if [ -f "$STORE" ]; then
  while read -r hash fname; do
    [ -z "$hash" ] && continue
    if grep -qxF "$hash  $fname" "$STORE" 2>/dev/null; then
      echo "$fname" >> "$D/skipped_unchanged.txt"
    else
      echo "$fname" >> "$D/js_changed.txt"
    fi
  done < "$NEW_STORE"
  # Bundles in the store but gone from js/ are simply dropped from the
  # new store (they will be pruned from sweep fragments by fast_sweep).
else
  awk '{print $2}' "$NEW_STORE" > "$D/js_changed.txt" 2>/dev/null || true
  say "  no hash store yet — first run, everything is new"
fi
NCHANGED=$(grep -c . "$D/js_changed.txt" 2>/dev/null || true)
NUNCHANGED=$(grep -c . "$D/skipped_unchanged.txt" 2>/dev/null || true)
if [ "$FAST" = 1 ] && [ "$NCHANGED" -gt 15 ]; then
  head -15 "$D/js_changed.txt" > "$D/js_changed_fast.txt"
  say "  --fast: capping changed set at 15 (was $NCHANGED)"
  cp "$D/js_changed_fast.txt" "$D/js_changed.txt"
  NCHANGED=15
fi
say "HASH-SKIP: total=$((NCHANGED+NUNCHANGED)) changed=$NCHANGED unchanged=$NUNCHANGED (skipped, recorded in skipped_unchanged.txt) runtime=$(( $(date +%s) - T0 ))s"

# ================= Phase A2: source-map harvest =================
say "--- Phase A2: source-map harvest (--use-cached) ---"
T0=$(date +%s)
python3 "$STEP2_DIR/sourcemap_harvest.py" "$D" --use-cached 2>&1 | tee -a "$LOG" || { say "BLOCKED: sourcemap_harvest.py failed"; FAILURES="$FAILURES sourcemap"; }
say "HARVEST runtime=$(( $(date +%s) - T0 ))s"

# ================= Phase A3: fast sweep =================
say "--- Phase A3: fast sweep (jsluice+grep+GoLinkfinderEVO+URLFinder) ---"
T0=$(date +%s)
bash "$STEP2_DIR/fast_sweep.sh" "$D" "$D/js_changed.txt" 2>&1 | tee -a "$LOG" || { say "BLOCKED: fast_sweep.sh failed"; FAILURES="$FAILURES sweep"; }
say "SWEEP runtime=$(( $(date +%s) - T0 ))s"

# ================= Phase B: jshound (parallel) + voters (parallel) =================
say "--- Phase B: jshound per-bundle parallel + secret voters (parallel) ---"
T0=$(date +%s)
bash "$STEP2_DIR/secret_voters.sh" "$D" "$D/js_changed.txt" > "$D/secret_voters.stdout" 2>&1 &
VOTERS_PID=$!
# shellcheck disable=SC2086
bash "$STEP2_DIR/jshound_run.sh" "$D" --per-bundle --bundles "$D/js_changed.txt" $PARALLEL_ARG 2>&1 | tee -a "$LOG"
JH_RC=${PIPESTATUS[0]:-0}
[ "$JH_RC" -ne 0 ] && { say "BLOCKED: jshound_run.sh exited $JH_RC"; FAILURES="$FAILURES jshound"; }
wait "$VOTERS_PID"; V_RC=$?
cat "$D/secret_voters.stdout" >> "$LOG" 2>/dev/null || true
[ "$V_RC" -ne 0 ] && { say "BLOCKED: secret_voters.sh exited $V_RC"; FAILURES="$FAILURES voters"; }
say "PHASE B runtime=$(( $(date +%s) - T0 ))s"

# ================= Phase C: merge =================
say "--- Phase C: merge ---"
T0=$(date +%s)
{
  cat jsluice_endpoints.txt js_grep_endpoints.txt sourcemap_endpoints.txt \
      jshound/endpoints.txt golinkfinder_endpoints.txt urlfinder_endpoints.txt 2>/dev/null \
    | grep -v '^#' | grep -v '^$' | sort -u
} > endpoints_merged.txt
say "MERGED endpoints: $(wc -l < endpoints_merged.txt) (dedupe across jsluice+grep+sourcemaps+jshound+golinkfinder+urlfinder)"

# Hash-store update: exclude bundles whose jshound analysis produced no
# output, so the next run retries them instead of marking them unchanged.
FAILED_BUNDLES="$(grep -o 'JSHOUND INCOMPLETE: no output for:.*' jshound_run.log 2>/dev/null | sed 's/.*for: *//' || true)"
if [ -z "$FAILURES" ]; then
  mv "$NEW_STORE" "$STORE"
  say "HASH STORE updated: $(wc -l < "$STORE") bundles"
elif [ -n "$FAILED_BUNDLES" ]; then
  : > "$STORE.tmp"
  while read -r hash fname; do
    [ -z "$hash" ] && continue
    skip=0
    for fb in $FAILED_BUNDLES; do [ "$fname" = "$fb.js" ] && skip=1; done
    [ "$skip" -eq 0 ] && echo "$hash  $fname" >> "$STORE.tmp"
  done < "$NEW_STORE"
  mv "$STORE.tmp" "$STORE"
  say "HASH STORE updated EXCLUDING failed bundles:$FAILED_BUNDLES (they will be retried next run)"
else
  say "HASH STORE NOT updated (phase failures: $FAILURES) — next run retries the changed set"
fi
rm -f "$NEW_STORE"
say "MERGE runtime=$(( $(date +%s) - T0 ))s"

say "===== STEP2 v2 DONE $(basename "$D") total=$(( $(date +%s) - T_TOTAL ))s ====="
grep -E '^(HASH-SKIP|HARVEST|SOURCEMAPS|FAST SWEEP|JSHOUND|SECRET VOTES|MERGED|PHASE B)' "$LOG" | tail -12 || true
if [ -n "$FAILURES" ]; then
  say "RESULT: FAILED phases:$FAILURES — fixed result required, do NOT ship as PENDING"
  exit 1
fi
say "RESULT: OK — all phases completed"
