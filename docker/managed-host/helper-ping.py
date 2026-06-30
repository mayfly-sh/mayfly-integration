#!/usr/bin/env python3
"""Authenticated helper probe (helper-socket v1 framing).

Connects to the helper UDS, sends a length-prefixed (u32 BE) compact-JSON
request carrying the capability token, and verifies the response is ok. Run as
root or the mayfly uid (SO_PEERCRED). Used by the managed-host healthcheck
(default `ping`, which also requires a helper_version) and by the 010C e2e suite
(`verify_state`, which asserts the helper's VerifyState passes after an apply).
Mirrors mayfly-helper's contracts/helper-socket.json — TEST tooling only.

Usage: helper-ping.py [ping|verify_state]   (default: ping)
"""
import json
import os
import socket
import struct
import sys

# Map the friendly CLI argument to the snake_case wire op (helper protocol).
# `bad_token` is a NEGATIVE probe (010D): it sends a wrong capability token and
# succeeds (exit 0) only when the live helper REJECTS it (fail-closed auth).
OPS = {
    "ping": "ping",
    "verify_state": "verify_state",
    "verifystate": "verify_state",
    "bad_token": "ping",
    "badtoken": "ping",
}

SOCKET_PATH = os.environ.get("MAYFLY_HELPER_SOCKET_PATH", "/run/mayfly/helper.sock")
TOKEN_PATH = os.environ.get("MAYFLY_HELPER_TOKEN_PATH", "/etc/mayfly-agent/helper.token")
PROTOCOL_VERSION = 1
MAX_BODY = 1024 * 1024


def read_token():
    with open(TOKEN_PATH, encoding="utf-8") as fh:
        return fh.read().strip()


def send_frame(sock, body: bytes):
    if len(body) > MAX_BODY:
        raise ValueError("body too large")
    sock.sendall(struct.pack(">I", len(body)) + body)


def read_frame(sock) -> bytes:
    header = b""
    while len(header) < 4:
        chunk = sock.recv(4 - len(header))
        if not chunk:
            raise ConnectionError("closed while reading length")
        header += chunk
    (length,) = struct.unpack(">I", header)
    if length > MAX_BODY:
        raise ValueError("declared body too large")
    body = b""
    while len(body) < length:
        chunk = sock.recv(length - len(body))
        if not chunk:
            raise ConnectionError("closed while reading body")
        body += chunk
    return body


def main() -> int:
    arg = (sys.argv[1] if len(sys.argv) > 1 else "ping").lower()
    op = OPS.get(arg)
    if op is None:
        print(f"unknown op: {arg!r} (expected ping|verify_state|bad_token)", file=sys.stderr)
        return 2

    negative = arg in ("bad_token", "badtoken")
    token = "mf_invalid_token_for_negative_probe_0000000000" if negative else read_token()
    request = json.dumps(
        {"protocol_version": PROTOCOL_VERSION, "token": token, "op": op},
        separators=(",", ":"),
    ).encode("utf-8")

    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(4)
            sock.connect(SOCKET_PATH)
            send_frame(sock, request)
            response = json.loads(read_frame(sock).decode("utf-8"))
    except Exception as exc:  # noqa: BLE001
        if negative:
            # Connection reset / no usable response is also a valid rejection.
            print(json.dumps({"svc": "helper-probe", "op": "bad_token",
                              "rejected": True, "detail": str(exc)}))
            return 0
        raise

    if negative:
        if response.get("ok"):
            print(f"SECURITY: helper accepted an invalid token: {response}", file=sys.stderr)
            return 1
        print(json.dumps({"svc": "helper-probe", "op": "bad_token", "rejected": True}))
        return 0

    if not response.get("ok"):
        print(f"helper {op} not ok: {response}", file=sys.stderr)
        return 1
    # Ping additionally carries the helper version; VerifyState does not.
    if op == "ping" and not response.get("helper_version"):
        print(f"helper ping missing version: {response}", file=sys.stderr)
        return 1
    print(json.dumps({"svc": "helper-probe", "op": op, "ok": True,
                      "helper_version": response.get("helper_version")}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001 - probe: any failure is unhealthy
        print(f"helper ping failed: {exc}", file=sys.stderr)
        sys.exit(1)
