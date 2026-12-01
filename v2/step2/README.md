# Step 2 v2 — JS / endpoints / secrets (pipeline v2, LAYERED fast pipeline)

`step2_v2.sh` is the single drop-in driver (arg = domain dir). It runs in
three phases; slow work runs only on new/changed bundles, everything else
is reused from the previous run.

## Phase A — fast (seconds on a warm run)

1. **Hash-skip** — SHA-256 every bundle, compare with the hash store
   `js_hashes.txt` (persists in the domain dir). Unchanged bundles are
   recorded in `skipped_unchanged.txt` and NOT re-analysed; only
   new/changed bundles go into `js_changed.txt`.
2. **Source-map harvest** (`sourcemap_harvest.py --use-cached`) on every
   bundle — cached maps are reused, only new bundles' maps are fetched.
   Prothom Alo: 13 maps (app map: 674 sources). TBS: 0 first-party maps.
   Sibling domains recorded only, never followed.
3. **Fast sweep** (`fast_sweep.sh`) — jsluice urls + pattern grep +
   GoLinkfinderEVO (local files) + URLFinder (bundle's own URL, `-t 1`
   sequential, `-m 1`). Results persist per bundle in `sweep/`
   fragments, so unchanged bundles are never re-swept.

## Phase B — deep (changed bundles only, parallel)

- **jshound** (`jshound_run.sh --per-bundle`) — one run per bundle, each
  under a hard `timeout 600`, in parallel via `xargs -P` (2 on the VM,
  4 on the GitHub runner — the VM has a 1.5-CPU quota, so -P 8 thrashes
  and is slower; measured: -P 2 = 173 s vs -P 8 = 360 s for the same
  34 bundles). Parallelism is LOCAL CPU work on
  already-downloaded files only — every curl/download stays sequential.
  Outputs live in `jshound/per_bundle/<bundle>/` and are REUSED for
  unchanged bundles; the merged `openapi.json` covers all bundles.
  Standing order: jshound must COMPLETE on every shortlisted bundle —
  a bundle with no output fails the run loudly, never ships PENDING.
- **Secret voters** (`secret_voters.sh`, same changed set) run IN
  PARALLEL with Phase B: jsluice `secrets` + Betterleaks v1.10.1 +
  Trivy v0.69.3 `fs --scanners secret` → `secret_votes.md`. Both
  binaries are SHA-256 verified against the pinned checksum files
  shipped here before running; a failed checksum BLOCKS that engine.
  Betterleaks `generic-password` UI-label false positives are filtered.

## Phase C — merge

`endpoints_merged.txt` (dedupe across all six engines), `openapi.json`,
`secret_votes.md`, sourcemap inventory, hash-store update. Bundles whose
analysis FAILED are EXCLUDED from the new hash store, so the next run
retries them instead of marking them unchanged.

## Measured timings (VM, Prothom Alo, 34 bundles — 2026-12-01)

| Run | Phase A | Phase B (jshound) | Total |
|---|---|---|---|
| Old sequential design | harvest ~330 s (cold fetch) | whole-dir 354 s | ~13 min |
| Layered, COLD (all 34 new) | hash 0 s + harvest 183 s + sweep 109 s | 173 s (-P 2, 34 bundles, 15 openapi paths) | **465 s (7m45s)** |
| Layered, WARM (0 changed) | hash 1 s + harvest 0 s + sweep 0 s | skipped (0 s, reused) | **4 s** |
| Layered, WARM before negative-cache fix | harvest 143 s (re-fetched 21 dead maps) | 4 s | 148 s |

Notes: `-P 8` on this 1.5-CPU VM measured 360 s for the same 34 bundles
— no faster than sequential (354 s); `-P 2` measured 173 s, i.e. the
parallelism correction halved Phase B. Hash-skip is the primary speedup
(465 s → 4 s warm). Cold-run costs are one-time fetches (sourcemaps,
URLFinder) plus jshound; warm runs reuse everything. Merged endpoints
on the cold run: 840 lines total, 164 of them API-like (`/api/`, `/v1`,
`graphql`) — the rest are jsluice's broad raw URLs (CDN, images, share
links). Secret vote on the cold run: jsluice 0 / Betterleaks 0 (raw 1,
the known "Please enter password" UI-label FP, filtered) / Trivy 0.

Second data point — **TBS, 39 bundles, layered COLD: 484 s total**
(hash 0 s, harvest 295 s, sweep 143 s, jshound -P 2 45 s for 39/39,
4 endpoints / 4 paths — the same 4 third-party endpoints as the
whole-dir run; voters 0/0/0, 39/39 scanned; merged 195). Cold totals
are dominated by one-time sequential fetches (sourcemap retries +
URLFinder re-fetching bundle URLs); the old sequential TBS driver took
8m40s for the same corpus, and the layered warm run is seconds.

## Usage

```bash
# standalone (VM test corpora)
bash v2/step2/step2_v2.sh ~/workspace/documents/best-way-pipeline/prothomalo.com
bash v2/step2/step2_v2.sh ~/workspace/documents/best-way-pipeline/tbsnews.net --fast

# individual engines
python3 v2/step2/sourcemap_harvest.py <domain-dir> [--use-cached]
bash v2/step2/fast_sweep.sh <domain-dir> [changed-list-file]
bash v2/step2/jshound_run.sh <domain-dir> [--per-bundle] [--bundles <file>] [--parallel N]
bash v2/step2/secret_voters.sh <domain-dir> [bundle-list-file]
```

Wiring into `run_pipeline.sh` / `step24.sh`: see `MERGE_NOTE.md`.

## Hash-store persistence (runner)

`js_hashes.txt` lives in the domain dir (`results/<domain>/` on the
runner). A fresh checkout has no store, so the first run after a clone
treats everything as new. To get warm runs on the runner, EITHER commit
`results/<domain>/js_hashes.txt` to the repo (it is small, one line per
bundle — recommended), OR download the previous run's `recon-results`
artifact at job start and copy the stored `js_hashes.txt` files into
place (see `MERGE_NOTE.md` §3 for both snippets).

## Rules (hard, inherited)

Free only, no signups, no card. PASSIVE ONLY — fetches only URLs the
site itself serves (JS bundles + their `.map` files + the bundle URLs
URLFinder re-reads). Sequential curls, sleep 1 between fetches. Verify
every release checksum before running a binary (Betterleaks, Trivy,
URLFinder) or pin the exact source commit (jshound, GoLinkfinderEVO).
Never run AI pentest agents or active exploitation. A step that fails
is fixed properly (retry, split batches, change approach) — never
abandoned, never shipped as PENDING.
