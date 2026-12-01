#!/bin/bash
# fast_sweep.sh — Step 2 v2 Phase A(3): fast endpoint sweep (seconds).
# Engines, all LOCAL except URLFinder's one sequential fetch per bundle:
#   jsluice urls   (v1, kept) — local file
#   pattern grep   (v1, kept) — local file
#   GoLinkfinderEVO (lcalzada-xor/GoLinkfinderEVO, pinned commit below,
#     built from source with Go) — local file, -orphans for relative paths
#   URLFinder (pingc0y/URLFinder 2026.6.16, SHA-256-verified release
#     tarball) — fetches ONLY the bundle's own URL, -t 1 (sequential),
#     -m 1 (no deep crawl). URLFinder has no local-file mode.
#
# Changed-only + fragment persistence: results are stored per bundle in
#   <domain-dir>/sweep/{jsluice,grep,golinkfinder,urlfinder}/<bundle>.txt
# so unchanged bundles are NEVER re-swept — their fragments are reused and
# the top-level outputs are rebuilt by concatenating all fragments.
# Fragments for bundles no longer present in js/ are pruned.
#
# Outputs (into the domain dir):
#   sweep/ (fragments + urlfinder_raw/ + urlfinder_cfg/)
#   jsluice_endpoints.txt  js_grep_endpoints.txt
#   golinkfinder_endpoints.txt  urlfinder_endpoints.txt  fast_sweep.log
#
# Usage: bash fast_sweep.sh <domain-dir> [changed-list-file]
#   changed-list-file: js filenames, one per line. Without it, every
#   js_*.js bundle is swept. An empty list sweeps nothing (warm run).
# Env: PIPELINE, BIN_CACHE (default $PIPELINE/tools/v2-bin),
#      GO_BIN (default $PIPELINE/tools/go/bin/go, else `go` on PATH).
set -u
PIPELINE="${PIPELINE:-$HOME/workspace/documents/best-way-pipeline}"
STEP2_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_CACHE="${BIN_CACHE:-$PIPELINE/tools/v2-bin}"
D="${1:-}"; CHANGED_FILE="${2:-}"
[ -n "$D" ] && [ -d "$D/js" ] || { echo "fast_sweep.sh: need <domain-dir> with js/ (got '$D')" >&2; exit 2; }
D="$(cd "$D" && pwd)"
LOG="$D/fast_sweep.log"
: > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }
START=$(date +%s)
GREP_RE='(https?://[a-zA-Z0-9./_-]+)?/(api|v1|v2|v3|graphql|json|rest)[a-zA-Z0-9./_?=&-]*'

# ---- changed set ----
if [ -n "$CHANGED_FILE" ] && [ -f "$CHANGED_FILE" ]; then
  CHANGED="$(grep -v '^#' "$CHANGED_FILE" 2>/dev/null | grep -v '^$' | sort -u)"
else
  CHANGED="$(ls "$D"/js/js_*.js 2>/dev/null | xargs -n1 basename 2>/dev/null | sort)"
fi
NCHANGED=$(echo "$CHANGED" | grep -c . || true)
[ -z "$CHANGED" ] && NCHANGED=0
say "fast sweep: $NCHANGED changed bundles"

# ---- fragment dirs + prune stale fragments ----
SWEEP="$D/sweep"
mkdir -p "$SWEEP/jsluice" "$SWEEP/grep" "$SWEEP/golinkfinder" "$SWEEP/urlfinder" "$SWEEP/urlfinder_raw" "$SWEEP/urlfinder_cfg"
for sub in jsluice grep golinkfinder urlfinder; do
  for frag in "$SWEEP/$sub"/js_*.js; do
    [ -f "$frag" ] || continue
    b="$(basename "$frag")"
    [ -f "$D/js/$b" ] || { rm -f "$frag"; say "  prune stale fragment $sub/$b"; }
  done
done

# ---- bundle URL map (line N of js_urls_clean.txt == js_NN.js) ----
declare -A BUNDLE_URL
if [ -f "$D/js_urls_clean.txt" ]; then
  i=0
  while read -r u; do
    i=$((i+1))
    case "$u" in http*) BUNDLE_URL["js_$(printf %02d $i).js"]="$u";; esac
  done < "$D/js_urls_clean.txt"
fi

# ---- locate jsluice ----
JSLUCE_BIN="$(command -v jsluice || echo "$PIPELINE/tools/bin/jsluice")"
[ -x "$JSLUCE_BIN" ] || { say "jsluice: not installed — urls sweep skipped (grep still runs)"; JSLUCE_BIN=""; }

# ---- locate/build GoLinkfinderEVO (pinned commit, built from source) ----
GLF_COMMIT="6b7d161ad6ef45830266f9a892121c05cd024125"
GLF_BIN="$BIN_CACHE/golinkfinderevo"
GLF_MARKER="$BIN_CACHE/golinkfinderevo.commit"
if [ -x "$GLF_BIN" ] && [ -f "$GLF_MARKER" ] && [ "$(cat "$GLF_MARKER" 2>/dev/null)" = "$GLF_COMMIT" ]; then
  say "golinkfinder: reusing cached build (commit $GLF_COMMIT)"
else
  GO_BIN="${GO_BIN:-$PIPELINE/tools/go/bin/go}"
  command -v "$GO_BIN" >/dev/null 2>&1 || GO_BIN="$(command -v go || true)"
  if [ -n "$GO_BIN" ] && [ -x "$GO_BIN" ]; then
    say "golinkfinder: building from source (commit $GLF_COMMIT)..."
    SRC="$BIN_CACHE/src/GoLinkfinderEVO"
    if [ ! -d "$SRC/.git" ]; then
      rm -rf "$SRC"; git clone -q https://github.com/lcalzada-xor/GoLinkfinderEVO.git "$SRC" >>"$LOG" 2>&1 || { say "golinkfinder: clone failed — engine skipped"; GLF_BIN=""; }
    fi
    if [ -n "$GLF_BIN" ] && [ -d "$SRC/.git" ]; then
      (cd "$SRC" && git checkout -q "$GLF_COMMIT" && GOPATH="${GOPATH:-$PIPELINE/tools/gopath}" GOCACHE="${GOCACHE:-$PIPELINE/tools/gocache}" "$GO_BIN" build -o "$GLF_BIN" .) >>"$LOG" 2>&1 \
        && echo "$GLF_COMMIT" > "$GLF_MARKER" && chmod +x "$GLF_BIN" \
        || { say "golinkfinder: build failed — engine skipped"; GLF_BIN=""; }
    fi
  else
    say "golinkfinder: no Go toolchain — engine skipped"
    GLF_BIN=""
  fi
fi

# ---- locate URLFinder (SHA-256-verified release tarball) ----
UF_VER="2026.6.16"
UF_SHA="264499716f723eda8da6491ef48da63dfe0d017457f79081a0dbb6d54f62a88d"
UF_TAR="URLFinder_${UF_VER}_Linux_x86_64.tar.gz"
UF_URL="https://github.com/pingc0y/URLFinder/releases/download/${UF_VER}/URLFinder_Linux_x86_64.tar.gz"
UF_BIN="$BIN_CACHE/URLFinder"
mkdir -p "$BIN_CACHE"
if [ -x "$UF_BIN" ]; then
  say "urlfinder: reusing cached binary ($UF_VER)"
elif [ -f "$BIN_CACHE/$UF_TAR" ] && [ "$(sha256sum "$BIN_CACHE/$UF_TAR" 2>/dev/null | awk '{print $1}')" = "$UF_SHA" ]; then
  say "urlfinder: cached tarball checksum OK"
  tar --no-same-owner -xzf "$BIN_CACHE/$UF_TAR" -C "$BIN_CACHE" >>"$LOG" 2>&1 && chmod +x "$UF_BIN" || { say "urlfinder: extract failed — engine skipped"; UF_BIN=""; }
else
  say "urlfinder: downloading $UF_VER ..."
  if curl -sL --retry 5 --retry-delay 10 --retry-max-time 300 --retry-all-errors \
     --max-time 120 -o "$BIN_CACHE/$UF_TAR" "$UF_URL" 2>/dev/null \
     && [ "$(sha256sum "$BIN_CACHE/$UF_TAR" 2>/dev/null | awk '{print $1}')" = "$UF_SHA" ]; then
    say "urlfinder: download checksum OK"
    tar --no-same-owner -xzf "$BIN_CACHE/$UF_TAR" -C "$BIN_CACHE" >>"$LOG" 2>&1 && chmod +x "$UF_BIN" || { say "urlfinder: extract failed — engine skipped"; UF_BIN=""; }
  else
    say "urlfinder: checksum/download FAILED — engine skipped, binary never run"
    rm -f "$BIN_CACHE/$UF_TAR"
    UF_BIN=""
  fi
fi

# ---- sweep the changed bundles ----
for b in $CHANGED; do
  f="$D/js/$b"
  [ -f "$f" ] || { say "  SKIP $b: file missing"; continue; }
  u="${BUNDLE_URL[$b]:-$b}"
  # jsluice urls
  if [ -n "$JSLUCE_BIN" ]; then
    { echo "### $u"; "$JSLUCE_BIN" urls "$f" 2>/dev/null || true; } > "$SWEEP/jsluice/$b"
  else
    : > "$SWEEP/jsluice/$b"
  fi
  # pattern grep (v1 regex, verbatim)
  grep -oE "$GREP_RE" "$f" 2>/dev/null | sort -u > "$SWEEP/grep/$b" || : > "$SWEEP/grep/$b"
  # GoLinkfinderEVO (local file, -orphans for relative paths)
  if [ -n "$GLF_BIN" ] && [ -x "$GLF_BIN" ]; then
    "$GLF_BIN" -i "$f" -orphans -o "raw=$SWEEP/golinkfinder/$b" >>"$LOG" 2>&1 || : > "$SWEEP/golinkfinder/$b"
  else
    : > "$SWEEP/golinkfinder/$b"
  fi
  # URLFinder (bundle's own URL only, -t 1 sequential, -m 1 no deep crawl)
  if [ -n "$UF_BIN" ] && [ -x "$UF_BIN" ] && [ -n "${BUNDLE_URL[$b]:-}" ]; then
    UFRAW="$SWEEP/urlfinder_raw/${b%.js}"
    rm -rf "$UFRAW"; mkdir -p "$UFRAW"
    (cd "$SWEEP/urlfinder_cfg" && "$UF_BIN" -u "${BUNDLE_URL[$b]}" -t 1 -m 1 -o "$UFRAW" >>"$LOG" 2>&1) || true
    grep -rhoE "$GREP_RE" "$UFRAW" 2>/dev/null | sort -u > "$SWEEP/urlfinder/$b" || : > "$SWEEP/urlfinder/$b"
  else
    : > "$SWEEP/urlfinder/$b"
    [ -z "${BUNDLE_URL[$b]:-}" ] && say "  urlfinder SKIP $b: no bundle URL"
  fi
done

# ---- rebuild top-level outputs from ALL fragments (changed + reused) ----
# NOTE: fragments are named after their bundle (js_NN.js), NOT *.txt.
: > "$D/jsluice_endpoints.txt"
for frag in "$SWEEP"/jsluice/js_*.js; do [ -f "$frag" ] && cat "$frag" >> "$D/jsluice_endpoints.txt"; done
: > "$D/js_grep_endpoints.txt"
for frag in "$SWEEP"/grep/js_*.js; do [ -f "$frag" ] && cat "$frag" >> "$D/js_grep_endpoints.txt"; done
sort -u -o "$D/js_grep_endpoints.txt" "$D/js_grep_endpoints.txt" 2>/dev/null || true
: > "$D/golinkfinder_endpoints.txt"
for frag in "$SWEEP"/golinkfinder/js_*.js; do [ -f "$frag" ] && grep -hoE "$GREP_RE" "$frag" 2>/dev/null >> "$D/golinkfinder_endpoints.txt" || true; done
sort -u -o "$D/golinkfinder_endpoints.txt" "$D/golinkfinder_endpoints.txt" 2>/dev/null || true
: > "$D/urlfinder_endpoints.txt"
for frag in "$SWEEP"/urlfinder/js_*.js; do [ -f "$frag" ] && cat "$frag" >> "$D/urlfinder_endpoints.txt"; done
sort -u -o "$D/urlfinder_endpoints.txt" "$D/urlfinder_endpoints.txt" 2>/dev/null || true

END=$(date +%s)
say "FAST SWEEP: changed=$NCHANGED jsluice_lines=$(wc -l < "$D/jsluice_endpoints.txt") grep=$(wc -l < "$D/js_grep_endpoints.txt") golinkfinder=$(wc -l < "$D/golinkfinder_endpoints.txt") urlfinder=$(wc -l < "$D/urlfinder_endpoints.txt") runtime=$((END-START))s"
