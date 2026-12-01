#!/bin/bash
# jshound_one.sh — single-bundle jshound worker for xargs -P parallelism.
# Usage: bash jshound_one.sh <jshound-bin> <bundle-dir> <out-dir> <timeout> <log>
# Runs one bundle (in its own one-file dir — jshound refuses bare files)
# under a hard timeout and appends one line to the shared log.
# Exit 0 even on timeout (the caller checks for a missing out-dir and
# fails loudly instead of shipping a PENDING result).
set -u
JH="${1:?}"; BDIR="${2:?}"; OUTDIR="${3:?}"; TIMEOUT="${4:?}"; LOG="${5:?}"
START=$(date +%s)
timeout "$TIMEOUT" "$JH" -q "$BDIR" -o "$OUTDIR" >>"$LOG" 2>&1
rc=$?
END=$(date +%s)
if [ $rc -eq 124 ]; then
  echo "jshound_one TIMEOUT $(basename "$BDIR") after ${TIMEOUT}s" >>"$LOG"
elif [ $rc -ne 0 ]; then
  echo "jshound_one FAIL $(basename "$BDIR") exit=$rc runtime=$((END-START))s" >>"$LOG"
else
  echo "jshound_one OK $(basename "$BDIR") runtime=$((END-START))s" >>"$LOG"
fi
exit 0
