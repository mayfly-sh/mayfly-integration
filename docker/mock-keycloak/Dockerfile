# Deterministic Keycloak / generic-OIDC stand-in (014B). Unlike mock-github
# (pure stdlib), this mock must produce REAL RS256-signed JWTs + a JWKS the
# server verifies, so it depends on PyJWT + cryptography. Build context is the
# repository root.
ARG PYTHON_IMAGE=python:3.12-slim-bookworm
FROM ${PYTHON_IMAGE}

WORKDIR /app

# Test-image dependencies: JWT signing + RSA key/JWKS derivation. Pinned for
# reproducibility; TEST ONLY (never part of any production image).
RUN pip install --no-cache-dir "PyJWT==2.9.0" "cryptography==43.0.1"

COPY mayfly-integration/docker/mock-keycloak/app.py /app/app.py
COPY mayfly-integration/docker/mock-keycloak/healthcheck.py /app/healthcheck.py

# Drop to a non-root user.
RUN useradd --system --no-create-home mockkc && chown -R mockkc:mockkc /app
USER mockkc

EXPOSE 8080
ENTRYPOINT ["python3", "/app/app.py"]
