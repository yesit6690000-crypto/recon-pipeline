# MERGE NOTE — wiring Step 2 v2 (LAYERED) into the v1 pipeline

**Do NOT edit by hand without reading this. No v1 file was changed by the
Step 2 build; all new code lives in `v2/step2/`.** The repo also needs the
new directory committed (`v2/step2/` — scripts + the three pinned
checksum files). `recon.yml` needs install additions (jshound + Go) —
see §3.

## 0. What the layered driver does (one paragraph)

`step2_v2.sh <domain-dir>` runs Phase A (hash-skip → sourcemap harvest
`--use-cached` → fast sweep: jsluice + grep + GoLinkfinderEVO +
URLFinder), Phase B (jshound per-bundle in parallel `-P 4` runner /
`-P 2` VM, `timeout 600` each, PLUS secret voters in parallel on the
same changed set), Phase C (merge `endpoints_merged.txt`, update the
hash store). Unchanged bundles are recorded as SKIPPED-UNCHANGED and
never re-analysed; their previous outputs (`jshound/per_bundle/<b>/`,
`sweep/` fragments) are reused. A bundle that fails analysis is
EXCLUDED from the new hash store so the next run retries it — never
shipped as PENDING.

## 1. `run_pipeline.sh` (runner path — the one that matters)

Inside `run_domain()`, the Step 2 download loop and the jsluice/grep calls
are interleaved in one `while` loop (lines 84–97). Split them:

**a) Lines 91–95 — DELETE the jsluice + grep lines from inside the loop**
(the download loop then only downloads; the driver re-runs the fast
sweep itself with the identical commands):

```diff
     [ "$code" = "200" ] || continue
-    if command -v jsluice >/dev/null 2>&1; then
-      { echo "### $u"; jsluice urls "$f" 2>/dev/null || true; jsluice secrets "$f" 2>/dev/null || true; } >> jsluice_endpoints.txt
-    fi
-    # cheap pattern grep fallback (always runs)
-    grep -oE '(https?://[a-zA-Z0-9./_-]+)?/(api|v1|v2|v3|graphql|json|rest)[a-zA-Z0-9./_?=&-]*' "$f" 2>/dev/null | sort -u >> js_grep_endpoints.txt || true
     sleep 1
   done < js_urls_clean.txt
```

**b) Line 83 — the `: > jsluice_endpoints.txt; ...` init line can stay**
(the driver truncates and rewrites its own outputs anyway).

**c) After line 98 (`sort -u -o js_grep_endpoints.txt ...`), INSERT the
driver call, before the `# ScriptLens` block (line 99):**

```bash
  # ---- Step 2 v2 layered (see v2/step2/) ----
  # Phase A hash-skip + sourcemaps + fast sweep; Phase B parallel jshound
  # + secret voters on changed bundles only; Phase C merge + hash store.
  bash "v2/step2/step2_v2.sh" "$W" >> step.log 2>&1 || echo "STEP2 v2 driver failed (see step2_v2.log)" >> step.log
```

`$W` is `results/<domain>` and the driver `cd`s into it; it works
standalone with any domain dir that has `js/js_*.js` + `js_urls_clean.txt`.

**d) Step 5 index (lines 141–172) — OPTIONAL, add after the
`### JS pattern-grep endpoints:` block (lines 165–166):**

```bash
    echo "### Step 2 v2 layered summary:"
    grep -E '^(HASH-SKIP|SOURCEMAPS|FAST SWEEP|JSHOUND|SECRET VOTES|MERGED)' step2_v2.log 2>/dev/null || echo none
    echo
    echo "### Merged endpoints (all engines, deduped):"
    cat endpoints_merged.txt 2>/dev/null || echo none
    echo
    echo "### Source-map harvest:"
    cat sourcemaps_found.txt 2>/dev/null || echo none
    echo
    echo "### jshound endpoints (openapi.json in jshound/):"
    cat jshound/endpoints.txt 2>/dev/null || echo none
    echo
    echo "### Secret votes:"
    cat secret_votes.md 2>/dev/null || echo none
    echo
```

**e) Hash-store persistence (REQUIRED for warm runs — pick ONE):**

Option 1 — commit the store (recommended, small text files):
```bash
git add results/*/js_hashes.txt   # one line per bundle; commit after each run
```
The driver reads `results/<domain>/js_hashes.txt` at the start of the
next run, so unchanged bundles are skipped. The repo already ships the
domain dirs; adding the hash files is one `git add` per run.

Option 2 — carry the previous artifact (no repo commits):
in `recon.yml`, before the Run pipeline step, add a step that downloads
the previous run's `recon-results` artifact and copies the stored
`js_hashes.txt` files into `results/<domain>/`:
```yaml
      - name: Restore hash stores
        uses: actions/download-artifact@v4
        with:
          name: recon-results
          path: prev-results/
        continue-on-error: true
      - name: Seed hash stores
        run: |
          for d in tbsnews.net prothomalo.com bd-pratidin.com; do
            mkdir -p "results/$d"
            cp "prev-results/$d/js_hashes.txt" "results/$d/js_hashes.txt" 2>/dev/null || true
          done
```
Without either option, every runner run is a COLD run (all bundles new)
— correct, just slower. The driver still completes fully; nothing is
skipped silently.

## 2. `step24.sh` (VM path — same change, different line numbers)

**a) Lines 55–57 — DELETE the jsluice + grep lines from inside the loop**
(lines 48–59), same as §1a. Keep the download + `sleep 1`.

**b) After line 60 (`sort -u -o js_grep_endpoints.txt ...`), INSERT, before
the `: > scriptlens_out.txt` block (line 63):**

```bash
  # ---- Step 2 v2 layered (see v2/step2/) ----
  bash "$P/v2/step2/step2_v2.sh" "$W" | tee -a step24.log || echo "STEP2 v2 driver failed (see step2_v2.log)" | tee -a step24.log
```

(`$P` and `$W` are already defined in `step24.sh`: `$P` =
`~/workspace/documents/best-way-pipeline`, `$W` = `$P/<domain>`.)
On the VM the hash store persists naturally (same domain dirs on disk),
so VM runs are warm after the first run with no extra step.

**c) Step 5 index (lines ~125–145) — OPTIONAL, same sections as §1d.**

## 3. `recon.yml` (runner install — REQUIRED)

In the `Install tools` step, after the `pip install --quiet 'mcp<2' ...`
line, ADD:

```yaml
          python3 -m venv ~/tools/jshound-venv
          ~/tools/jshound-venv/bin/pip install --quiet "git+https://github.com/AmbitSecurity/jshound@f34f9c5dcfa0f30816a66881ea9a8d8573c24f05" || true
          # Go (for the GoLinkfinderEVO build inside fast_sweep.sh)
          curl -sL --max-time 180 -o /tmp/go.tgz "https://go.dev/dl/go1.23.5.linux-amd64.tar.gz" && tar -C /tmp -xzf /tmp/go.tgz
          export PATH="/tmp/go/bin:$PATH"
```

Notes:
- The jshound install is `|| true` on purpose: if it fails, the driver
  still runs the fast sweep + sourcemaps + secret voters and fails the
  run loudly (exit 1) instead of shipping a PENDING result — fix the
  install, do not ship around it.
- Betterleaks + Trivy + URLFinder need NO install step: their scripts
  download the pinned release tarballs themselves (GitHub releases,
  public, free) and SHA-256-verify them before running. First run
  downloads ~61 MB into `tools/v2-bin/` (cached afterwards). The
  GoLinkfinderEVO build also runs inside `fast_sweep.sh` (pinned commit
  `6b7d161a`, cached binary + `.commit` marker afterwards).
- Go 1.23.5 is already the version `recon.yml` installs for jsluice —
  reuse the same download; do not add a second Go.
- `recon.yml` timeout is 240 min; Step 2 v2 layered adds ~10–15 min
  per domain on a COLD run (mostly the one-time sourcemap fetch) and
  ~1–2 min on a WARM run.
- Supply-chain note: `recon.yml` currently uses `go install ...@latest`
  and unpinned `latest_asset` downloads. The v2 design calls for pinning
  those too — out of scope for this Step 2 change; do not mix it in.

## 4. What NOT to change

- `step1.sh`, `run_pipeline.sh` Step 1/3/4/5 logic, `recon.yml` triggers.
- Do NOT remove jsluice anywhere — it is the fast cross-check and the
  first secret voter. The layered driver runs it in the fast sweep.
- Do NOT point anything at sibling domains found in sourcemaps
  (`sibling_domains.txt` is record-only).
- Do NOT parallelise curls/downloads: `xargs -P` in this design applies
  ONLY to local CPU work (jshound on downloaded files). URLFinder runs
  `-t 1` and the sourcemap harvest stays sequential with sleep 1.
