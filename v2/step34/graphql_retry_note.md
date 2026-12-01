# GraphQL introspection retry — Prothom Alo (RUNNER ONLY)

## Status: INCONCLUSIVE on the VM — NOT a "no GraphQL" verdict

The VM result was: the introspection POST timed out twice while GETs to the
same hosts worked. A timeout is a network/WAF behaviour, not evidence that
no GraphQL endpoint exists. Do **not** record "Prothom Alo has no GraphQL"
until the runner retry below has run.

### VM single attempt (2026-12-01, the one attempt allowed on the VM)

- `POST https://www.prothomalo.com/graphql` → **404, 147 B, 4.6 s**,
  body `Cannot POST /graphql` (Express-style error — the path is not a
  POST route; says nothing about a GET GraphQL endpoint).
- `POST https://prothomalo.com/graphql` → **302, 143 B, 5.7 s**
  (Cloudflare redirect, presumably to www).
- Neither attempt timed out this time (unlike the two earlier timeouts in
  the design doc) — behaviour varies run to run, which is itself a reason
  not to call it. No GraphQL confirmed at `/graphql` from the VM.

## Rule

- **One attempt only on the VM** (already spent — the two timed-out POSTs).
  Do not re-run the retry on the VM.
- The real retry runs on the **GitHub Actions runner** (fresh IP, same as
  the rest of the pipeline), sequential, one POST per endpoint.

## Exact runner commands

```bash
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36'
# Standard introspection query, saved once:
cat > /tmp/gql_introspection.json <<'EOF'
{"query":"query IntrospectionQuery { __schema { queryType { name } mutationType { name } types { name kind } } }"}
EOF
# Candidate endpoints, in order (stop at the first 200 with a __schema body):
for GQL in \
  "https://www.prothomalo.com/graphql" \
  "https://prothomalo.com/graphql" \
  "https://www.prothomalo.com/api/graphql" \
  "https://prothomalo.com/api/graphql" ; do
  echo "### $GQL"
  curl -s -o "/tmp/gql_$(echo "$GQL" | tr ':/.' '___').json" \
    -w '%{http_code} %{size_download}B\n' --max-time 30 -A "$UA" \
    -H 'Content-Type: application/json' \
    --data @/tmp/gql_introspection.json "$GQL"
  sleep 2
done
# A hit looks like: HTTP 200 + body containing "__schema" and "queryType".
# Also try the GET form (some servers answer introspection over GET):
curl -s --max-time 30 -A "$UA" \
  "https://www.prothomalo.com/graphql?query=%7B__schema%7BqueryType%7Bname%7D%7D%7D"
```

## How to record the verdict

| Runner result | Verdict to record |
|---|---|
| 200 + `__schema` in body on any endpoint | **GraphQL CONFIRMED** — save the full introspection JSON as `graphql_introspection.json` in the domain dir; it becomes a spec for `checkov_spec.sh` / VulnAPI `scan graphql` |
| 200 but body is an error / HTML (e.g. "Cannot query field __schema") | **GraphQL present, introspection DISABLED** — record endpoint + error text, do not re-probe |
| 4xx / 5xx on all four endpoints | **No GraphQL endpoint found at these paths** (not proof of absence elsewhere) |
| Timeout again on the runner | **INCONCLUSIVE (runner)** — record timings, do not escalate to active probing |

## Scope guard

- This is the **single POST exception** to the pipeline's GET-only rule:
  one introspection POST per candidate endpoint, no mutations, no auth
  bypass, no brute-forced field enumeration. If introspection is disabled,
  stop — do not move to active GraphQL fuzzing without authorisation.
- Save the runner output (HTTP codes + first 500 bytes of each body) into
  `graphql_retry.txt` in the domain dir.
