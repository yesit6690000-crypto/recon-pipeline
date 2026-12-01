#!/usr/bin/env python3
"""GitHub REST caller for the RUNNER, using the workflow's built-in token.

Same CLI as tools/gh_api.py v2 (so step1_v2.sh needs no change):
    python3 gh_api_token.sh METHOD /path [body-json-file|-]
Prints the response body to stdout; HTTP status to stderr as STATUS:<code>.
Exit 0 on 2xx, 1 on a returned HTTP error, 2 on setup/transport failure.

Auth: $GITHUB_TOKEN (present in every workflow run — no secret to create).
The token is read from the environment at run time and NEVER printed,
logged, or placed in argv. No retries on 4xx except 429 (one retry after
Retry-After); transport errors retried twice with short backoff.
No proxy handling: the runner has direct network (no egress proxy).
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

BASE = "https://api.github.com"
TIMEOUT = 30


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        raise RuntimeError("redirect refused, verify the endpoint")


def call(method, url, body, token):
    req = urllib.request.Request(url, data=body, method=method)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("Authorization", "Bearer " + token)
    if body:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.build_opener(NoRedirect()).open(req, timeout=TIMEOUT) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def main():
    if len(sys.argv) < 3:
        print("usage: gh_api_token.sh METHOD /path [body-json-file|-]", file=sys.stderr)
        return 2
    token = os.environ.get("GITHUB_TOKEN", "")
    if not token:
        print("gh_api_token: GITHUB_TOKEN is not set (runner workflow token expected)",
              file=sys.stderr)
        print("STATUS:401", file=sys.stderr)
        return 2
    method = sys.argv[1].upper()
    url = BASE + sys.argv[2]
    body = None
    if len(sys.argv) > 3:
        src = sys.argv[3]
        raw = sys.stdin.read() if src == "-" else open(src, "rb").read()
        body = raw if isinstance(raw, bytes) else raw.encode()
    last_error = None
    for attempt in range(3):
        try:
            status, data = call(method, url, body, token)
        except Exception as e:  # transport failure
            last_error = e
            if attempt < 2:
                time.sleep(2 * (attempt + 1))
                continue
            break
        if status == 429 and attempt < 2:
            time.sleep(5)
            continue
        print(f"STATUS:{status}", file=sys.stderr)
        sys.stdout.write(data.decode("utf-8", "replace"))
        return 0 if 200 <= status < 300 else 1
    print(f"gh_api_token: FAILED after 3 attempts: {last_error}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
