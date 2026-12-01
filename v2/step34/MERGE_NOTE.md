# MERGE_NOTE — wiring v2 Steps 3–4 into the v1 pipeline

New files (all under `~/workspace/documents/best-way-pipeline/v2/step34/`):
`vulnapi_discover.sh`, `robots_mine.sh`, `twopass_verify.sh`,
`favicon_hash.py`, `checkov_spec.sh`, `graphql_retry_note.md` (doc only),
`step34_v2.sh` (driver), `checksums.txt`, `tools/` (pinned VulnAPI v0.11.0
binary + tarball + official checksums).

Do NOT edit by hand-copying: the v2 files live in `v2/step34/`; the merge
below only adds CALLS to them. Nothing in v1 is deleted.

## 1. `run_pipeline.sh` (runner) — Step 3 + Step 4

Anchor (Step 3 block, starts with):
```
  # ---- Step 3: API spec probes (deterministic curl) + api-to-tools best effort ----
```
Insert AFTER the whole Step 3 block (after the `fi` closing the
api-to-tools `if`, before the `# ---- Step 4:` comment):
```bash
  # ---- Step 3 (v2): VulnAPI discover + robots mining + spec audit ----
  # Primary spec discovery replaces ad-hoc probing; the v1 probe loop above stays.
  bash "$GITHUB_WORKSPACE/v2/step34/vulnapi_discover.sh" "$W" || echo "v2 step3 discover BLOCKED" | tee -a step.log
  bash "$GITHUB_WORKSPACE/v2/step34/robots_mine.sh" "$W" || echo "v2 robots BLOCKED" | tee -a step.log
  bash "$GITHUB_WORKSPACE/v2/step34/checkov_spec.sh" "$W" || echo "v2 checkov BLOCKED" | tee -a step.log
```
Note: on the runner `$W` is `results/<domain>` (relative); the v2 scripts
accept a relative or absolute domain dir. `vulnapi_discover.sh` resolves its
own `tools/` dir from its script path, so it works from any cwd. The
`$GITHUB_WORKSPACE` prefix assumes the v2 tree is checked into the same repo
under `v2/step34/`; adjust the prefix if the repo layout differs.

Anchor (Step 4 block, starts with):
```
  # ---- Step 4: verify ONLY the confirmed surface (curl + Nuclei) ----
```
Insert AFTER the nuclei `fi` block, before the `# ---- Step 5:` comment:
```bash
  # ---- Step 4 (v2): two-pass verification + favicon hash pivot ----
  bash "$GITHUB_WORKSPACE/v2/step34/twopass_verify.sh" "$W" || echo "v2 twopass BLOCKED" | tee -a step.log
  python3 "$GITHUB_WORKSPACE/v2/step34/favicon_hash.py" "$W" || echo "v2 favicon BLOCKED" | tee -a step.log
  # GraphQL introspection retry: RUNNER ONLY, per v2/step34/graphql_retry_note.md
  # (VM result was INCONCLUSIVE — POST timed out twice while GETs worked).
```
Also extend the Step 5 index block (after the `### Nuclei findings:` section,
before the closing `} > index.md`) with:
```bash
    echo
    echo "### VulnAPI discover:"
    cat vulnapi_discover.txt
    echo
    echo "### Robots.txt leads:"
    cat robots_leads.txt
    echo
    echo "### Two-pass verified endpoints:"
    cat verified_endpoints.txt
    echo
    echo "### Two-pass unverified endpoints:"
    cat unverified_endpoints.txt
    echo
    echo "### Favicon hashes:"
    cat favicon_hashes.txt
    echo
    echo "### Checkov spec audit:"
    cat checkov_spec_out.txt
```

## 2. `step24.sh` (VM) — same calls, VM paths

Anchor: the `# ---- Step 3: API spec probes + api-to-tools ----` block.
Insert after it (before the `echo "harspec: skipped ..."` line):
```bash
  bash "$P/v2/step34/vulnapi_discover.sh" "$W" || echo "v2 step3 discover BLOCKED" | tee -a step24.log
  bash "$P/v2/step34/robots_mine.sh" "$W" || echo "v2 robots BLOCKED" | tee -a step24.log
  bash "$P/v2/step34/checkov_spec.sh" "$W" || echo "v2 checkov BLOCKED" | tee -a step24.log
```
Anchor: the ffuf block at the end of Step 4 (after the `fi` closing
`else echo "ffuf not installed" >> ffuf_out.txt; fi`). Insert after it:
```bash
  bash "$P/v2/step34/twopass_verify.sh" "$W" || echo "v2 twopass BLOCKED" | tee -a step24.log
  python3 "$P/v2/step34/favicon_hash.py" "$W" || echo "v2 favicon BLOCKED" | tee -a step24.log
```
Extend the Step 5 index block (after the `### Nuclei findings:` section)
with the same six v2 sections listed for `run_pipeline.sh` above
(`vulnapi_discover.txt`, `robots_leads.txt`, `verified_endpoints.txt`,
`unverified_endpoints.txt`, `favicon_hashes.txt`, `checkov_spec_out.txt`).
Note: `step24.sh` runs with `cd "$W"` inside `run_domain`, and `$P` is the
pipeline root — the v2 calls above use absolute `$P/v2/step34/...` paths,
so they work from any cwd.

## 3. `recon.yml` (GitHub Actions workflow) — supply-chain pinning

- Check the `v2/step34/` tree into the repo (it contains the pinned
  VulnAPI binary + tarball + checksums; ~40 MB — if repo size is a concern,
  keep only `tools/vulnapi_checksums.txt` + `tools/checksums.txt` in the
  repo and let `vulnapi_discover.sh` download + verify the tarball at
  runtime; it already does this when the binary is absent).
- Add a step before the pipeline run that verifies the pinned binary:
```yaml
      - name: Verify pinned VulnAPI checksum
        run: |
          test -x v2/step34/tools/vulnapi || bash -c 'cd v2/step34 && bash vulnapi_discover.sh --help || true'
          sha256sum -c v2/step34/checksums.txt
```
  (Simpler alternative: the verify happens inside `vulnapi_discover.sh`
  itself on every run — the workflow step above is a belt-and-braces
  pre-check only; either is sufficient, both is fine.)
- No new secrets, no new permissions, no new runner labels. The v2 steps
  are GET-only (plus the single documented GraphQL introspection POST,
  runner-side only, per `graphql_retry_note.md` — not wired into any
  script; run it by hand on the runner when ready).
- `favicon_hash.py` needs only Python 3 stdlib (pure-Python MurmurHash3
  fallback); no pip install step required. `checkov_spec.sh` installs
  pinned `checkov==3.4.12` only when a spec actually exists (none exists
  today, so the install path is dormant).

## 4. What is deliberately NOT wired in

- `graphql_retry_note.md`: documentation only — run its commands by hand
  on the runner; do not add the POST to any script.
- Shodan favicon search: key-gated — `favicon_hash.py` records only the
  `http.favicon.hash:<n>` query strings; no Shodan call is made.
- `checkov_spec.sh` install branch: VERIFIED end-to-end 2026-12-01 (see §5).

## 5. Fixes applied 2026-12-01 during live testing (all verified)

1. **HTTP-code logging bug (fixed in `vulnapi_discover.sh`, `robots_mine.sh`,
   `twopass_verify.sh`):** the idiom `code=$(curl -w '%{http_code}' ... ||
   echo 000)` double-counted on failures — curl prints `000` itself via
   `-w` on a dead connection AND exits non-zero, so `echo 000` appended a
   second `000` (`000000`); on a 403 with a reset connection it printed
   `403000`. 13 mangled lines in the first-run logs. Fix: `|| true` +
   `code=${code:-000}`. Verified live: `200 / 403 / 000 / 000` clean, and
   BD `robots_mine.sh` re-run shows `301, 404, 000, 404, 000, 403, 403,
   403`. Verdicts were NEVER affected (only `200` passes the checks, and
   `200` was never mangled) — logs only.
2. **Checkov framework name (fixed in `checkov_spec.sh`):** the design
   doc's `--framework openapi3` is REJECTED by checkov 3.4.12
   (`Invalid frameworks specified: openapi3`); the valid value is
   `--framework openapi`. Fixed and re-tested.
3. **Checkov install path (fixed in `checkov_spec.sh`):** `pip install
   --user` is BLOCKED on this VM by PEP 668 (externally-managed
   environment). The wrapper now creates a dedicated venv at
   `v2/step34/tools/checkov-venv/` and installs pinned `checkov==3.4.12`
   there (263 MB, installed 2026-12-01). End-to-end test on a scratch
   fixture spec in `/tmp/checkov_e2e/`: real audit, Passed 2 / Failed 3
   (CKV_OPENAPI_4, CKV_OPENAPI_5, CKV_OPENAPI_21). The fixture was a
   test file in /tmp only — NOT a target spec, never placed in a domain dir.
4. **Favicon hash conventions (fixed in `favicon_hash.py`):** the round-4
   "expected" numbers are mmh3 of the RAW favicon bytes, while Shodan's
   documented method is mmh3 of the BASE64 bytes. The script now records
   BOTH (`mmh3_b64` + `mmh3_raw`) and checks the raw value against the
   expected numbers. Pure-Python MurmurHash3 validated byte-identical
   against real `mmh3==5.3.1` (empty=0, foo=-156908512, TBS favicon match).
5. **Log duplication (fixed in `step34_v2.sh`):** the driver used to
   redirect step output into the log AND the steps tee'd into it — every
   line appeared twice. Driver no longer redirects; steps tee themselves.

## 6. Merge status (verified 2026-12-01)

The v2 calls ARE merged: `run_pipeline.sh:130-133,149-151` (+ index
sections) and `step24.sh:90-92,114-115` (+ index sections) call the v2
scripts. No further edit needed. The merged calls are the same invocations
tested live via `step34_v2.sh` on all 3 domains.
