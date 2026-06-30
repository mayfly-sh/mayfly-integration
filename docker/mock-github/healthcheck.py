#!/usr/bin/env python3
"""Container healthcheck for mock-github: GET /healthz must return 200."""
import sys
import urllib.request

URL = "http://localhost:8080/healthz"

try:
    with urllib.request.urlopen(URL, timeout=2) as resp:
        sys.exit(0 if resp.status == 200 else 1)
except Exception as exc:  # noqa: BLE001 - healthcheck: any failure is unhealthy
    print(f"mock-github unhealthy: {exc}", file=sys.stderr)
    sys.exit(1)
