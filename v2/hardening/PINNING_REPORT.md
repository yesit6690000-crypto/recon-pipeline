# PINNING REPORT — pipeline v2 hardening (supply-chain pinning)

Date: 2026-12-01 (verified 2026-11-30 evening Dhaka) · Author: hardening subagent
Context: Trivy supply-chain hijack lesson (CVE-2026-28353, CVSS 10.0 — a PAT was
stolen, 178 Trivy releases deleted, OpenVSX poisoned). Rule applied: pin EVERY
tool to an exact version/commit, verify SHA-256 where upstream publishes one,
never install from OpenVSX or mirrors, never `go install @latest`.
Scope: installer + workflow files ONLY. No tool was run against the 3 news
targets in this task. Free routes only, no signups.

## Summary counts

- **17 items pinned** (1 Go toolchain + 16 tools) — 0 left unpinned.
- **10 with SHA-256 verified** against the official release checksums file
  (Go + ffuf, nuclei, katana, httpx, subfinder, urlfinder, Betterleaks,
  Trivy, VulnAPI). The installer embeds each hash AND cross-checks it
  against the upstream checksums file at install time.
- **3 PyPI wheels with SHA-256 recorded** (api-to-tools, harspec, checkov —
  pip verifies TLS + exact `==` pin; full wheel hashes in checksums_v2.txt).
- **1 with NO published checksum: obscura** (upstream publishes no checksums
  file for any release — recorded, not invented).
- **3 pinned by commit SHA, no checksum exists by nature** (jsluice,
  scriptlens, jshound — git-only tools; installer verifies `git rev-parse`).

## Per-tool table

| Tool | Pinned version | Source (official only) | Checksum status |
|---|---|---|---|
| Go toolchain | **go1.26.11** | https://go.dev/dl/go1.26.11.linux-amd64.tar.gz | ✅ verified `9849f4e0…710ec` |
| jsluice | commit `0ddfab15…e7e4` (HEAD 2024-01-10) | https://github.com/BishopFox/jsluice (no releases — build from source) | N/A — commit SHA is the pin; `rev-parse` verified by installer (go install `@<sha>`) |
| ffuf | v2.3.0 | https://github.com/ffuf/ffuf/releases/tag/v2.3.0 | ✅ verified `b2a3c725…975ceb` |
| nuclei | v3.11.1 | https://github.com/projectdiscovery/nuclei/releases/tag/v3.11.1 | ✅ verified `ea63d4ae…835ab6` |
| katana | v1.8.0 | https://github.com/projectdiscovery/katana/releases/tag/v1.8.0 | ✅ verified `cb027ae9…309d2` (checksums file is `katana-1.8.0-checksums.txt`, hyphen, not underscore) |
| httpx | v1.12.0 | https://github.com/projectdiscovery/httpx/releases/tag/v1.12.0 | ✅ verified `9d8439e8…418f76` |
| subfinder | v2.17.0 | https://github.com/projectdiscovery/subfinder/releases/tag/v2.17.0 | ✅ verified `a39c3e5c…42eba37` |
| urlfinder | **v0.0.3** | https://github.com/projectdiscovery/urlfinder/releases/tag/v0.0.3 | ✅ verified `655ea737…6015d4` |
| obscura | **v0.2.7** | https://github.com/h4ckf0r0day/obscura/releases/tag/v0.2.7 | ⚠️ **NO PUBLISHED CHECKSUM** — upstream ships no checksums file; official-repo HTTPS re-download + binary smoke test only |
| api-to-tools | 0.14.0 (PyPI) | https://pypi.org/project/api-to-tools/0.14.0/ | ✅ wheel SHA-256 recorded `47858c0d…595104` |
| harspec | 0.1.0 (PyPI) | https://pypi.org/project/harspec/0.1.0/ | ✅ wheel SHA-256 recorded `a1bd57ca…4264bcf` |
| checkov | 3.4.12 (PyPI) | https://pypi.org/project/checkov/3.4.12/ | ✅ wheel SHA-256 recorded `35a5e2e8…e2a87` |
| scriptlens | commit `17d05696…11c4a` (2026-10-31) | https://github.com/obsec07/scriptlens | N/A — commit SHA is the pin; installer clones, checks out, `rev-parse`-verifies |
| jshound | commit `f34f9c5d…4f05` (2026-10-20) | https://github.com/AmbitSecurity/jshound | N/A — commit SHA is the pin; installer clones, checks out, `rev-parse`-verifies |
| Betterleaks | v1.10.1 | https://github.com/betterleaks/betterleaks/releases/tag/v1.10.1 | ✅ verified `c174b42d…4ce913e` (matches the checksum-verified copy in round-4 alt_tests) |
| Trivy | v0.69.3 | https://github.com/aquasecurity/trivy/releases/tag/v0.69.3 | ✅ verified `1816b632…af358` (+ Sigstore `.sigstore.json` also published; minimum safe version per the hijack — never install Trivy < v0.69.3) |
| VulnAPI | v0.11.0 | https://github.com/cerberauth/vulnapi/releases/tag/v0.11.0 | ✅ verified `3e5668ae…88c4` (matches the checksum-verified copy in round-4 alt_tests; checksums asset is plain `checksums.txt`) |

Full hashes: `checksums_v2.txt` (§1 machine-checkable via `sha256sum -c`).

## Go version — exact requirement (checked, not assumed)

- `subfinder v2.17.0` go.mod: `go 1.26.0`
- `katana v1.8.0` go.mod: `go 1.26.0`
- `urlfinder` master go.mod: `go 1.26.11` (strictest — the pin)
- `jsluice` go.mod: `go 1.18` (builds under any modern Go)
- Pinned toolchain: **go1.26.11** (latest 1.26 patch per go.dev/dl; current
  stable overall is go1.27.4, deliberately NOT used — 1.26.11 is the version
  the tools' own go.mod files demand). The old v1 Go 1.23.5 is BELOW every
  ProjectDiscovery tool's floor and must go.
- Note: v2 installs subfinder/katana/httpx/urlfinder as prebuilt binaries,
  so Go is strictly needed only for the jsluice build; the pin still matters
  because any future `go install` of a PD tool would fail on Go < 1.26.

## Corrections found while pinning (things the task brief got wrong)

1. **urlfinder has no v1.3.0.** Latest (only) releases are v0.0.1–v0.0.3;
   pinned **v0.0.3** (2025-03-05, latest). A v1.3.0 URL 404s.
2. **obscura v0.2.8 exists but ships ZERO assets** (released 2026-11-30
   17:51 UTC, the day of this task — likely still uploading, or a broken
   release). Pinned **v0.2.7** (2026-11-13, full asset set). Re-check v0.2.8
   before bumping; never pin an asset-less release.
3. **VulnAPI repo is `cerberauth/vulnapi`, not `zuBux/vulnapi`** (that path
   404s). Its checksums asset is plain `checksums.txt`, not
   `vulnapi_0.11.0_checksums.txt`.
4. **Betterleaks repo is `betterleaks/betterleaks`** (not `zricethezav/…`
   — already corrected in the USA round-4 report; confirmed again here).
5. **katana's checksums file** is named `katana-1.8.0-checksums.txt`
   (hyphens); the underscore form 404s.
6. **`mcp<2` stays a range pin, deliberately.** api-to-tools requires
   `mcp<2`; there is no single exact mcp version to pin without forking its
   dependency metadata. This is the ONE non-exact pin, and it is documented
   here rather than hidden.

## What must be REMOVED from the old installer / workflow

From `tools/install_tools.sh` and the inline install block in `recon.yml`:

- `latest_asset()` helper (fetches "latest release" — the exact hole the
  Trivy hijack exploited) — delete entirely.
- `go install github.com/BishopFox/jsluice/cmd/jsluice@latest` — replace
  with the pinned commit SHA.
- `go1.23.5` toolchain download — replace with go1.26.11 (below PD floor).
- Unpinned `pip install api-to-tools harspec` (no `==`) — replace with
  exact pins `api-to-tools==0.14.0 harspec==0.1.0 checkov==3.4.12 'mcp<2'`.
- `pip install git+https://github.com/obsec07/scriptlens.git` with NO
  `@<commit>` — replace with pinned-commit clone + rev-parse check.
- `pip install scriptlens` PyPI fallback (`|| pip install scriptlens`) —
  delete: a fallback to an unpinned PyPI package defeats pinning, and
  `scriptlens` on PyPI is not the obsec07 repo.
- Every `|| true` on an install step — v2 fails loud instead; a silent
  failed install is how a pipeline runs with a missing/hijacked tool and
  reports "0 findings" that mean nothing.
- The `latest_asset ... 'linux'` obscura fetch (grabbed whatever the latest
  release was, no checksum) — replace with the pinned v0.2.7 asset URL.

## What was NOT done / blocked

- **No live dry-run of install_tools_v2.sh.** The script is written and
  `bash -n` syntax-checked, but a full run downloads ~250 MB (Trivy 48 MB,
  obscura 72 MB, nuclei, checkov deps) and was not executed in this task —
  the parent should run it once on a runner/VM before merging (see
  MERGE_NOTE.md step 3). Every URL, asset name and hash in it was verified
  individually against the official release pages/checksums files.
- **No Sigstore verification wired in.** Trivy, Betterleaks and VulnAPI all
  publish `.sigstore.json` bundles; the installer verifies SHA-256 only.
  Sigstore (`cosign verify-blob`) would be a second layer — noted as a
  future hardening step, not blocking.
- **obscura checksum remains unfixable from our side** until upstream
  publishes one; the only honest status is "no published checksum".
- **GitHub API unauthenticated rate limit (60/hr, shared egress IP) was
  exhausted mid-task** — worked around with the authenticated `gh_api.py`
  v2 helper + direct release-download HEAD/GET checks. No data in this
  report depends on an unauthenticated call that hit the limit.

## Files in this directory

- `install_tools_v2.sh` — pinned installer (fail-loud, `set -euo pipefail`)
- `checksums_v2.txt` — expected SHA-256 values (10 machine-verifiable)
- `recon_v2.yml` — pinned workflow (matrix, egress log, no PR trigger)
- `PINNING_REPORT.md` — this file
- `MERGE_NOTE.md` — exact swap-in instructions
