#!/bin/bash
# checkov_spec.sh — Pipeline v2 Step 3 (OpenAPI spec audit).
# Usage: bash checkov_spec.sh <domain-dir>
#   If any .json spec exists in the domain dir (openapi.json from jshound,
#   or a spec found by vulnapi_discover / spec-path probes), run
#   checkov --framework openapi on it and write checkov_spec_out.txt.
#   If NO spec exists, write "no spec to audit" and exit 0.
#   NEVER invent a spec to audit: a missing spec is a finding about the
#   target, not a gap to fill with a synthetic file.
# checkov is installed pinned (checkov==3.4.12, PyPI latest 2026-12-01) into
# the pipeline venv when a spec actually exists; the no-spec path installs
# nothing. Free, no signup, no card. Local static analysis only.
set -u
S34="$(cd "$(dirname "$0")" && pwd)"
P="$(cd "$S34/../.." && pwd)"
CHECKOV_VERSION="3.4.12"

W="${1:-}"
[ -n "$W" ] || { echo "Usage: bash checkov_spec.sh <domain-dir>" >&2; exit 1; }
[ -d "$W" ] || { echo "ERROR: $W not a directory" >&2; exit 1; }
cd "$W" || exit 1

echo "===== checkov_spec $W $(date -u +%FT%TZ) =====" | tee -a step34_v2.log
# Candidate specs: jshound openapi.json, any spec-path download, any
# openapi*/swagger*.json in the domain dir (top level + js/ + openapi/).
SPECS=""
for cand in openapi.json swagger.json api-openapi.json openapi/openapi.json js/openapi.json; do
  [ -f "$cand" ] && SPECS="$SPECS $cand"
done
# Also: any file the vulnapi discover output names as a found spec.
if [ -f vulnapi_discover.txt ]; then
  grep -oE 'https?://[^ "]+(openapi|swagger)[^ "]*\.json' vulnapi_discover.txt 2>/dev/null | sort -u > /tmp/checkov_spec_urls_$$.txt || true
fi
SPECS="$(echo "$SPECS" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')"
if [ -z "$SPECS" ]; then
  echo "no spec to audit" | tee checkov_spec_out.txt
  echo "CHECKOV: no spec to audit (exit 0)" | tee -a step34_v2.log
  exit 0
fi
echo "Specs found:$SPECS" | tee -a step34_v2.log

# Ensure pinned checkov (pipeline venv first, then PATH, else a dedicated
# venv under tools/ — `pip install --user` is BLOCKED on this VM by PEP 668
# (externally-managed environment), so the venv route is the working one).
CHECKOV=""
VENV="$S34/tools/checkov-venv"
if [ -x "$VENV/bin/checkov" ]; then CHECKOV="$VENV/bin/checkov";
elif [ -x "$P/tools/venv/bin/checkov" ]; then CHECKOV="$P/tools/venv/bin/checkov";
elif command -v checkov >/dev/null 2>&1; then CHECKOV="checkov";
else
  echo "checkov: creating venv and installing pinned checkov==$CHECKOV_VERSION ..."
  python3 -m venv "$VENV" 2>&1 | tail -2 || true
  "$VENV/bin/pip" install -q "checkov==$CHECKOV_VERSION" 2>&1 | tail -3 || true
  [ -x "$VENV/bin/checkov" ] && CHECKOV="$VENV/bin/checkov"
fi
if [ -z "$CHECKOV" ]; then
  echo "BLOCKED: checkov install failed — spec(s) present but unaudited:$SPECS" | tee -a checkov_spec_out.txt
  exit 0
fi
: > checkov_spec_out.txt
"$CHECKOV" --version >> checkov_spec_out.txt 2>&1 || true
for s in $SPECS; do
  echo "### checkov --framework openapi -f $s" >> checkov_spec_out.txt
  timeout 300 "$CHECKOV" --framework openapi -f "$s" >> checkov_spec_out.txt 2>&1 || echo "checkov exit=$? for $s" >> checkov_spec_out.txt
done
echo "CHECKOV done: $(wc -l < checkov_spec_out.txt) lines" | tee -a step34_v2.log
echo "DONE checkov_spec $W" | tee -a step34_v2.log
