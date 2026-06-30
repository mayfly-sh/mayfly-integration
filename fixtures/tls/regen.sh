#!/usr/bin/env bash
# Regenerate the TEST-ONLY integration TLS material (milestone 010F).
#
# Produces a tiny PKI used by the integration environment so the Mayfly server
# presents a CA-issued certificate with a CORRECT SAN for the in-network DNS
# name `mayfly-server`, and the agent + test-runner verify it against the CA —
# i.e. real rustls verification, no `allow_insecure_tls`, no `curl -k`.
#
#   ca.crt        — the test CA (trust anchor). Mounted into agent + test-runner.
#   server.crt    — server leaf, signed by the CA. Mounted into mayfly-server.
#   server.key    — server leaf private key. Mounted into mayfly-server.
#   ca.key        — the CA private key, kept ONLY so this script can re-issue.
#
# These are NON-SECRET, throwaway, test-only credentials (like everything under
# mayfly-integration/fixtures and .env.example). NEVER reuse them anywhere real.
#
# Validity is set very long (100 years) so the committed fixtures do not expire
# and runs stay deterministic. Re-run this script only to rotate the fixtures.
set -euo pipefail
cd "$(dirname "$0")"

DAYS=36500
SUBJ_CA="/CN=Mayfly Integration Test CA/O=Mayfly Integration (TEST ONLY)"
SUBJ_SRV="/CN=mayfly-server/O=Mayfly Integration (TEST ONLY)"

# --- CA -----------------------------------------------------------------------
openssl genpkey -algorithm ED25519 -out ca.key
openssl req -x509 -new -key ca.key -days "$DAYS" -subj "$SUBJ_CA" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -out ca.crt

# --- server leaf (SANs: the in-network DNS name + localhost loopbacks) --------
openssl genpkey -algorithm ED25519 -out server.key
chmod 0644 server.key  # test-only; the container mounts it read-only
openssl req -new -key server.key -subj "$SUBJ_SRV" -out server.csr
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -days "$DAYS" \
  -extfile <(printf '%s\n' \
    "basicConstraints=critical,CA:FALSE" \
    "keyUsage=critical,digitalSignature" \
    "extendedKeyUsage=serverAuth" \
    "subjectAltName=DNS:mayfly-server,DNS:localhost,IP:127.0.0.1,IP:0:0:0:0:0:0:0:1") \
  -out server.crt
rm -f server.csr ca.srl

echo "regenerated test TLS fixtures:"
ls -1 ca.crt server.crt server.key ca.key
echo "server cert SANs:"
openssl x509 -in server.crt -noout -ext subjectAltName
