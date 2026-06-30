# Deterministic GitHub stand-in (ADR-0014 §3). Pure Python stdlib, no pip deps.
# Build context is the repository root.
ARG PYTHON_IMAGE=python:3.12-slim-bookworm
FROM ${PYTHON_IMAGE}

WORKDIR /app

COPY mayfly-integration/docker/mock-github/app.py /app/app.py
COPY mayfly-integration/docker/mock-github/healthcheck.py /app/healthcheck.py
COPY mayfly-integration/fixtures/github-identity.json /app/github-identity.json

# Drop to a non-root user.
RUN useradd --system --no-create-home mockgh && chown -R mockgh:mockgh /app
USER mockgh

EXPOSE 8080
ENTRYPOINT ["python3", "/app/app.py"]
