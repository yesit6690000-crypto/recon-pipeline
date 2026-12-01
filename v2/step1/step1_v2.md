# Step 1 v2 — test-run results

**Date:** 2026-11-30 (evening) / 2026-12-01 00:52 Dhaka · **Driver:**
`v2/step1/step1_v2.sh` (runs v1 `step1.sh` first, then the five v2 additions,
merges everything into `subs_all.txt` / `subs_live.txt` / `subs_dead.txt`).
**Method:** three full runs on the VM, all sequential, passive only, free only.
Run 1 (loop run, pre-fix script) → run 2 (fixed re-run, `--skip-v1`) →
run 3 (final TBS verify, patched script). No step was left pending: the two
failures found in run 1 were diagnosed to root cause, fixed in the script,
and re-verified live (see §3).

## 1. Per-source result table

v1 baselines below are the **fresh** `step1.sh` re-measurements from run 1
(they moved slightly vs run 2 of v1: TBS 53/21/32 → 52/17/35,
Prothom Alo 131/44/87 → 131/38/93, BD 43/9/34 unchanged).

| Source | tbsnews.net | prothomalo.com | bd-pratidin.com |
|---|---|---|---|
| **v1 baseline (all / live / dead)** | 52 / 17 / 35 | 131 / 38 / 93 | 43 / 9 / 34 |
| **crt.name** — total / new / live / dead | 27 / **0** / 0 / 0 | 80 / **14** / 0 / 14 | 35 / **15** / **1** / 14 |
| **DoH sweep** TXT / MX / CAA / TLSA / SRV | 4 / 1 / 0 / 0 / 0 | 13 / 5 / 0 / 0 / 0 | 3 / 1 / 0 / 0 / 0 |
| **GitHub code search** — `"<domain>"` total / `"api.<domain>"` total / new names | 5,672 / 0 / **0** | 9,456 / 0 / **0** | 1,366 / 0 / **0** |
| **subfinder v2.17.0** — raw / total / new / live / dead | 52→27\* / 52 / **0** / 0 / 0 | 144 / 144 / **14** / 0 / 14 | 58 / 58 / **0**† / 0 / 0 |
| **urlfinder v0.0.3** — raw URLs / unique subs / new | 16,786‡ / 1 / **0** | 119 / 6 / **0** | 10 / 3 / **0** |
| **FINAL (all / live / dead)** | **52 / 17 / 35** | **145 / 38 / 107** | **58 / 10 / 48** |

\* TBS subfinder raw varied run to run (52, then 27) — subdomaincenter
flaps; new = 0 either way (all names already in v1's set, verified with
`comm`).
† BD subfinder new = 0 in the re-run only because the 15 crt.name names
were already merged by run 1; subfinder's own crtname source returns the
same names.
‡ TBS urlfinder attempt 1 = 0 URLs, attempt 2 (retry) = 16,786 URLs — the
retry logic added after run 1 proved itself (see §3).

**Net v2 gain: +29 names total, +1 live.** TBS +0, Prothom Alo +14 (all
dead), BD +15 (1 live, 14 dead). The dead names are RECORDED in
`subs_dead.txt`, not dropped.

### New names (the actual lists)

**Prothom Alo — 14, all dead** (4th-level CT noise under
`assets.prothomalo.com` + 2 new hosts): `ads.assets`, `cdn.assets`,
`click.assets`, `cloud.assets`, `external.assets`, `go.assets`,
`preview.assets`, `shop.assets`, `staging.assets`, `vpn.assets`,
`ww1.assets`, `service.service`, `amarekadosh`, `footballsigma`
(all `.prothomalo.com`). The v2 design doc expected +12; the live
re-fetch found 14 (CT log grew since the report).

**BD Pratidin — 15, 1 live / 14 dead.** LIVE:
`autodiscover.bd-pratidin.com`. Dead: `ads`, `media`, `myad`, `news`,
`prod`, `smtp`, `track` (all `.bd-pratidin.com`) + `assets.cdn`,
`blog.cdn`, `chat.cdn`, `dns.cdn`, `kubernetes.cdn`, `ns4.cdn`,
`status.cdn` (all `.cdn.bd-pratidin.com`).
Reconstruction note: `*_new.txt` files reflect the LATEST run only, so
after the re-runs BD's per-run new-files read 0. The 15 were reconstructed
from the v1-source extraction (43 names) diffed against `crtname_all.txt`
(35 names) and re-DoH-checked live/dead; saved as
`crtname_new_reconstructed.txt` (+ `_live/_dead_reconstructed.txt`) in the
BD domain dir. The merged counts in `subs_all/live/dead.txt` were never
affected.

**TBS — 0 new from every v2 source.** crt.name's 27 names, subfinder's
52/27, urlfinder's 16,786 URLs (1 unique sub) and GitHub's 5,672 hits
all resolve to names v1 already had. Genuine 0, not a failure — each
source returned real data (see §3 for the proof).

## 2. DoH record sweep — vendor map (per domain)

All 5 types queried per domain (`doh_records.json` + `doh_vendor_map.txt`).
CAA / TLSA / SRV: **0 records on all 3 domains.**

- **tbsnews.net** — TXT 4: SPF `v=spf1 +a +mx +ip4:103.16.72.118 ?all`
  (origin IP 103.16.72.118); 2× `google-site-verification=`; 1×
  `globalsign-domain-verification=`. MX 1: `10 mailx.tbsnews.net.`
- **prothomalo.com** — TXT 13: Firebase projects `zabivaka-prod` and
  `prothom-alo-services`; `detectify-verification=`; `MS=ms52573790`;
  `google-site-verification=`; GlobalSign verification; SPF
  `v=spf1 +a +mx +ip4:203.82.197.180 +ip4:119.40.80.162
  include:_spf.google.com include:spf.mandrillapp.com
  include:sendgrid.net include:_spf.elasticemail.com ~all`
  (origin IPs + Google/Mandrill/SendGrid/ElasticEmail senders). MX 5:
  Google Workspace (`aspmx.l.google.com` + alt1–4).
- **bd-pratidin.com** — TXT 3: `MS=ms56578361`; SPF
  `v=spf1 include:spf.protection.outlook.com -all`;
  GlobalSign verification. MX 1: `0 bdpratidin-com0e.mail.protection.outlook.com`
  (Microsoft 365 mail).

TXT strings are VERIFICATION TOKENS, not secrets — never use them to log
in anywhere.

## 3. What failed, what was fixed (nothing left pending)

### (a) GitHub code search "BLOCKED: gh_api.py missing/not executable"

**Root cause:** the script tested `[ -x "$GH_API" ]`, but `gh_api.py`
is not executable — it is run as `python3 gh_api.py` (its own usage).
**Fix:** check `[ -f … ]` instead (the python block already invoked it
via `python3`). **Verified:** all 3 domains, totals match the design
doc exactly — TBS 5,640→5,672 (grew during the evening), Prothom Alo
9,456, BD 1,366; targeted `"api.<domain>"` = **0 on all 3**. Top hits
are recorded in `github_codesearch.json` (10 per query), e.g. TBS
`ringgaard/sling data/crawl/newssites.txt`,
Prothom Alo `bharath06/robotstxt`, BD
`DevLab-Duke/scraping_scripts …/bd-pratidin.com_getnewurls.py`.
**0 new subdomains is genuine:** code-search results carry no code
fragments without the text-match preview header, so no hostnames are
extractable from the result metadata — the yield is the totals + hit
list, as specified.

### (b) subfinder / urlfinder returned 0 bytes on TBS

**Root cause (proven, not guessed):** ProjectDiscovery Go binaries
IGNORE the `https_proxy`/`HTTPS_PROXY` env vars. Without an explicit
proxy every source fails in ~3 ms with
`tls: first record does not look like a TLS handshake` (verified with
`-v -stats`: `crtname … 1 error`; `SSL_CERT_FILE` with the Hatch CA
does NOT fix it). **Fix:** the script now builds a temporary per-run
config (mode 0600, deleted after the run) holding the CURRENT
`$https_proxy` value and passes it with `-config`. The token rotates,
so it is read fresh from the environment each run — never hard-coded,
never on a command line, never logged.
**Verified:** subfinder TBS 52 results (all already known, `comm`
verified new = 0), Palo 144 (14 new = the same 14 crt.name names), BD 58.
urlfinder TBS 10 URLs (manual) / 30 URLs (manual) / 16,786 URLs
(script retry, attempt 2); Palo 119 URLs; BD 10 URLs.

### (c) urlfinder flakiness (found while fixing (b))

OTX / Common Crawl flap through the VM proxy: identical runs returned
0, 10, 30 and 16,786 URLs. Direct curl proves the upstreams are fine
(OTX `url_list?page=1` = 200, 10 URLs; CC `collinfo.json` = 200).
A stale proxy token surfaces as HTTP **407** (verified: an old config
file got `unexpected status code 407`). **Fix in the script:** a proxy
freshness probe before the Go tools (200 = token live, 407 = stale
shell token → re-run in a fresh shell, other codes = transient
upstream, tools run anyway) + **one retry** when a Go tool returns
empty (fresh proxy config, 10 s pause). The TBS final verify proved
the retry: attempt 1 = 0 URLs, attempt 2 = 16,786 URLs.

**Union fix (coordinator, 2026-12-01 01:20 — supersedes first-non-empty-wins):**
coordinator dry runs then showed the flake is worse than a 0-vs-N split —
identical runs returned 60, 34,813 and 44,563 URLs. First-non-empty-wins
LOSES data whenever attempt 1 is small-but-non-empty (60 URLs kept, 34,753
dropped). Both attempts now ALWAYS run and the **UNION** is taken
(`cat attempt1 attempt2 | sort -u > urlfinder_raw.txt`); per-attempt
counts are logged (`urlfinder union: attempt1=N1 attempt2=N2 union=N`)
and `urlfinder.log` is kept from the bigger attempt. A missed URL is lost
data; an extra URL is filtered downstream by the new-name diff anyway.
bash -n OK; union logic tested on synthetic data (2+2 with 1 overlap = 3).
(subfinder keeps first-non-empty-wins + retry-on-empty: its output is a
closed name set, 52/144/58 stable across runs — no union needed there.)

### (d) crt.name fetch flapping

Prothom Alo's crt.name fetch failed twice in run 1 (proxy 000, 0 bytes).
**Fix:** `get_v2` now retries TWICE on 000/429 (was once) and the
python fallback tolerates a missing/empty file. **Verified:** Palo
re-fetch 200, 2,002 bytes, 80 names, 14 new.

## 4. Tool versions (pinned + checksum-verified)

| tool | version | linux_amd64 sha256 (published, verified OK before every run) |
|---|---|---|
| subfinder | v2.17.0 | `a39c3e5c7a26ef3c430915c4d6cbf7716a00f26769a75e9405aba796142eba37` |
| urlfinder | v0.0.3 | `655ea7378a0555149831dcc4c3f6aef34f3ce27eda0ce2f2721e2ca5526015d4` |

Both are prebuilt release binaries — **no Go toolchain needed**
(`go` is not installed on the VM; the "needs Go 1.26" note in the
design doc applies only to building from source). Neither tool is
runner-only on the VM: both run and return real results once given the
explicit proxy config. The script still writes `<tool>_runner.txt`
with exact runner commands if a binary is missing or its checksum
fails. Release metadata was fetched with `tools/gh_api.py` v2
(`subfinder_release.json`, `urlfinder_release.json` in `v2/step1/`).

## 5. Runner-only / not done on the VM

- **GitHub code search via `gh_api.py` on the runner:** the helper
  authenticates with the VM-only `custom.github` surrogate. On the
  runner it must use the workflow `GITHUB_TOKEN` instead — see
  `MERGE_NOTE.md` §3 (wrapper spec). Not a VM failure; a wiring task
  for the merge.
- **Wayback CDX inside urlfinder on the VM:** times out
  (`context deadline exceeded`, 30 s) on most runs; the other sources
  still return. On the runner it should deliver (TBS attempt 2's
  16,786 URLs are consistent with a Wayback bulk return, but the tool
  does not break down per-source counts in silent mode, so this is
  not claimed as proven).
- **Nothing else is blocked.** Every Step 1 addition has a real,
  verified result on disk for all 3 domains.

## 6. Files

- Driver: `v2/step1/step1_v2.sh` (+ pinned binaries, zips, checksums,
  release JSONs in the same dir)
- Wiring: `v2/step1/MERGE_NOTE.md`
- This report: `v2/step1/step1_v2.md`
- Per-domain outputs (in `~/workspace/documents/best-way-pipeline/<domain>/`):
  `crtname.json`, `crtname_all/new/live/dead.txt`, `doh_{TXT,MX,CAA,TLSA,SRV}.json`,
  `doh_records.json`, `doh_vendor_map.txt`, `github_codesearch.json` (+
  `github_codesearch_domain/api.json`), `subfinder_raw.txt` / `subfinder.log`,
  `urlfinder_raw.txt` / `urlfinder.log`, `v2_new_names/live/dead.txt`,
  `step1_v2.log`, `step1_v2_summary.txt`, merged `subs_all/live/dead.txt`.
  `step1.sh`, `run_pipeline.sh`, `recon.yml` were NOT edited.
