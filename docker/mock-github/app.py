#!/usr/bin/env python3
"""Deterministic GitHub stand-in for the Mayfly integration environment.

Implements the subset of GitHub that `mayfly-server` uses (ADR-0014 §3):

  POST /login/device/code          -> device authorization (RFC 8628)
  POST /login/oauth/access_token   -> immediate approval (deterministic)
  GET  /user                       -> the fixture identity
  GET  /user/orgs                  -> the fixture orgs
  GET  /user/teams                 -> the fixture teams
  GET  /healthz                    -> liveness

No external network access; everything is served from a fixed fixture so runs are
reproducible. TEST ONLY. The device flow itself is not exercised in milestone
010B (bring-up only); these endpoints exist so 010C can drive issuance.
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FIXTURE_PATH = os.environ.get("MOCK_GITHUB_FIXTURE", "/app/github-identity.json")
LISTEN_HOST = os.environ.get("MOCK_GITHUB_HOST", "0.0.0.0")
LISTEN_PORT = int(os.environ.get("MOCK_GITHUB_PORT", "8080"))

with open(FIXTURE_PATH, encoding="utf-8") as fh:
    FIXTURE = json.load(fh)

# Allow the authorized login to be overridden so it matches the server allowlist.
_USER = dict(FIXTURE.get("user", {}))
if os.environ.get("MOCK_GITHUB_USER"):
    _USER["login"] = os.environ["MOCK_GITHUB_USER"]

ACCESS_TOKEN = FIXTURE.get("access_token", "gho_integration_test_token")
ORGS = FIXTURE.get("orgs", [])
TEAMS = FIXTURE.get("teams", [])


class Handler(BaseHTTPRequestHandler):
    server_version = "mock-github/1.0"

    def _send(self, status, body, content_type="application/json"):
        payload = body if isinstance(body, bytes) else json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, fmt, *args):  # structured-ish, single line to stdout
        print(json.dumps({"svc": "mock-github", "msg": fmt % args}), flush=True)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/healthz":
            return self._send(200, {"status": "ok"})
        if path == "/user":
            return self._send(200, _USER)
        if path == "/user/orgs":
            return self._send(200, ORGS)
        if path == "/user/teams":
            return self._send(200, TEAMS)
        return self._send(404, {"error": "not_found", "path": path})

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        # Drain the request body (form-encoded) so the socket is reusable.
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length:
            self.rfile.read(length)
        if path == "/login/device/code":
            return self._send(200, {
                "device_code": "integration-device-code",
                "user_code": "MAYF-LY01",
                "verification_uri": "http://mock-github:8080/login/device",
                "expires_in": 900,
                "interval": 1,
            })
        if path == "/login/oauth/access_token":
            # Deterministic immediate approval (no pending/slow_down dance).
            return self._send(200, {
                "access_token": ACCESS_TOKEN,
                "token_type": "bearer",
                "scope": "read:user user:email",
            })
        return self._send(404, {"error": "not_found", "path": path})


def main():
    httpd = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), Handler)
    print(json.dumps({
        "svc": "mock-github",
        "msg": "listening",
        "host": LISTEN_HOST,
        "port": LISTEN_PORT,
        "user": _USER.get("login"),
    }), flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
