# Integration fixtures (TEST ONLY)

Deterministic, repo-tracked inputs that make integration runs reproducible.

> SECURITY: every value here is a **test-only** fixture. None of these tokens,
> passphrases, keys, or identities is secret or may be reused in any real
> deployment. They exist solely to make the local Docker environment
> deterministic (ADR-0014 §16).

| Fixture | Used by | Purpose |
|---|---|---|
| `github-identity.json` | `mock-github` | deterministic Device-Flow identity + access token + org/team membership |
| `BUNDLE_SIGNING_KEY` (in `.env`) | `mayfly-server` | fixed Ed25519 bundle-signing seed (base64 32 bytes) → reproducible bundle signatures |
| `CA_STORAGE_PASSPHRASE` (in `.env`) | `mayfly-server` | fixed CA-key storage passphrase |
| `MAYFLY_AGENT_ENROLLMENT_TOKEN` (in `.env`) | `mayfly-agent` | structurally-valid (`mf_enroll_…`) token so the agent boots; enrollment is **not** completed in 010B |

Fixed CA *keypair* import (for a reproducible bundle fingerprint) is deferred to
milestone 010C; in 010B the server auto-bootstraps its first CA and the
fingerprint is not asserted.
