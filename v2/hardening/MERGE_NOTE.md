# MERGE NOTE — how to swap the v2 hardening files in

Do NOT edit `recon.yml` or `tools/install_tools.sh` in place — the new files
live in `~/workspace/documents/best-way-pipeline/v2/hardening/` and are
swapped in by copy + commit, so the old files stay recoverable in git history.

## 1. Copy the new files into the repo

From the repo root (`https://github.com/yesit6690000-crypto/recon-pipeline`,
local copy at `~/workspace/documents/best-way-pipeline/` — note: the local
copy is a working copy, commit/push from wherever the repo is actually
cloned):

```bash
cd <repo-root>
cp ~/workspace/documents/best-way-pipeline/v2/hardening/install_tools_v2.sh tools/install_tools_v2.sh
cp ~/workspace/documents/best-way-pipeline/v2/hardening/checksums_v2.txt tools/checksums_v2.txt
cp ~/workspace/documents/best-way-pipeline/v2/hardening/recon_v2.yml .github/workflows/recon_v2.yml
cp ~/workspace/documents/best-way-pipeline/v2/hardening/PINNING_REPORT.md docs/PINNING_REPORT.md
# (create docs/ first if it does not exist: mkdir -p docs)
chmod +x tools/install_tools_v2.sh
```

File map (new file → repo destination):

| New file (hardening/) | Repo destination | Replaces |
|---|---|---|
| `install_tools_v2.sh` | `tools/install_tools_v2.sh` | `tools/install_tools.sh` (old file kept, unused — see §4) |
| `checksums_v2.txt` | `tools/checksums_v2.txt` | — (new; the installer embeds the same hashes) |
| `recon_v2.yml` | `.github/workflows/recon_v2.yml` | `.github/workflows/recon.yml` (v1 workflow) |
| `PINNING_REPORT.md` | `docs/PINNING_REPORT.md` | — (new doc) |

## 2. Verify before merging

```bash
bash -n tools/install_tools_v2.sh && echo "syntax OK"
# Optional: confirm the checksums file parses (needs the assets downloaded;
# the installer does this itself at run time, so this is only a format check)
grep -v '^#' tools/checksums_v2.txt | awk '{print length($1), $2}'
#   every hash must be 64 hex chars
```

## 3. Dry-run the installer once (REQUIRED before trusting v2)

The script was syntax-checked but NOT fully executed in this task
(~250 MB of downloads). Run it once on a disposable runner/VM first:

```bash
# On a GitHub Actions runner: trigger the new workflow manually
# (workflow_dispatch on recon_v2.yml) and watch the "Install tools" step.
# Or locally/VM (uses a scratch bin dir, does not touch ~/tools/bin):
INSTALL_BIN=/tmp/tools-v2-test bash tools/install_tools_v2.sh
ls /tmp/tools-v2-test
```

If any step fails, the script exits non-zero with `INSTALL_V2 FAIL: ...`
— fix the pin/hash, do NOT add `|| true`.

## 4. Retire v1 (only after the v2 dry run passes)

```bash
# Keep the old files in git history; remove them from the live workflow:
git rm .github/workflows/recon.yml tools/install_tools.sh
# If the repo keeps the v1 workflow file for reference instead, rename it:
#   git mv .github/workflows/recon.yml .github/workflows/recon_v1.yml.disabled
git add .github/workflows/recon_v2.yml tools/install_tools_v2.sh tools/checksums_v2.txt docs/PINNING_REPORT.md
git commit -m "Pipeline v2 hardening: pin all tools + SHA-256 verify (CVE-2026-28353)

- Go 1.26.11; jsluice/scriptlens/jshound pinned by commit SHA
- ffuf 2.3.0, nuclei 3.11.1, katana 1.8.0, httpx 1.12.0, subfinder 2.17.0,
  urlfinder 0.0.3, obscura 0.2.7, Betterleaks 1.10.1, Trivy 0.69.3, VulnAPI 0.11.0
- pip: api-to-tools==0.14.0, harspec==0.1.0, checkov==3.4.12, mcp<2
- workflow: per-domain matrix + egress-log step; no pull_request_target"
git push
```

## 5. What changes at run time (for the operator)

- One workflow run now spawns **3 matrix jobs** (one per domain) instead of
  1 job doing all 3 — artifact names become `recon-results-<domain>`.
  `run_pipeline.sh` accepts a single domain (it loops over `"$@"`), so no
  change to it is needed.
- Each job logs its egress IP first (`curl ipconfig.io/json`) — the
  "fresh IP" claim is now a per-run record in the job log.
- `run_pipeline.sh` itself is UNCHANGED by this task. The v2 pipeline
  steps (source-map harvest, jshound, secret voters, VulnAPI discover)
  from HARDCORE_ALT_REPORT.md are a separate change, not included here.
- **Do not run the v2 workflow against the 3 news targets until the
  dry-run install passes** — a failed install must fail the run, not
  silently produce an empty result set.

## 6. Rollback

If v2 breaks, re-enable the v1 workflow (it stays in git history):
`git checkout HEAD~1 -- .github/workflows/recon.yml` (or un-rename the
`.disabled` file) and re-dispatch it. The v1 installer is unpinned, so
treat rollback as temporary and re-pin before the next scheduled run.
