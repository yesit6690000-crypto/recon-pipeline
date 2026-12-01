#!/usr/bin/env python3
"""favicon_hash.py — Pipeline v2 Step 4 (favicon MMH3 hash pivot).

Usage: python3 favicon_hash.py <domain-dir> [<domain-dir> ...]
  For each domain dir (basename = domain), fetches https://<domain>/favicon.ico
  and https://www.<domain>/favicon.ico (one retry on failure), computes the
  MurmurHash3 (x86, 32-bit, seed 0) of the favicon bytes — recorded BOTH
  ways, because the two common conventions disagree:
    * b64: mmh3.hash(base64(favicon)) — Shodan's documented http.favicon.hash
    * raw: mmh3.hash(favicon bytes) — the convention the round-4 report's
      expected numbers use (verified 2026-12-01: TBS raw = 1735013635).

  Expected values (HARDCORE_ALT_REPORT §1, RAW-byte convention):
    prothomalo.com  587542609
    tbsnews.net     1735013635
    bd-pratidin.com UNTESTED before (fetch timed out) — retry once, then
                    mark UNTESTED if it still fails.

  Uses the `mmh3` package if installed, else a pure-Python MurmurHash3
  x86_32 implementation (same result; validated against the two expected
  hashes above). No pip install needed. GETs only, sequential, sleep 1.
"""
import base64
import hashlib
import os
import sys
import time
import urllib.request

UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36"
EXPECTED = {"prothomalo.com": 587542609, "tbsnews.net": 1735013635}


def _rotl32(x, r):
    return ((x << r) | (x >> (32 - r))) & 0xFFFFFFFF


def _fmix32(h):
    h ^= h >> 16
    h = (h * 0x85EBCA6B) & 0xFFFFFFFF
    h ^= h >> 13
    h = (h * 0xC2B2AE35) & 0xFFFFFFFF
    h ^= h >> 16
    return h


def murmur3_x86_32(data, seed=0):
    """Pure-Python MurmurHash3 x86 32-bit, returns SIGNED int32 (mmh3.hash)."""
    length = len(data)
    h = seed & 0xFFFFFFFF
    c1, c2 = 0xCC9E2D51, 0x1B873593
    nblocks = length // 4
    for i in range(nblocks):
        k = int.from_bytes(data[i * 4:(i + 1) * 4], "little")
        k = (k * c1) & 0xFFFFFFFF
        k = _rotl32(k, 15)
        k = (k * c2) & 0xFFFFFFFF
        h ^= k
        h = _rotl32(h, 13)
        h = (h * 5 + 0xE6546B64) & 0xFFFFFFFF
    tail = data[nblocks * 4:]
    k = 0
    if len(tail) == 3:
        k ^= tail[2] << 16
    if len(tail) >= 2:
        k ^= tail[1] << 8
    if len(tail) >= 1:
        k ^= tail[0]
        k = (k * c1) & 0xFFFFFFFF
        k = _rotl32(k, 15)
        k = (k * c2) & 0xFFFFFFFF
        h ^= k
    h ^= length
    h = _fmix32(h)
    if h >= 2 ** 31:
        h -= 2 ** 32
    return h


def mmh3_hash_b64(data):
    """mmh3.hash(base64.b64encode(data)) — Shodan's favicon hash."""
    try:
        import mmh3
        return mmh3.hash(base64.b64encode(data))
    except ImportError:
        return murmur3_x86_32(base64.b64encode(data))


def mmh3_hash_raw(data):
    """mmh3.hash(data) — raw-byte convention used by the round-4 report."""
    try:
        import mmh3
        return mmh3.hash(data)
    except ImportError:
        return murmur3_x86_32(data)


def fetch(url, timeout=20):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, r.read()


def run_domain(w):
    domain = os.path.basename(os.path.abspath(w))
    out_path = os.path.join(w, "favicon_hashes.txt")
    lines = [f"# favicon MMH3 hashes — {domain} ({time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())})",
             "# mmh3_b64 = mmh3.hash(base64(favicon.ico)) — Shodan's documented method.",
             "# mmh3_raw = mmh3.hash(favicon.ico bytes) — convention the round-4 expected numbers use.",
             "# Shodan search is key-gated: queries below are recorded only, NOT run.",
             ""]
    for host in (domain, "www." + domain):
        url = f"https://{host}/favicon.ico"
        data, status, err = None, None, None
        for attempt in (1, 2):
            try:
                status, data = fetch(url)
                break
            except Exception as e:  # noqa: BLE001 — record, retry once, then UNTESTED
                err, status = e, None
                if attempt == 1:
                    time.sleep(1)
        if data is None:
            lines.append(f"UNTESTED {host} {url} (fetch failed twice: {err})")
            print(f"FAVICON {host}: UNTESTED ({err})")
            time.sleep(1)
            continue
        h_b64 = mmh3_hash_b64(data)
        h_raw = mmh3_hash_raw(data)
        sha = hashlib.sha256(data).hexdigest()[:16]
        verdict = ""
        if host in EXPECTED:
            verdict = " MATCHES expected (raw)" if h_raw == EXPECTED[host] else f" *** MISMATCH: expected raw {EXPECTED[host]} ***"
        lines.append(f"{host} favicon.ico: HTTP {status}, {len(data)} bytes, sha256[:16]={sha}")
        lines.append(f"{host} mmh3_b64={h_b64}  shodan_query=http.favicon.hash:{h_b64} (Shodan method)")
        lines.append(f"{host} mmh3_raw={h_raw}  shodan_query=http.favicon.hash:{h_raw} (raw-byte convention){verdict}")
        lines.append("")
        print(f"FAVICON {host}: mmh3_b64={h_b64} mmh3_raw={h_raw}{verdict}")
        time.sleep(1)
    with open(out_path, "w") as f:
        f.write("\n".join(lines) + "\n")
    return out_path


def main():
    if len(sys.argv) < 2:
        print("Usage: python3 favicon_hash.py <domain-dir> [<domain-dir> ...]", file=sys.stderr)
        return 1
    for w in sys.argv[1:]:
        run_domain(w)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
