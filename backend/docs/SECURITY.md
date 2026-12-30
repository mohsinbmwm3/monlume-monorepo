# Security

The current control register, OWASP mapping and open findings are in `SECURITY_REVIEW.md`. Token lifecycle: `AUTHENTICATION.md`. Per-route policy: `AUTHORIZATION_MATRIX.md`. This page keeps the control-to-test table and the no-live-data rules.

This is a **scaffold**, not a certified or production-secure system. Using AWS services does not prove security. No real data may be processed until the pre-beta gates in section 5 are met.

## Controls implemented (with tests)
| Control | Where | Test |
| --- | --- | --- |
| All routes except `GET /health` require authorizer context; fail closed | `auth/context.ts`, `api/app.ts` | `integration/auth.test.ts` |
| Rejects ID tokens, wrong issuer/client, expired, bad subject, missing scope claim | `auth/context.ts` | same |
| Separate read/write scopes, re-checked in handler; no substring scope tricks | `requireScope` | same |
| Identity never read from headers/query/body | router | same |
| Tenant-scoped storage keys, references and idempotency | repositories, engine | `integration/sync.test.ts` |
| Signed tenant-bound cursor, tamper/foreign/garbage rejected | `security/cursor.ts` | `unit/security.test.ts`, sync tests |
| Strict schemas (unknown fields rejected), bounded sizes, exact money | `sync/schemas.ts` | sync tests |
| Sanitized errors (no values echoed), generic 500 | `api/errors.ts` | auth + sync tests |
| Allowlisted logging; redaction tested | `security/logger.ts` | auth + security tests |
| no-store, nosniff, HSTS, CSP, no CORS | `security/headers.ts` | auth tests |
| Per-subject rate limit | `api/app.ts` | auth tests |
| Account freeze/deletion, no revival by stale token | `sync/lifecycle.ts` | `integration/lifecycle.test.ts` |
| Cloud sync opt-in; routes 403 until consent | `api/app.ts` | `integration/lifecycle.test.ts` |
| Purge and wipe: idempotent, retried with backoff, error class only | `sync/lifecycle.ts` | `integration/lifecycle.test.ts`, `integration/dynamodb-repo.test.ts` |
| Export: recent auth, 3 per day, signed cursor bound to subject | `sync/export.ts` | `integration/lifecycle.test.ts` |
| Local-auth bypass cannot deploy (guards + bundle check + template test) | `config`, `scripts/bundle.mjs` | security, template, local-server tests |

## Not yet done (explicit gaps)
- DynamoDB semantics checked only against moto's DynamoDB server, not real DynamoDB Local or AWS; real Cognito/API Gateway behaviour unverified (no deployment). See SECURITY_REVIEW.md and PRIVACY_AND_ENCRYPTION.md.
- Refresh-token rotation, MFA enforcement policy, Google/Apple federation, advanced threat protection.
- Purge and export are implemented but unexercised on AWS; backup-expiry procedure and restore test; incident response; WAF/edge (HTTP API has no WAF); customer-managed KMS; SBOM and provenance.
- Dependency scan: `npm audit --omit=dev` reported 0 vulnerabilities at build time (advisory databases change; re-run in CI).
- `scripts/scan-secrets.mjs` is a heuristic scan, not a substitute for a dedicated secrets scanner.

## No-live-data rules
Fictional data only in repo, fixtures, examples and tests. No real accounts, statements, email, tokens or credentials. Never put real data into the local server or dev stack. Do not collect card numbers, bank credentials, PIN, OTP or CVV.

## Security review checklist (before any dev deployment)
- [ ] `npm run check` green on Node 24; `npm audit` clean or accepted
- [ ] `sam validate --lint` and cfn-lint clean
- [ ] Cursor key created as SSM SecureString out-of-band; never in repo or template
- [ ] Cognito callback/logout URIs exact; PKCE enforced by client type; token lifetimes confirmed
- [ ] Negative auth tests re-run against the real stack (no token, ID token, wrong client, read-only token on write route, expired)
- [ ] Two-user isolation test against the real stack
- [ ] Logs inspected for absence of bodies/tokens/amounts
- [ ] IAM policy diff reviewed; no wildcard actions/resources
- [ ] Budget and alarm subscriptions confirmed
