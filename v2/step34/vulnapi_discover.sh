#!/bin/bash
# vulnapi_discover.sh — Pipeline v2 Step 3 (primary spec discovery).
# Usage: bash vulnapi_discover.sh <domain-dir>
#   <domain-dir> is a v1 domain dir (e.g. ~/workspace/documents/best-way-pipeline/tbsnews.net)
#   containing hosts_to_check.txt.
# What it does:
#   1. Verifies the pinned VulnAPI v0.11.0 binary (SHA-256) BEFORE running it.
#      If the binary is missing/corrupt it re-downloads the official release
#      tarball, verifies it against the official checksums.txt, then extracts.
#   2. Runs DO_NOT_TRACK=1 vulnapi discover api https://<host> for every host
#      in hosts_to_check.txt -> vulnapi_discover.txt (per domain dir).
#   3. KEEPS the v1 deterministic spec-path probes as the cheap baseline
#      (8 paths x hosts, sequential curl, sleep 1) -> spec_paths_found.txt.
#      VulnAPI replaces ad-hoc probing only as the PRIMARY; probes stay.
# PASSIVE ONLY: GETs only. Sequential. Free, no signup, no card.
# Telemetry opt-out: DO_NOT_TRACK=1 (VulnAPI collects anonymous usage by default).
set -u
S34="$(cd "$(dirname "$0")" && pwd)"
TOOLS="$S34/tools"
VULNAPI_VERSION="0.11.0"
VULNAPI_TARBALL="vulnapi_Linux_x86_64.tar.gz"
# Official release SHA-256 of the v0.11.0 Linux x86_64 tarball, from
# https://github.com/cerberauth/vulnapi/releases/download/v0.11.0/checksums.txt
# (verified live 2026-12-01; also recorded in tools/vulnapi_checksums.txt).
VULNAPI_TARBALL_SHA256="3e5668aeaa1ce36fc0a231811aca5f55c1a48051c8a4842a8d6837f321df88c4"
# SHA-256 of the extracted v0.11.0 binary (recorded in tools/checksums.txt).
VULNAPI_BIN_SHA256="1a9c79938b1974562e766d1926c7996db2d4bbb048557eb0731a8d334d69f49d"
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36'

W="${1:-}"
[ -n "$W" ] || { echo "Usage: bash vulnapi_discover.sh <domain-dir>" >&2; exit 1; }
[ -f "$W/hosts_to_check.txt" ] || { echo "ERROR: $W/hosts_to_check.txt not found" >&2; exit 1; }
cd "$W" || exit 1

ensure_vulnapi() {
  if [ -x "$TOOLS/vulnapi" ]; then
    got="$(sha256sum "$TOOLS/vulnapi" | awk '{print $1}')"
    if [ "$got" = "$VULNAPI_BIN_SHA256" ]; then
      echo "vulnapi: binary checksum OK ($got)"
      return 0
    fi
    echo "vulnapi: binary checksum MISMATCH (got $got) — re-downloading" >&2
  fi
  echo "vulnapi: downloading v$VULNAPI_VERSION from official release..."
  mkdir -p "$TOOLS"
  curl -sL --max-time 120 -o "$TOOLS/$VULNAPI_TARBALL" \
    "https://github.com/cerberauth/vulnapi/releases/download/v$VULNAPI_VERSION/$VULNAPI_TARBALL" \
    || { echo "ERROR: download failed" >&2; return 1; }
  got="$(sha256sum "$TOOLS/$VULNAPI_TARBALL" | awk '{print $1}')"
  if [ "$got" != "$VULNAPI_TARBALL_SHA256" ]; then
    echo "ERROR: tarball checksum MISMATCH (got $got, expected $VULNAPI_TARBALL_SHA256) — NOT running" >&2
    return 1
  fi
  echo "vulnapi: tarball checksum OK"
  tar --no-same-owner -xzf "$TOOLS/$VULNAPI_TARBALL" -C "$TOOLS" vulnapi \
    || { echo "ERROR: extract failed" >&2; return 1; }
  chmod +x "$TOOLS/vulnapi"
  got="$(sha256sum "$TOOLS/vulnapi" | awk '{print $1}')"
  [ "$got" = "$VULNAPI_BIN_SHA256" ] || { echo "ERROR: extracted binary checksum MISMATCH ($got)" >&2; return 1; }
  echo "vulnapi: extracted binary checksum OK"
  return 0
}

echo "===== vulnapi_discover $W $(date -u +%FT%TZ) =====" | tee -a step34_v2.log
if ! ensure_vulnapi; then
  echo "BLOCKED: vulnapi binary unavailable/unverified — spec discovery skipped" | tee -a vulnapi_discover.txt
  # Probes below still run as the cheap baseline.
fi

: > vulnapi_discover.txt
if [ -x "$TOOLS/vulnapi" ]; then
  "$TOOLS/vulnapi" --version >> vulnapi_discover.txt 2>&1 || true
  while read -r h; do
    [ -z "$h" ] && continue
    echo "### discover api https://$h" >> vulnapi_discover.txt
    timeout 180 env DO_NOT_TRACK=1 "$TOOLS/vulnapi" discover api "https://$h" >> vulnapi_discover.txt 2>&1 || echo "exit=$? (timeout/error — see above)" >> vulnapi_discover.txt
    echo "VULNAPI $h done" | tee -a step34_v2.log
    sleep 1
  done < hosts_to_check.txt
else
  echo "vulnapi binary missing — discover skipped (BLOCKED, see above)" >> vulnapi_discover.txt
fi
echo "VULNAPI lines: $(wc -l < vulnapi_discover.txt)" | tee -a step34_v2.log

# ---- v1 deterministic spec-path probes KEPT as cheap baseline ----
: > spec_paths_found.txt
for h in $(cat hosts_to_check.txt); do
  for p in openapi.json swagger.json swagger/v1/swagger.json api/openapi.json api/swagger.json graphql api/graphql .well-known/openapi.json; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -A "$UA" "https://$h/$p" 2>/dev/null || true); code=${code:-000}
    [ "$code" = "200" ] && echo "https://$h/$p ($code)" >> spec_paths_found.txt
    sleep 1
  done
done
echo "SPEC PATHS 200 (baseline probes): $(wc -l < spec_paths_found.txt)" | tee -a step34_v2.log
echo "DONE vulnapi_discover $W" | tee -a step34_v2.log
