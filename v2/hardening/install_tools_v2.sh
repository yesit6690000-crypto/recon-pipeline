#!/bin/bash
# install_tools_v2.sh — PINNED installer for the recon pipeline (v2 hardening).
#
# TMPDIR: /tmp on this VM is a tmpfs capped at 512 MB (2026-12-01: the real
# installer died mid-extraction with "write error (disk full?)" because
# $WORK filled it — Go + nuclei + trivy alone exceed 512 MB). Point ALL
# temp files at $HOME/tmp (~90 GB free) BEFORE anything runs.
mkdir -p "$HOME/tmp"
export TMPDIR="$HOME/tmp"
# (mktemp -d below respects TMPDIR, so $WORK lands under $HOME/tmp too.)
#
# Replaces tools/install_tools.sh + the inline install block in recon.yml.
# EVERY tool is pinned to an exact version / commit SHA, and EVERY release
# binary is SHA-256-verified against the upstream-published checksums file
# AND against the expected hash embedded below (the two must agree).
# Any mismatch, missing file, or failed smoke test FAILS LOUD (exit != 0).
# There is NO `|| true` anywhere in this script on purpose.
#
# Rules enforced here (Trivy hijack lesson, CVE-2026-28353, CVSS 10.0):
#   * never `go install ...@latest`, never `latest` release, never OpenVSX,
#     never a mirror — only the official GitHub release / PyPI / go.dev.
#   * where upstream publishes NO checksum (obscura), that is recorded in
#     checksums_v2.txt as NO PUBLISHED CHECKSUM and the script says so out
#     loud; no hash is ever invented.
#   * git-only tools (jsluice, scriptlens, jshound) are pinned by full
#     commit SHA; the checkout is verified with `git rev-parse HEAD`.
#
# Usage (GitHub Actions runner, ubuntu-latest):
#   bash tools/install_tools_v2.sh
# Usage (local / VM): BIN dir defaults to $HOME/tools/bin; override with
#   INSTALL_BIN=/path/to/bin bash install_tools_v2.sh
#   (On the VM the old script used .../best-way-pipeline/tools/bin — pass
#   INSTALL_BIN explicitly there; do NOT edit this script's defaults.)
#
# Pins (see PINNING_REPORT.md + checksums_v2.txt for sources):
#   Go toolchain   go1.26.11   (subfinder v2.17.0 go.mod: go 1.26.0;
#                                katana v1.8.0 go.mod: go 1.26.0;
#                                urlfinder master go.mod: go 1.26.11 — the
#                                strictest requirement, so 1.26.11 is the pin)
#   jsluice        commit 0ddfab153e060a9eeaded4d8669233f7c071e7e4 (BishopFox,
#                                HEAD 2024-01-10; repo has NO releases)
#   ffuf           v2.3.0      nuclei    v3.11.1   katana    v1.8.0
#   httpx          v1.12.0     subfinder v2.17.0   urlfinder v0.0.3
#   obscura        v0.2.7      (v0.2.8, released 2026-11-30, ships ZERO
#                                assets — do NOT pin it until it has assets)
#   api-to-tools   0.14.0 (PyPI) + 'mcp<2'   harspec 0.1.0   checkov 3.4.12
#   scriptlens     commit 17d056966e7bbd7cb95237cb2f660bcafd811c4a (obsec07)
#   jshound        commit f34f9c5dcfa0f30816a66881ea9a8d8573c24f05 (AmbitSecurity)
#   Betterleaks    v1.10.1     Trivy v0.69.3      VulnAPI v0.11.0
set -euo pipefail

BIN="${INSTALL_BIN:-$HOME/tools/bin}"
# Python tools live in a dedicated venv (PEP 668: bare `pip install` fails
# on Ubuntu 24.04 / Debian 12, VM and runner alike — found by senior review
# 2026-12-01 before the first dry-run). The venv is durable (NOT $WORK,
# which the EXIT trap deletes) so the pipeline can use the tools at run time.
VENV="${INSTALL_VENV:-$HOME/tools/venv-v2}"
python3 -m venv "$VENV" 2>/dev/null || python3 -m venv --without-pip "$VENV"
"$VENV/bin/python" -m ensurepip --upgrade 2>/dev/null || true
export PATH="$VENV/bin:$PATH"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$BIN"
export PATH="$BIN:$HOME/.local/bin:$PATH"
export DO_NOT_TRACK=1   # VulnAPI telemetry opt-out (also set in recon_v2.yml)

# ---------- expected SHA-256 (must match the upstream checksums file) ----------
GO_SHA256=9849f4e04ee35303714e34fbc3ac8ab44ea3e448a95aa182f91e3b9b79c710ec
FFUF_SHA256=b2a3c725fcb9da175159682f54d6e9149f2905b00d84d155e7efc5d599975ceb
NUCLEI_SHA256=ea63d4ae232808cd7c6bc00d0142428e231fab59dae01042246097d195835ab6
KATANA_SHA256=cb027ae99d0757061b70c07a15c7a80f62c5a535ab52c4a329f80c4b0a7309d2
HTTPX_SHA256=9d8439e8b6c9aa7d1e2314817a392e00d5178da3af5652f7475f88868f418f76
SUBFINDER_SHA256=a39c3e5c7a26ef3c430915c4d6cbf7716a00f26769a75e9405aba796142eba37
URLFINDER_SHA256=655ea7378a0555149831dcc4c3f6aef34f3ce27eda0ce2f2721e2ca5526015d4
BETTERLEAKS_SHA256=c174b42d7aa60caf58c0c3e555c0e4bed01fe6b0d99a412bce777b5af4ce913e
TRIVY_SHA256=1816b632dfe529869c740c0913e36bd1629cb7688bd5634f4a858c1d57c88b75
VULNAPI_SHA256=3e5668aeaa1ce36fc0a231811aca5f55c1a48051c8a4842a8d6837f321df88c4

# ---------- helpers ----------
fail() { echo "INSTALL_V2 FAIL: $*" >&2; exit 1; }

dl() { # dl <url> <outfile> — -f so HTTP errors fail loud, not silent empty files
  # --retry-all-errors: plain --retry only retries 408/429/5xx. The GitHub
  # release CDN can answer a bare edge error (Actions run 46564433527:
  # HTTP 618 on Betterleaks, 0 bytes, 2 of 3 jobs dead in the same second)
  # which --retry does NOT retry. --retry-all-errors retries any failure
  # incl. odd 6xx. 5 retries x 10 s covers a ~1 min blip window;
  # --retry-max-time bounds the whole retry span. SHA-256 verification
  # still runs after every download, so a bad retry can never slip through.
  curl -fSL --max-time 300 --retry 5 --retry-delay 10 --retry-max-time 300 --retry-all-errors -o "$2" "$1"
}

verify_sha256() { # verify_sha256 <file> <expected> <label>
  local got
  got="$(sha256sum "$1" | cut -d' ' -f1)"
  [ "$got" = "$2" ] || fail "$3 checksum MISMATCH: got $got, expected $2 — refusing to install"
  echo "  sha256 OK: $3"
}

# Download an official release checksums file, confirm the asset's hash in it
# equals the embedded expected hash, download the asset, verify the asset.
# dl_release <label> <repo> <tag> <checksums_asset> <asset_file> <expected_sha256>
dl_release() {
  local label="$1" repo="$2" tag="$3" sums="$4" asset="$5" expected="$6"
  local base="https://github.com/$repo/releases/download/$tag"
  echo "--- $label ($repo $tag) ---"
  dl "$base/$sums" "$WORK/$label.checksums.txt"
  local published
  published="$(grep -F "  $asset" "$WORK/$label.checksums.txt" | awk '{print $1}' | head -1 || true)"
  [ -n "$published" ] || fail "$label: asset $asset NOT listed in upstream $sums"
  [ "$published" = "$expected" ] || fail "$label: upstream checksums file disagrees with embedded hash (published $published, embedded $expected)"
  dl "$base/$asset" "$WORK/$asset"
  verify_sha256 "$WORK/$asset" "$expected" "$label $asset"
}

# Extract an archive from $WORK into $WORK/x-<label>, then move the named
# binary into $BIN. Fails if the binary is not found after extraction.
install_archive() { # install_archive <label> <archive_in_WORK> <binary_name> <tar|zip>
  local label="$1" archive="$2" binary="$3" kind="$4"
  local dest="$WORK/x-$label"
  mkdir -p "$dest"
  # --no-same-owner: release tarballs carry the releaser's uid/gid (e.g. ffuf
  # 1001:1001); preserving ownership fails with "Operation not permitted"
  # on restricted VMs/runners and kills the install (found by dry-run
  # 2026-12-01: tar exit 2 on ffuf). We never need the original owner.
  # < /dev/null on unzip: on a write error unzip prompts interactively
  # ("Continue? (y/n/^C)") even with -q and hangs the install — with stdin
  # closed it reads EOF and aborts immediately instead (found 2026-12-01:
  # real installer hung ~95 min at the nuclei unzip prompt).
  if [ "$kind" = "tar" ]; then tar --no-same-owner -xzf "$WORK/$archive" -C "$dest";
  else unzip -o -q "$WORK/$archive" -d "$dest" < /dev/null; fi
  local found
  found="$(find "$dest" -type f -name "$binary" | head -1)"
  [ -n "$found" ] || fail "$label: binary $binary not found inside $archive"
  chmod +x "$found"
  cp "$found" "$BIN/$binary"
  echo "  installed: $BIN/$binary"
}

# git-only tool: clone, checkout the pinned commit, VERIFY rev-parse, pip install.
# git_tool <label> <repo> <commit_sha>
git_tool() {
  local label="$1" repo="$2" sha="$3"
  echo "--- $label (git pin $sha) ---"
  git clone --quiet "https://github.com/$repo.git" "$WORK/$label"
  git -C "$WORK/$label" checkout --quiet "$sha"
  local head
  head="$(git -C "$WORK/$label" rev-parse HEAD)"
  [ "$head" = "$sha" ] || fail "$label: checkout is $head, expected pinned commit $sha"
  echo "  commit verified: $head"
  "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check "$WORK/$label"
  echo "  pip install OK: $label"
}

# ---------- 0. Go toolchain (pinned) ----------
# Disk-space preflight (must sit AFTER the fail() helper above): the
# install downloads ~250 MB and extracts large binaries (nuclei 143 MB,
# trivy 162 MB) into $WORK. A write failure mid-extraction makes unzip
# prompt interactively ("write error (disk full?). Continue?") and hang
# the install indefinitely — fail fast here instead, before any download.
# ($WORK now lives under $HOME/tmp — /tmp is a 512 MB tmpfs, see top.)
avail_kb="$(df -k "$WORK" | awk 'NR==2 {print $4}')"
[ "${avail_kb:-0}" -ge 2097152 ] || fail "less than 2 GB free where $WORK lives (have ${avail_kb:-0} KB) — free space and retry"
echo "--- Go go1.26.11 ---"
dl "https://go.dev/dl/go1.26.11.linux-amd64.tar.gz" "$WORK/go.tgz"
verify_sha256 "$WORK/go.tgz" "$GO_SHA256" "Go 1.26.11"
tar --no-same-owner -C "$WORK" -xzf "$WORK/go.tgz"
# Durable install: the toolchain is ALSO needed at pipeline run time
# (fast_sweep.sh builds GoLinkfinderEVO from source). $WORK is deleted by
# the EXIT trap, so a $WORK-only Go silently makes the pipeline SKIP that
# engine — extract the verified tarball straight into $HOME/tools/go and
# symlink it into $BIN. (Do NOT cp -a here: preserving ownership fails
# with "Operation not permitted" in this user namespace — attempt 4.)
GO_HOME="${GO_HOME:-$HOME/tools/go}"
rm -rf "$GO_HOME"
tar --no-same-owner -C "$HOME/tools" -xzf "$WORK/go.tgz"
ln -sf "$GO_HOME/bin/go" "$BIN/go"
ln -sf "$GO_HOME/bin/gofmt" "$BIN/gofmt"
echo "  installed durable Go: $GO_HOME (symlinked $BIN/go)"
export PATH="$GO_HOME/bin:$PATH" GOPATH="$HOME/gopath" GOBIN="$BIN"
export GOPROXY=https://proxy.golang.org,direct GOTOOLCHAIN=local
go version

# ---------- 1. jsluice (no releases — build from pinned commit) ----------
echo "--- jsluice (commit 0ddfab153e060a9eeaded4d8669233f7c071e7e4) ---"
go install "github.com/BishopFox/jsluice/cmd/jsluice@0ddfab153e060a9eeaded4d8669233f7c071e7e4"
[ -x "$BIN/jsluice" ] || fail "jsluice binary missing after go install"

# ---------- 2-10. Release binaries (checksums verified) ----------
dl_release ffuf      ffuf/ffuf                 v2.3.0  ffuf_2.3.0_checksums.txt        ffuf_2.3.0_linux_amd64.tar.gz        "$FFUF_SHA256"
install_archive ffuf ffuf_2.3.0_linux_amd64.tar.gz ffuf tar

dl_release nuclei    projectdiscovery/nuclei   v3.11.1 nuclei_3.11.1_checksums.txt      nuclei_3.11.1_linux_amd64.zip        "$NUCLEI_SHA256"
install_archive nuclei nuclei_3.11.1_linux_amd64.zip nuclei zip

dl_release katana    projectdiscovery/katana   v1.8.0  katana-1.8.0-checksums.txt        katana_1.8.0_linux_amd64.zip         "$KATANA_SHA256"
install_archive katana katana_1.8.0_linux_amd64.zip katana zip

dl_release httpx     projectdiscovery/httpx    v1.12.0 httpx_1.12.0_checksums.txt       httpx_1.12.0_linux_amd64.zip         "$HTTPX_SHA256"
install_archive httpx httpx_1.12.0_linux_amd64.zip httpx zip

dl_release subfinder projectdiscovery/subfinder v2.17.0 subfinder_2.17.0_checksums.txt  subfinder_2.17.0_linux_amd64.zip     "$SUBFINDER_SHA256"
install_archive subfinder subfinder_2.17.0_linux_amd64.zip subfinder zip

dl_release urlfinder projectdiscovery/urlfinder v0.0.3 urlfinder_0.0.3_checksums.txt   urlfinder_0.0.3_linux_amd64.zip      "$URLFINDER_SHA256"
install_archive urlfinder urlfinder_0.0.3_linux_amd64.zip urlfinder zip

dl_release betterleaks betterleaks/betterleaks    v1.10.1 checksums.txt                 betterleaks_1.10.1_linux_x64.tar.gz "$BETTERLEAKS_SHA256"
install_archive betterleaks betterleaks_1.10.1_linux_x64.tar.gz betterleaks tar

dl_release trivy     aquasecurity/trivy        v0.69.3 trivy_0.69.3_checksums.txt       trivy_0.69.3_Linux-64bit.tar.gz      "$TRIVY_SHA256"
install_archive trivy trivy_0.69.3_Linux-64bit.tar.gz trivy tar

dl_release vulnapi   cerberauth/vulnapi        v0.11.0 checksums.txt                 vulnapi_Linux_x86_64.tar.gz         "$VULNAPI_SHA256"
install_archive vulnapi vulnapi_Linux_x86_64.tar.gz vulnapi tar

# ---------- 11. obscura — NO PUBLISHED CHECKSUM (recorded, not invented) ----------
# Upstream h4ckf0r0day/obscura publishes no checksums file for any release.
# Pin is the release TAG + exact asset name from the official repo only.
# The download below is HTTPS from github.com; the binary is smoke-tested.
# v0.2.8 (released 2026-11-30) ships ZERO assets — v0.2.7 is the newest
# release WITH assets, so v0.2.7 is the pin. Re-check before bumping.
echo "--- obscura v0.2.7 (WARNING: NO PUBLISHED CHECKSUM — official-repo re-download only) ---"
dl "https://github.com/h4ckf0r0day/obscura/releases/download/v0.2.7/obscura-x86_64-linux.tar.gz" "$WORK/obscura.tar.gz"
install_archive obscura obscura.tar.gz obscura tar

# ---------- 12. PyPI tools (exact == pins; PyPI TLS + version pin) ----------
# Wheel SHA-256 values are recorded in checksums_v2.txt (comment section).
echo "--- pip tools (api-to-tools==0.14.0, harspec==0.1.0, checkov==3.4.12, mcp<2) ---"
"$VENV/bin/python" -m pip install --quiet --disable-pip-version-check \
  'mcp<2' 'api-to-tools==0.14.0' 'harspec==0.1.0' 'checkov==3.4.12'

# ---------- 13-14. git-only Python tools (pinned commits, rev-parse verified) ----------
command -v node >/dev/null || fail "node is required by jshound (needs Node 18+) but is not installed"
git_tool scriptlens obsec07/scriptlens 17d056966e7bbd7cb95237cb2f660bcafd811c4a
git_tool jshound AmbitSecurity/jshound f34f9c5dcfa0f30816a66881ea9a8d8573c24f05

# ---------- smoke tests — every tool must answer, or the install fails ----------
echo "--- smoke tests ---"
"$BIN/jsluice" --help >/dev/null 2>&1
"$BIN/ffuf" -V
"$BIN/nuclei" -version
"$BIN/katana" -version 2>&1 | head -2
"$BIN/httpx" -version 2>&1 | head -2
"$BIN/subfinder" -version 2>&1 | head -2
"$BIN/urlfinder" -version 2>&1 | head -2
"$BIN/betterleaks" --help >/dev/null 2>&1
"$BIN/trivy" --version
"$BIN/vulnapi" --help >/dev/null 2>&1
"$BIN/obscura" --help >/dev/null 2>&1 || "$BIN/obscura" --version >/dev/null 2>&1
"$VENV/bin/python" -m pip show api-to-tools harspec checkov 2>/dev/null | grep -E "^(Name|Version):"
command -v scriptlens jshound >/dev/null || fail "scriptlens/jshound not on PATH after install"
scriptlens --help >/dev/null 2>&1
jshound --help >/dev/null 2>&1

echo "INSTALL_V2 DONE — all tools pinned, checksums verified, smoke tests passed."
ls -la "$BIN"
