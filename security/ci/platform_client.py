#!/usr/bin/env python3
"""Talks to the platform backend from the scan workflow (GitHub Actions).

Every request carries   x-scan-auth: HMAC_SHA256(SCAN_SECRET, scan_id)
so the backend knows the call comes from a run started for exactly this scan.

Environment:
    BACKEND_URL   e.g. https://your-api.vercel.app/api     (GitHub Actions variable)
    SCAN_ID       the scan created by the backend
    SCAN_SECRET   same value as SCAN_SECRET in the backend  (GitHub Actions secret)

Commands:
    start       mark the scan as running (and link the Actions run page)
    source      fetch repository, branch, token and gate rules  -> --out file
    results     send findings + gate verdict; prints/exports the FINAL decision
    deployment  report the Vercel deployment (deployed / failed)
    fail        report that the workflow failed
"""
import argparse
import hashlib
import hmac
import json
import os
import sys
import time
import http.client
import ssl
import urllib.parse

def env(name):
    value = os.environ.get(name, "").strip()
    if not value:
        sys.exit("Missing environment variable %s" % name)
    return value




def request(method, path, body=None, attempts=3):
    base = env("BACKEND_URL").rstrip("/")
    scan_id = env("SCAN_ID")
    secret = env("SCAN_SECRET")

    if not scan_id.isdigit():
        sys.exit("Invalid SCAN_ID: expected a numeric scan ID")

    allowed_paths = {"start", "source", "results", "deployment", "fail"}
    if path not in allowed_paths:
        sys.exit("Invalid backend API path")

    parsed = urllib.parse.urlsplit(base)

    if (
        parsed.scheme not in ("https", "http")
        or not parsed.hostname
        or parsed.username
        or parsed.password
        or parsed.query
        or parsed.fragment
    ):
        sys.exit("Invalid BACKEND_URL")

    try:
        port = parsed.port
    except ValueError:
        sys.exit("Invalid BACKEND_URL port")

    local_hosts = {"localhost", "127.0.0.1", "::1"}
    if parsed.scheme == "http" and parsed.hostname not in local_hosts:
        sys.exit("BACKEND_URL must use HTTPS outside localhost")

    decoded_base_path = urllib.parse.unquote(parsed.path)
    if (
        "\\" in decoded_base_path
        or any(part in (".", "..") for part in decoded_base_path.split("/"))
        or any(ord(char) < 32 for char in decoded_base_path)
    ):
        sys.exit("Invalid BACKEND_URL path")

    signature = hmac.new(
        secret.encode(), scan_id.encode(), hashlib.sha256
    ).hexdigest()

    request_path = (
        parsed.path.rstrip("/")
        + "/scans/%s/%s" % (scan_id, path)
    ) or ("/scans/%s/%s" % (scan_id, path))

    data = json.dumps(body).encode() if body is not None else None

    headers = {
        "Content-Type": "application/json",
        "x-scan-auth": signature,
        "User-Agent": "devsecops-scan-workflow",
    }

    last = None

    for attempt in range(1, attempts + 1):
        conn = None

        try:
            if parsed.scheme == "https":
                conn = http.client.HTTPSConnection(
                    parsed.hostname,
                    port=port,
                    timeout=60,
                    context=ssl.create_default_context(),
                )
            else:
                conn = http.client.HTTPConnection(
                    parsed.hostname,
                    port=port,
                    timeout=60,
                )

            conn.request(method, request_path, body=data, headers=headers)
            res = conn.getresponse()
            response_body = res.read()
            detail = response_body.decode(errors="replace")[:500]

            if 200 <= res.status < 300:
                return json.loads(response_body.decode() or "{}")

            if res.status < 500:
                sys.exit(
                    "Backend answered %d for %s: %s"
                    % (res.status, path, detail)
                )

            last = "HTTP %d %s" % (res.status, detail)

        except (OSError, TimeoutError, http.client.HTTPException) as err:
            last = str(err)

        finally:
            if conn is not None:
                conn.close()

        if attempt < attempts:
            time.sleep(3 * attempt)

    sys.exit("Backend unreachable for %s: %s" % (path, last))



def set_output(name, value):
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write("%s=%s\n" % (name, value))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("start")
    p.add_argument("--run-url", default=None)
    p.add_argument("--commit", default=None)

    p = sub.add_parser("source")
    p.add_argument("--out", required=True)

    p = sub.add_parser("results")
    p.add_argument("--payload", required=True)

    p = sub.add_parser("deployment")
    p.add_argument("--status", required=True, choices=["deployed", "failed"])
    p.add_argument("--url", default=None)
    p.add_argument("--logs", default=None)

    p = sub.add_parser("fail")
    p.add_argument("--message", default="Scan workflow failed")

    args = ap.parse_args()

    if args.cmd == "start":
        request("POST", "start", {"runUrl": args.run_url, "commitSha": args.commit})
        print("Scan %s marked as running" % env("SCAN_ID"))

    elif args.cmd == "source":
        data = request("GET", "source")
        if data.get("token"):
            print("::add-mask::%s" % data["token"])  # keep the GitHub token out of the logs
        with open(args.out, "w", encoding="utf-8") as fh:
            json.dump(data, fh)
        print("Scanning %s (branch %s)" % (data["repository"], data["branch"]))

    elif args.cmd == "results":
        with open(args.payload, encoding="utf-8") as fh:
            payload = json.load(fh)
        res = request("POST", "results", payload)
        final = res["final"]["status"]
        print("Backend verdict: %s | score %s | deploy requested: %s"
              % (final, res["scan"]["score"], res["deploy"]))
        for reason in res["final"]["reasons"]:
            print("  - " + reason)
        set_output("final_status", final)
        set_output("deploy", "true" if res["deploy"] else "false")

    elif args.cmd == "deployment":
        request("POST", "deployment", {"status": args.status, "url": args.url, "logs": args.logs})
        print("Deployment reported: %s" % args.status)

    elif args.cmd == "fail":
        request("POST", "fail", {"message": args.message}, attempts=2)
        print("Failure reported")


if __name__ == "__main__":
    main()
