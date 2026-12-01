# MERGE NOTE — wiring Step 1 v2 into the pipeline

**Date:** 2026-11-30/12-01 · **Files built:** `v2/step1/step1_v2.sh`, `v2/step1/step1_v2.md`
**Do NOT edit** `step1.sh`, `run_pipeline.sh`, `recon.yml` by hand — apply the
changes below, then run the pre-flight check in §4.

## 0. What step1_v2.sh is

A drop-in Step 1 driver. One arg = domain; optional `--skip-v1` re-runs only
the v2 additions against the existing `subs_*.txt`. It:

1. Runs v1 `step1.sh` (Step A, full refresh) unless `--skip-v1`.
2. `crt.name` → `crtname.json` / `crtname_new.txt` (+ DoH liveness split).
3. DoH record sweep TXT+MX+CAA+TLSA+SRV → `doh_records.json` /
   `doh_vendor_map.txt` (TXT strings are VERIFICATION TOKENS, never secrets).
4. GitHub code search via `tools/gh_api.py` v2 (`"<domain>"` + `"api.<domain>"`,
   7 s between queries, code-search 10/min) → `github_codesearch.json`.
5. subfinder v2.17.0 (pinned, SHA-256-verified) `-s crtname,subdomaincenter`.
6. urlfinder v0.0.3 (pinned, SHA-256-verified)
   `-s alienvault,commoncrawl,waybackarchive`.
7. Merges ALL new names into `subs_all.txt` / `subs_live.txt` /
   `subs_dead.txt` (DoH liveness for every new name; dead names RECORDED,
   never dropped) and writes `step1_v2_summary.txt`.

**VM fix (verified live, 2026-11-30):** ProjectDiscovery Go binaries IGNORE
the `https_proxy`/`HTTPS_PROXY` env vars — without an explicit proxy they
fail every source in ~3 ms with `tls: first record does not look like a TLS
handshake`. The script therefore builds a temporary per-run config file
(mode 0600, deleted after the run) containing the CURRENT `$https_proxy`
value and passes it with `-config`. The proxy token rotates, so it must be
read from the environment at run time — never hard-code it, never pass it on
a command line (argv is visible in `/proc`), never log it. On the GitHub
runner there is no egress proxy, so the script skips the proxy config when
`$https_proxy`/`$HTTPS_PROXY` is unset. The script also probes proxy
freshness (one curl to crt.name, expect 200) before the Go tools, and
retries each Go tool once if it returns empty — OTX/Common Crawl flap
through the VM proxy, and a retry returned 10–30 URLs where attempt 1
returned 0 (verified live 2026-11-30). A stale token in a long-running
shell surfaces as HTTP 407 from the proxy: re-run the driver in a fresh
shell if the probe is not 200. **Urlfinder union fix (2026-12-01 01:20):**
both urlfinder attempts ALWAYS run and the **UNION** is taken
(`sort -u` over both attempts); per-attempt counts are logged and
`urlfinder.log` is kept from the bigger attempt — first-non-empty-wins
lost data when attempt 1 was small-but-non-empty (60 vs 34,813 URLs
across identical runs). Subfinder keeps first-non-empty-wins +
retry-on-empty (closed name set, stable 52/144/58).

**Pinned versions + published SHA-256 (linux_amd64):**

| tool | version | sha256 |
|---|---|---|
| subfinder | v2.17.0 | `a39c3e5c7a26ef3c430915c4d6cbf7716a00f26769a75e9405aba796142eba37` |
| urlfinder | v0.0.3 | `655ea7378a0555149831dcc4c3f6aef34f3ce27eda0ce2f2721e2ca5526015d4` |

The script verifies the release-zip checksum before running either binary;
on mismatch it writes `<tool>_runner.txt` with the exact runner commands
and continues (no silent skip — the failure is logged).

## 1. `recon.yml` — Install tools step (add BEFORE the `pip install` lines)

```yaml
          # Step 1 v2 — PINNED subfinder + urlfinder (never @latest, never latest_asset)
          curl -sL --max-time 120 -o /tmp/subfinder.zip https://github.com/projectdiscovery/subfinder/releases/download/v2.17.0/subfinder_2.17.0_linux_amd64.zip
          curl -sL --max-time 120 -o /tmp/subfinder_checksums.txt https://github.com/projectdiscovery/subfinder/releases/download/v2.17.0/subfinder_2.17.0_checksums.txt
          curl -sL --max-time 120 -o /tmp/urlfinder.zip https://github.com/projectdiscovery/urlfinder/releases/download/v0.0.3/urlfinder_0.0.3_linux_amd64.zip
          curl -sL --max-time 120 -o /tmp/urlfinder_checksums.txt https://github.com/projectdiscovery/urlfinder/releases/download/v0.0.3/urlfinder_0.0.3_checksums.txt
          (cd /tmp && sha256sum -c subfinder_checksums.txt --ignore-missing && sha256sum -c urlfinder_checksums.txt --ignore-missing) || exit 1
          (cd ~/tools/bin && unzip -o -q /tmp/subfinder.zip subfinder && unzip -o -q /tmp/urlfinder.zip urlfinder && chmod +x subfinder urlfinder)
```

Also add the v2 driver + its tool dir to the checkout (it lives in the repo
under `v2/step1/` next to `step1.sh`): no workflow change needed beyond the
install block above — `run_pipeline.sh` calls it by relative path (see §2).
Keep the existing `which jsluice ffuf nuclei obscura` line and extend it:

```yaml
          which jsluice ffuf nuclei obscura subfinder urlfinder || true
```

## 2. `run_pipeline.sh` — replace the Step 1 block

Inside `run_domain()`, DELETE the whole Step 1 block — from the line

```bash
  # ---- Step 1: subdomains + historical URLs ----
```

through the line

```bash
  echo "LIVE: $(wc -l < subs_live.txt) DEAD: $(wc -l < subs_dead.txt)" | tee -a step.log
```

(inclusive: the 11 `get` calls, the subdomain extraction, and the DoH
liveness loop) — and replace it with:

```bash
  # ---- Step 1 (v2): subdomains + historical URLs + crt.name + DoH sweep
  #      + GitHub code search + subfinder + urlfinder ----
  # step1_v2.sh runs the v1 sources itself (Step A), then the v2 additions,
  # and merges everything into subs_all/live/dead in this directory.
  # It probes proxy freshness before the Go tools; urlfinder runs BOTH
  # attempts and takes the UNION (OTX/Common Crawl flap through the VM
  # proxy: 60 vs 34,813 URLs across identical runs); subfinder retries
  # once if it returns empty.
  # STEP1_V2_DIR points at the pinned binaries + checksums (installed by recon.yml).
  STEP1_V2_DIR="$GITHUB_WORKSPACE/v2/step1" \
  STEP1_V2_WORKDIR="$PWD" \
    bash "$GITHUB_WORKSPACE/v2/step1/step1_v2.sh" "$D" | tee -a step.log
```

Notes:

- `step1_v2.sh` honours `STEP1_V2_DIR` (default
  `~/workspace/documents/best-way-pipeline/v2/step1`) for the subfinder /
  urlfinder binaries + checksum files, `STEP1_V2_WORKDIR` (default
  `~/workspace/documents/best-way-pipeline/<domain>`) for all outputs, and
  `GH_API` (default `tools/gh_api.py` relative to the pipeline root) for the
  GitHub helper. On the runner, `GH_API` must point at a checked-in copy of
  `tools/gh_api.py` — that helper needs the `custom.github` credential
  surrogate, which only exists on the VM; **on the runner, GitHub code search
  must use the workflow's built-in `GITHUB_TOKEN` instead** (see §3). If no
  token path is wired, the script logs `BLOCKED` for that section and
  continues — do not ship that state; wire §3 first.
- `step1_v2.sh` writes its own `step1_v2.log` and `step1_v2_summary.txt`
  next to `step.log`; the per-domain `index.md` (Step 5) should gain the
  Step-1-v2 rows from `step1_v2_summary.txt` (crt.name / GitHub / subfinder /
  urlfinder new+live+dead, DoH vendor map) — see `step1_v2.md` for the
  table format.
- Runtime impact: +~2–4 min/domain on the runner (urlfinder's Wayback
  source can take ~60 s to time out; the other sources are seconds).
  No new secrets, no signups, no card, no API keys.

## 3. GitHub code search on the runner (REQUIRED before first runner run)

`tools/gh_api.py` v2 authenticates via the VM-only `custom.github`
surrogate — it cannot run on the runner. Wire the runner path one of:

- **(a, preferred)** In `recon.yml`, export the workflow token and point
  the script at a token-aware wrapper: add to the `Run pipeline` step
  `GH_API="$GITHUB_WORKSPACE/v2/step1/gh_api_token.sh"` where
  `gh_api_token.sh` is a thin wrapper that calls
  `curl -s -H "Authorization: Bearer $GITHUB_TOKEN"
  -H "Accept: application/vnd.github+json" https://api.github.com$PATH`
  with the same `METHOD /path` CLI as `gh_api.py` (status on stderr as
  `STATUS:<code>`, body on stdout). `GITHUB_TOKEN` is already present in
  every workflow run — no secret to create. Code search rate limit on the
  workflow token: 10/min — the script already sleeps 7 s between its
  2 queries/domain, so no change needed.
- **(b)** Skip GitHub code search on the runner and run it VM-side only
  (`step1_v2.sh --skip-v1` on the VM after the runner run, then merge).
  Only if (a) is not done — record the gap in the RUN_REPORT, do not
  silently drop the section.

## 4. Pre-flight check (run before dispatching the wired pipeline)

```bash
bash -n v2/step1/step1_v2.sh && bash -n run_pipeline.sh && echo SYNTAX-OK
STEP1_V2_WORKDIR=/tmp/step1v2-dryrun bash v2/step1/step1_v2.sh tbsnews.net --skip-v1
# expect: crt.name 200, DoH sweep 5/5 types, GitHub totals > 0,
# subfinder + urlfinder raw files non-empty, step1_v2_summary.txt present
```

Then dispatch one domain on the runner, confirm the same files land in
`results/<domain>/`, and only then run all three domains.
