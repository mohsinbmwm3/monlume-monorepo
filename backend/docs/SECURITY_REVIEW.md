# Backend security review

Reviewer: the author of the code (self review). This is not an independent assessment, a penetration test, or a compliance audit. Nothing is deployed, so findings concern code and template, not a running system. Baseline: commit `0065562`, reviewed again in Milestone C.

Status labels: **Verified locally**, **Awaiting AWS**, **Partial**, **Not implemented**, **Release blocker** (must be closed before any real user data).

## Control register

| Control | Status | Evidence |
| --- | --- | --- |
| Deny by default: every route except `GET /health` needs a scope; inventory enforced in CI | Verified locally | `tests/unit/authz-inventory.test.ts`, `AUTHORIZATION_MATRIX.md` |
| Gateway JWT authorizer on all protected routes, per-route scope | Awaiting AWS | `template.yaml`; `tests/aws/auth.aws.test.ts` |
| Gateway signature, issuer, audience and expiry verification | Awaiting AWS, **Release blocker** | Only the gateway verifies signatures |
| Handler re-validation: issuer, client, token type, expiry, lifetime, subject, scope | Verified locally | `auth.test.ts`, `authorization.test.ts` |
| ID token rejected | Verified locally; Awaiting AWS at the gateway | same |
| Separate read, write, export and account-delete scopes | Verified locally | `authorization.test.ts` |
| Recent sign-in for delete, export, cloud wipe | Verified locally | same |
| Cognito `auth_time` stays fixed across refresh | Awaiting AWS, **Release blocker** | Cognito behaviour |
| Step-up session limited to one sensitive scope | Awaiting AWS | Pool must honour per-request scope subsets |
| 10 minute access tokens, refresh rotation, revocation enabled, public client with PKCE | Awaiting AWS | `template.test.ts` checks the template only |
| Deleted and deletion-pending accounts blocked on every route, no revival by old token | Verified locally | `authorization.test.ts`, `lifecycle.test.ts` |
| Revoked or disabled user's access token valid until expiry (at most 10 minutes) | Partial, accepted | Stateless authorizer; documented in `AUTHENTICATION.md` |
| Cross-tenant isolation (keys, references, idempotency, exports, cursors) | Verified locally (in memory and DynamoDB-compatible endpoint) | `sync.test.ts`, `dynamodb-repo.test.ts`, `authorization.test.ts` |
| Sync opt-in enforced server-side | Verified locally | `lifecycle.test.ts` |
| Input validation, body, batch, page and quota limits | Verified locally | `sync.test.ts`, `authorization.test.ts` |
| Idempotency and replay protection (90 days) | Verified locally | `sync.test.ts` |
| Signed, tenant- and epoch-bound cursors; foreign key rejected | Verified locally | `security.test.ts`, `authorization.test.ts` |
| No sensitive values in logs or error bodies | Verified locally | `authorization.test.ts`, `security.test.ts` |
| `Cache-Control: no-store`, nosniff, HSTS, no CORS on handler responses | Verified locally | `auth.test.ts` |
| Gateway-generated errors (401 from the authorizer) lack those headers | Partial, accepted | They carry no user data |
| HTTPS only, TLS 1.2 or newer | Awaiting AWS | Default `execute-api` endpoint; no custom domain yet. Release blocker to confirm |
| No Function URL, VPC, wildcard IAM; purge role scoped to its table actions | Verified locally (template tests) | `template.test.ts` |
| Purge worker: idempotent, retried with backoff, alarm on permanent failure | Verified locally; alarm Awaiting AWS | `lifecycle.test.ts`, `dynamodb-repo.test.ts` |
| Export: scoped, recent sign-in, 3 per day, 24 hours, bound cursor | Verified locally | `lifecycle.test.ts`, `authorization.test.ts` |
| DynamoDB encryption at rest (AWS-managed key), PITR 35 days, Retain | Awaiting AWS | Template only |
| Customer-managed KMS | Not implemented (deferred) | `PRIVACY_AND_ENCRYPTION.md` |
| Cursor key in SSM SecureString; rotation | Partial | Rotation procedure below; no dual-key support |
| Envelope encryption for provider credentials | Not implemented (design only) | `PRIVACY_AND_ENCRYPTION.md` |
| End-to-end encryption | Not implemented; owner decision (server-readable this milestone) | `PRIVACY_AND_ENCRYPTION.md` |
| WAF or edge protection | Not implemented, **Release blocker** before general release | HTTP API cannot attach WAF |
| MFA enforcement | Not implemented | Pool is MFA optional |
| Dependency audit (0 findings) and pinned versions; CI workflow without AWS credentials | Verified locally; CI Awaiting first run | `npm audit`, `.github/workflows/ci.yml` |
| SBOM, provenance, install-script policy | Not implemented | |
| Official DynamoDB Local run | Not verified, **Release blocker** | Run `npm run test:ddb` on a machine with Docker |
| Independent review, restore test, incident runbook | Not implemented, **Release blocker** | |

## OWASP API Security Top 10 (2023)

| Risk | Assessment |
| --- | --- |
| API1 Broken object-level authorization | Tenant id comes only from the verified `sub`; keys are tenant-prefixed; no scans; ids from other tenants resolve to nothing; export ids and cursors are bound to the subject. Tested. |
| API2 Broken authentication | Delegated to Cognito and the gateway; handler re-validates claims; no custom auth. Signature verification awaits AWS. |
| API3 Broken object property level authorization | Strict schemas reject unknown fields; server-owned fields (version, revision) cannot be set by clients. |
| API4 Unrestricted resource consumption | Throttle 10 rps, Lambda concurrency cap, per-subject 120 per minute, body 128 KiB, batch 25, page 100, 10,000 records, export 3 per day. Budgets and alarms are monitors, not caps. |
| API5 Broken function-level authorization | Per-route scopes, plus recent sign-in for sensitive routes; inventory test. |
| API6 Unrestricted access to sensitive business flows | Export and deletion are rate-limited or need step-up; consent versioned. |
| API7 SSRF | The API makes no outbound requests. |
| API8 Security misconfiguration | Template guardrail tests; no CORS; no Function URL; generic errors. Real configuration awaits AWS. |
| API9 Improper inventory management | Generated authorization matrix and OpenAPI, both drift-tested against the route table and template. |
| API10 Unsafe consumption of APIs | No third-party APIs are consumed. |

## Cursor key rotation (procedure)

The SSM parameter holds one key. To rotate: create the new version, redeploy or wait for Lambda cold starts, accept that outstanding cursors fail with 400 `INVALID_CURSOR`. Clients treat that as a resync (documented in `IOS_INTEGRATION.md`). Rotate on suspected exposure and at least yearly. Dual-key verification is not implemented.

## Deployment pipeline (Milestone E2)

The execution role cannot change itself, the boundary or the deployer policies, cannot remove or swap the boundary, and manages only two exact role ARNs. Change sets require the exact reviewed ARN and digest. Status: **Verified locally** (policy evaluator tests); AWS behaviour **Awaiting AWS**. See `DEPLOYMENT.md` sections 4, 9 and 11.

## Open findings

| # | Severity | Finding | Status |
| --- | --- | --- | --- |
| 1 | High | Cloud data is plaintext to the backend | Accepted for this milestone; labelled in consent |
| 2 | High | Nothing validated on real AWS | Release blocker |
| 3 | High | `auth_time` after refresh and step-up scope behaviour unproven | Release blocker |
| 4 | Medium | No WAF | Release blocker before general release |
| 5 | Medium | Statement uniqueness check is not transactional | Accepted; views flag duplicates |
| 6 | Medium | Export is a live read, not a point in time | Accepted; manifest says so |
| 7 | Medium | Purge failure after 8 attempts needs an operator | Accepted; runbook needed |
| 8 | Low | Cognito identity not deleted with the account | Partial |
| 9 | Low | Secret scan is heuristic | Accepted; add a dedicated scanner |

## Not verified

Real DynamoDB Local, real AWS (Cognito, authorizer, TLS policy, KMS, alarms), IAM policy simulation, load, penetration tests, iOS code.
