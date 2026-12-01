#!/usr/bin/env python3
"""sourcemap_harvest.py — Step 2 v2: source-map harvest (PASSIVE only).

For every saved JS bundle in a domain dir (js/js_*.js), try its `.map` file:
the URL the bundle itself declares via `sourceMappingURL`, else
<bundle URL with query/fragment stripped>.map. Only fetches URLs the site
itself serves (a bundle + its own map). Sequential curls, 1 s sleep between
fetches — same conventions as step24.sh.

Bundle -> URL mapping: js/js_NN.js corresponds to line N of
js_urls_clean.txt (step24.sh / run_pipeline.sh number bundles sequentially
in that file's order, skipping non-200 lines only by leaving the number
unused). Falls back to the sourceMappingURL comment inside the bundle when
js_urls_clean.txt is absent.

Outputs (into the domain dir):
  sourcemaps/<js_NN>.map      downloaded maps (only HTTP 200 + valid JSON
                               with a "sources" list)
  sourcemaps_found.txt        one line per map: <map URL> <sources> <sourcesContent yes/no> <bytes>
  sourcemap_endpoints.txt     deduped endpoint-like strings mined from the
                               ORIGINAL sources (sourcesContent), not the
                               minified bundle
  sibling_domains.txt         other hosts named inside the maps (e.g.
                               haal.fashion) — recorded only, NEVER followed

Usage: python3 sourcemap_harvest.py <domain-dir> [--sleep 1] [--max-map-mb 50]
       [--use-cached]  (reuse already-downloaded sourcemaps/*.map instead of
                        re-fetching; missing maps are still fetched)
       [--domain <name>]  (override the target domain; default: derived
                        from the bundle URLs' most common host, eTLD+1)
Negative cache: with --use-cached, a map that failed for an UNCHANGED
bundle is not re-fetched every run — the failure is recorded in
sourcemaps_missing.txt keyed by the bundle's SHA-256 and skipped until
the bundle itself changes. Without --use-cached every map is re-tried.
Exit 0 even when no maps are found (that is a result, e.g. tbsnews.net).
"""
import json
import os
import re
import subprocess
import sys
import time
from urllib.parse import urljoin, urlsplit, urlunsplit

UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36"

# Endpoint-like patterns mined from ORIGINAL (unminified) sources.
# Boundary rule: the prefix (api/v1/auth/...) must be followed by /, ?, ${ or
# end-of-string — so /author/..., /auth-view.m.css, /api-client, /api.js
# (page routes / asset files / import names) do NOT match.
ENDPOINT_RES = [
    re.compile(r"/(?:api|v1|v2|v3|graphql|auth|sso)(?:/|\?|\$\{|$)[A-Za-z0-9./_{}$\-?=&%]*"),
    re.compile(r"/[A-Za-z0-9._\-/]+/[A-Za-z0-9._\-]+\.json"),
    re.compile(r"https?://[A-Za-z0-9.\-]+/(?:api|v1|v2|v3|graphql|auth|sso)(?:/|\?|\$\{|$)[A-Za-z0-9./_{}$\-?=&%]*"),
    # Hyphenated SSO routes are real page routes (/sso-signup) — the
    # boundary rule above would drop them, so match them explicitly.
    re.compile(r"/sso-[A-Za-z0-9\-/]+"),
]
ASSET_EXTS = (".css", ".svg", ".js", ".mjs", ".png", ".jpg", ".jpeg",
              ".gif", ".ico", ".woff", ".woff2", ".ttf", ".map", ".html", ".htm")
HOST_RE = re.compile(r"https?://([A-Za-z0-9.\-]+)(?::\d+)?/")
# UI-label false positives are a secret-scanner problem, not an endpoint
# problem; endpoints are kept verbatim.
STRIP_TRAILING = ".,;)'\"`"


def fetch(url, out_path, timeout=20):
    """Sequential curl fetch (follows up to 3 redirects, one retry on
    non-200 — same retry shape as run_pipeline.sh's get()). Returns the
    final HTTP code string ('000' on failure)."""
    cmd = ["curl", "-s", "-L", "--max-redirs", "3", "-o", out_path,
           "-w", "%{http_code}", "--max-time", str(timeout), "-A", UA, url]
    for attempt in (1, 2):
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout + 10)
            code = r.stdout.strip() or "000"
        except Exception:
            code = "000"
        if code == "200" or attempt == 2:
            return code
        time.sleep(2)
    return "000"


def bundle_urls(domain_dir):
    """Map js file name -> bundle URL. Line N of js_urls_clean.txt == js_NN.js."""
    mapping = {}
    clean = os.path.join(domain_dir, "js_urls_clean.txt")
    if os.path.exists(clean):
        with open(clean, encoding="utf-8", errors="replace") as fh:
            for n, line in enumerate(fh, start=1):
                u = line.strip()
                if u.startswith("http"):
                    mapping["js_%02d.js" % n] = u
    return mapping


def source_mapping_url(js_path):
    """Read a trailing //# sourceMappingURL=... comment (last 8 KB)."""
    try:
        with open(js_path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            size = fh.tell()
            fh.seek(max(0, size - 8192))
            tail = fh.read().decode("utf-8", errors="replace")
    except OSError:
        return None
    m = re.search(r"sourceMappingURL=([^\s*]+)", tail)
    if not m:
        return None
    v = m.group(1).strip()
    if v.startswith("data:"):
        return None
    return v


def map_url_for(bundle_url, js_path):
    """Prefer the bundle's own sourceMappingURL; else <bundle>.map."""
    smu = source_mapping_url(js_path)
    if smu:
        if smu.startswith("http"):
            return smu
        if bundle_url:
            return urljoin(bundle_url, smu)
    if bundle_url:
        parts = urlsplit(bundle_url)
        base = urlunsplit((parts.scheme, parts.netloc, parts.path, "", ""))
        return base + ".map"
    return None


def sha256_file(path):
    import hashlib
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def load_missing(domain_dir):
    """sourcemaps_missing.txt -> {(jsfile, sha256, map_url): code}."""
    missing = {}
    p = os.path.join(domain_dir, "sourcemaps_missing.txt")
    if os.path.exists(p):
        with open(p, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if line.startswith("#") or not line.strip():
                    continue
                parts = line.strip().split(" ", 3)
                if len(parts) == 4:
                    missing[(parts[0], parts[1], parts[2])] = parts[3]
    return missing


def save_missing(domain_dir, missing):
    p = os.path.join(domain_dir, "sourcemaps_missing.txt")
    with open(p, "w") as fh:
        fh.write("# maps that failed, keyed by bundle SHA-256 — skipped while the bundle is unchanged (--use-cached only)\n")
        for (jsf, sha, murl), code in sorted(missing.items()):
            fh.write(f"{jsf} {sha} {murl} {code}\n")


def mine_endpoints(text, out, domain):
    for rx in ENDPOINT_RES:
        for m in rx.finditer(text):
            # Protocol-relative //host/path: the // form is third-party
            # (e.g. //vimeo.com/api/...) — the absolute-URL rule below
            # handles the https:// form; skip the bare // match.
            if m.start() >= 2 and text[m.start() - 2:m.start()] == "//":
                continue
            e = m.group(0).rstrip(STRIP_TRAILING)
            # Drop bare prefixes with nothing after them.
            if re.fullmatch(r"/(?:api|v1|v2|v3|graphql|auth|sso)/?", e):
                continue
            # Drop asset files (stylesheet / image / script paths).
            if e.lower().endswith(ASSET_EXTS):
                continue
            # Absolute URLs: keep only the target domain + its subdomains
            # (e.g. services.prothomalo.com). Doc links (nodejs.org,
            # redux.js.org) and third-party APIs are dropped.
            if e.startswith("http"):
                host = urlsplit(e).netloc.split(":")[0].lower()
                if host != domain and not host.endswith("." + domain):
                    continue
            if len(e) > 3:
                out.add(e)


def main():
    if len(sys.argv) < 2:
        print("usage: sourcemap_harvest.py <domain-dir> [--sleep 1] [--max-map-mb 50]",
              file=sys.stderr)
        return 2
    domain_dir = sys.argv[1]
    sleep_s = 1.0
    max_map_mb = 50
    use_cached = False
    domain_arg = None
    i = 2
    while i < len(sys.argv):
        if sys.argv[i] == "--sleep" and i + 1 < len(sys.argv):
            sleep_s = float(sys.argv[i + 1]); i += 2
        elif sys.argv[i] == "--max-map-mb" and i + 1 < len(sys.argv):
            max_map_mb = int(sys.argv[i + 1]); i += 2
        elif sys.argv[i] == "--use-cached":
            use_cached = True; i += 1
        elif sys.argv[i] == "--domain" and i + 1 < len(sys.argv):
            domain_arg = sys.argv[i + 1]; i += 2
        else:
            i += 1

    urls = bundle_urls(domain_dir)
    # Target domain: NEVER the directory name (test dirs are named
    # palo-cold etc., which broke the absolute-URL host filter). Derive
    # it from the bundle URLs: the most common host, reduced to eTLD+1
    # (last two labels — correct for our .com/.net targets).
    if domain_arg:
        domain = domain_arg
    elif urls:
        from collections import Counter
        host = Counter(urlsplit(u).netloc.split(":")[0].lower()
                       for u in urls.values()).most_common(1)[0][0]
        domain = ".".join(host.split(".")[-2:])
    else:
        domain = os.path.basename(os.path.abspath(domain_dir))
    js_dir = os.path.join(domain_dir, "js")
    maps_dir = os.path.join(domain_dir, "sourcemaps")
    os.makedirs(maps_dir, exist_ok=True)
    js_files = sorted(f for f in os.listdir(js_dir)
                      if re.fullmatch(r"js_\d+\.js", f)) if os.path.isdir(js_dir) else []

    found = []          # (map_url, sources_count, has_content, bytes)
    endpoints = set()
    siblings = set()
    tried = skipped = neg_skipped = 0
    missing = load_missing(domain_dir) if use_cached else {}

    for jsf in js_files:
        js_path = os.path.join(js_dir, jsf)
        bundle_url = urls.get(jsf)
        murl = map_url_for(bundle_url, js_path)
        if not murl:
            skipped += 1
            print(f"SKIP {jsf}: no bundle URL and no sourceMappingURL")
            continue
        tried += 1
        out_path = os.path.join(maps_dir, jsf[:-3] + ".map")
        # Negative cache: with --use-cached, a map that failed for this
        # exact bundle (same SHA-256) is not re-fetched until the bundle
        # itself changes.
        bsha = sha256_file(js_path) if use_cached else None
        if use_cached and bsha and (jsf, bsha, murl) in missing:
            neg_skipped += 1
            print(f"MAP {jsf}: still missing (cached negative, {missing[(jsf, bsha, murl)]}) {murl}")
            continue
        cached = False
        if use_cached and os.path.exists(out_path):
            try:
                with open(out_path, encoding="utf-8", errors="replace") as fh:
                    data = json.load(fh)
                if isinstance(data.get("sources"), list):
                    cached = True
                    print(f"MAP {jsf}: cached {murl}")
            except Exception:
                cached = False
        if not cached:
            code = fetch(murl, out_path, timeout=20)
            fetched = True
            print(f"MAP {jsf}: {code} {murl}")
            if code != "200":
                if os.path.exists(out_path):
                    os.remove(out_path)
                if use_cached and bsha:
                    missing[(jsf, bsha, murl)] = code
                time.sleep(sleep_s)
                continue
            size = os.path.getsize(out_path)
            if size > max_map_mb * 1024 * 1024:
                print(f"  too large ({size} B > {max_map_mb} MB), dropped")
                os.remove(out_path)
                time.sleep(sleep_s)
                continue
        else:
            size = os.path.getsize(out_path)
            fetched = False
        try:
            with open(out_path, encoding="utf-8", errors="replace") as fh:
                data = json.load(fh)
            sources = data.get("sources") or []
            content = data.get("sourcesContent") or []
        except Exception as exc:
            print(f"  not a valid sourcemap JSON ({exc}), dropped")
            os.remove(out_path)
            time.sleep(sleep_s)
            continue
        if not isinstance(sources, list):
            print("  no sources[] list, dropped")
            os.remove(out_path)
            time.sleep(sleep_s)
            continue
        has_content = bool(content)
        found.append((murl, len(sources), has_content, size))
        # A map that now succeeds clears its negative-cache entry.
        if use_cached and bsha:
            missing.pop((jsf, bsha, murl), None)
        text = ""
        if has_content:
            text = "\n".join(c for c in content if isinstance(c, str))
        else:
            text = "\n".join(s for s in sources if isinstance(s, str))
        mine_endpoints(text, endpoints, domain)
        # Sibling domains: any host named in sources/content that is not
        # the target domain or one of its subdomains. Recorded, never fetched.
        # Single-label hosts (no dot) are regex artefacts, not domains.
        for host in HOST_RE.findall(text):
            h = host.lower()
            if "." not in h:
                continue
            if h != domain and not h.endswith("." + domain):
                siblings.add(h)
        # Sleep only after a real network fetch — cached / negative-skipped
        # bundles cost no fetch and no sleep (keeps warm runs to seconds).
        if fetched:
            time.sleep(sleep_s)

    with open(os.path.join(domain_dir, "sourcemaps_found.txt"), "w") as fh:
        fh.write("# sourcemaps found — <map URL> <sources> <sourcesContent yes/no> <bytes>\n")
        for murl, n, hc, size in found:
            fh.write(f"{murl} {n} {'yes' if hc else 'no'} {size}\n")
    with open(os.path.join(domain_dir, "sourcemap_endpoints.txt"), "w") as fh:
        fh.write("# endpoints mined from ORIGINAL sourcemap sources (sourcesContent)\n")
        for e in sorted(endpoints):
            fh.write(e + "\n")
    with open(os.path.join(domain_dir, "sibling_domains.txt"), "w") as fh:
        fh.write("# hosts named inside sourcemaps that are NOT the target domain —\n")
        fh.write("# recorded only, NEVER followed (out of scope)\n")
        for h in sorted(siblings):
            fh.write(h + "\n")

    if use_cached:
        save_missing(domain_dir, missing)

    print(f"SOURCEMAPS: tried={tried} found={len(found)} "
          f"sources_total={sum(n for _, n, _, _ in found)} "
          f"endpoints={len(endpoints)} siblings={len(siblings)} skipped_no_url={skipped} "
          f"neg_cached_skip={neg_skipped}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
