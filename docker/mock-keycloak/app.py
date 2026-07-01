#!/usr/bin/env python3
"""Deterministic Keycloak / generic-OIDC stand-in for the Mayfly integration env.

Milestone 014B. Implements the subset of a Keycloak realm that `mayfly-server`'s
Keycloak provider consumes (see mayfly-server/src/auth/keycloak/*):

  GET  {realm}/.well-known/openid-configuration  -> OIDC discovery
  GET  {realm}/protocol/openid-connect/certs     -> JWKS (RS256 public key)
  POST {realm}/protocol/openid-connect/auth/device -> device authorization (RFC 8628)
  POST {realm}/protocol/openid-connect/token     -> device-grant poll -> signed JWT
  GET  /healthz                                  -> liveness
  POST /mint  (TEST-ONLY)                         -> fabricate an arbitrary token
                                                    for negative tests (expired,
                                                    wrong issuer, bad principal…)

The signing key is an ephemeral RSA-2048 key generated at startup; the JWKS is
derived from it, so the server verifies real RS256 signatures — exactly the path
the in-crate `TestIdp` unit tests exercise, but assembled for the live platform.

Deterministic: the device grant approves immediately (no pending/slow_down), and
the minted access token's `preferred_username` defaults to the authorized
integration user so deny-by-default authorization admits it. TEST ONLY.
"""
import base64
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

import jwt  # PyJWT
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives import serialization

LISTEN_HOST = os.environ.get("MOCK_KEYCLOAK_HOST", "0.0.0.0")
LISTEN_PORT = int(os.environ.get("MOCK_KEYCLOAK_PORT", "8080"))
# Canonical issuer. MUST equal mayfly-server's keycloak.issuer_url so discovery
# `issuer` == token `iss`. Realm is derived as the last `/realms/<realm>` segment.
ISSUER = os.environ.get(
    "MOCK_KEYCLOAK_ISSUER", "http://mock-keycloak:8080/realms/mayfly"
).rstrip("/")
# The authorized principal (aligns with the server allowlist / integration user).
USER = os.environ.get("MOCK_KEYCLOAK_USER", "integration-bot")
EMAIL = os.environ.get("MOCK_KEYCLOAK_EMAIL", f"{USER}@integration.test")
NAME = os.environ.get("MOCK_KEYCLOAK_NAME", "Integration Bot")
# Optional groups/roles for authorization coverage (space-separated).
GROUPS = [g for g in os.environ.get("MOCK_KEYCLOAK_GROUPS", "/engineering").split() if g]
REALM_ROLES = [r for r in os.environ.get("MOCK_KEYCLOAK_ROLES", "mayfly-user").split() if r]
KID = os.environ.get("MOCK_KEYCLOAK_KID", "mayfly-kc-1")
DEVICE_CODE = "integration-kc-device-code"
USER_CODE = "MAYF-KC01"

REALM_PATH = urlparse(ISSUER).path.rstrip("/")  # e.g. /realms/mayfly
WELL_KNOWN = f"{REALM_PATH}/.well-known/openid-configuration"
JWKS_PATH = f"{REALM_PATH}/protocol/openid-connect/certs"
DEVICE_PATH = f"{REALM_PATH}/protocol/openid-connect/auth/device"
TOKEN_PATH = f"{REALM_PATH}/protocol/openid-connect/token"

# --- ephemeral signing key + JWKS -------------------------------------------
_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
_PRIV_PEM = _KEY.private_bytes(
    encoding=serialization.Encoding.PEM,
    format=serialization.PrivateFormat.PKCS8,
    encryption_algorithm=serialization.NoEncryption(),
).decode("ascii")


def _b64u(value_int: int) -> str:
    raw = value_int.to_bytes((value_int.bit_length() + 7) // 8, "big")
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _jwks() -> dict:
    numbers = _KEY.public_key().public_numbers()
    return {
        "keys": [
            {
                "kty": "RSA",
                "use": "sig",
                "kid": KID,
                "alg": "RS256",
                "n": _b64u(numbers.n),
                "e": _b64u(numbers.e),
            }
        ]
    }


def _discovery() -> dict:
    return {
        "issuer": ISSUER,
        "authorization_endpoint": f"{ISSUER}/protocol/openid-connect/auth",
        "token_endpoint": f"{ISSUER}/protocol/openid-connect/token",
        "device_authorization_endpoint": f"{ISSUER}/protocol/openid-connect/auth/device",
        "userinfo_endpoint": f"{ISSUER}/protocol/openid-connect/userinfo",
        "jwks_uri": f"{ISSUER}/protocol/openid-connect/certs",
        "grant_types_supported": [
            "authorization_code",
            "urn:ietf:params:oauth:grant-type:device_code",
        ],
        "response_types_supported": ["code"],
        "subject_types_supported": ["public"],
        "id_token_signing_alg_values_supported": ["RS256"],
    }


def mint_token(overrides: dict | None = None) -> str:
    """Mint an RS256 access token. `overrides` replaces default claims and is used
    by the TEST-ONLY /mint endpoint to fabricate negatives (expired, wrong iss…)."""
    now = int(time.time())
    claims = {
        "iss": ISSUER,
        "sub": f"kc-{USER}",
        "preferred_username": USER,
        "email": EMAIL,
        "email_verified": True,
        "name": NAME,
        "aud": "account",
        "azp": "mayfly",
        "iat": now,
        "nbf": now,
        "exp": now + 300,
        "groups": GROUPS,
        "realm_access": {"roles": REALM_ROLES},
        "resource_access": {"mayfly": {"roles": ["operator"]}},
        "scope": "openid profile email",
    }
    if overrides:
        claims.update(overrides)
    return jwt.encode(claims, _PRIV_PEM, algorithm="RS256", headers={"kid": KID})


class Handler(BaseHTTPRequestHandler):
    server_version = "mock-keycloak/1.0"

    def _send(self, status, body, content_type="application/json"):
        payload = body if isinstance(body, bytes) else json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, fmt, *args):
        print(json.dumps({"svc": "mock-keycloak", "msg": fmt % args}), flush=True)

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/healthz":
            return self._send(200, {"status": "ok"})
        if path == WELL_KNOWN:
            return self._send(200, _discovery())
        if path == JWKS_PATH:
            return self._send(200, _jwks())
        return self._send(404, {"error": "not_found", "path": path})

    def do_POST(self):
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length else b""

        if path == DEVICE_PATH:
            return self._send(200, {
                "device_code": DEVICE_CODE,
                "user_code": USER_CODE,
                "verification_uri": f"{ISSUER}/device",
                "verification_uri_complete": f"{ISSUER}/device?user_code={USER_CODE}",
                "expires_in": 600,
                "interval": 1,
            })

        if path == TOKEN_PATH:
            form = parse_qs(raw.decode("utf-8", "replace"))
            device_code = (form.get("device_code") or [""])[0]
            # Deterministic immediate approval for the canonical device code.
            if device_code and device_code != DEVICE_CODE:
                return self._send(400, {"error": "invalid_grant"})
            return self._send(200, {
                "access_token": mint_token(),
                "token_type": "Bearer",
                "expires_in": 300,
                "scope": "openid profile email",
            })

        # TEST-ONLY: fabricate an arbitrary token for negative scenarios. Body is
        # a JSON object of claim overrides, e.g. {"exp": <past>} or
        # {"iss":"http://evil"} or {"preferred_username":"someone-else"}.
        if path == "/mint":
            try:
                overrides = json.loads(raw or b"{}")
                if not isinstance(overrides, dict):
                    raise ValueError("overrides must be an object")
            except Exception as exc:  # noqa: BLE001 - test helper
                return self._send(400, {"error": "bad_overrides", "detail": str(exc)})
            return self._send(200, {"access_token": mint_token(overrides)})

        return self._send(404, {"error": "not_found", "path": path})


def main():
    httpd = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), Handler)
    print(json.dumps({
        "svc": "mock-keycloak",
        "msg": "listening",
        "host": LISTEN_HOST,
        "port": LISTEN_PORT,
        "issuer": ISSUER,
        "user": USER,
        "kid": KID,
    }), flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
