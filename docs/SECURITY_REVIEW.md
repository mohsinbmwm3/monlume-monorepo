# Backend security review

Reviewer: the author of the code (self review). This is not an independent assessment, a penetration test, or a compliance audit. Nothing has been deployed, so every finding below is about code and template, not a running system.

## Reviewed

Authentication context, authorization and scopes, tenant isolation, input validation, idempotency, sync consent gating, account deletion and purge, export, logging, headers, rate limiting, SAM template (IAM, log groups, alarms), dependencies, local-only code boundary.

## Findings

| # | Severity | Finding | Status |
| --- | --- | --- | --- |
| 1 | High | Cloud data is plaintext to the backend (no E2EE). | Open, owner decision; documented in PRIVACY_AND_ENCRYPTION.md |
| 2 | High | Real Cognito, API Gateway authorizer and DynamoDB behaviour untested. | Open until a dev deployment is approved |
| 3 | Medium | HTTP API cannot attach WAF. | Open; decide REST API or edge before release |
| 4 | Medium | Customer-managed KMS deferred. | Open; decision pending review |
| 5 | Medium | Statement uniqueness check is not transactional. | Accepted; views deduplicate and flag |
| 6 | Medium | Export is live paged reads, not a point-in-time snapshot. | Accepted; manifest says `consistency: live` |
| 7 | Medium | Cursor signing key rotation procedure undefined. | Open |
| 8 | Low | Purge worker failure stops after 8 attempts and relies on the Errors alarm and an operator. | Accepted; runbook needed |
| 9 | Low | MFA and refresh-token rotation policy not enforced. | Open |
| 10 | Low | Secret scan is heuristic only. | Accepted; add a dedicated scanner in CI |
| 11 | Info | Dependency audit: 0 vulnerabilities (prod and dev) at review time. | Re-run in CI |

## Fixed during this review

- Sync, overview, audit and cost-of-credit routes now require explicit opt-in (`SYNC_NOT_ENABLED`).
- Recent authentication (300 seconds) required for account delete, export and cloud wipe.
- Purge stores only the error class, never messages or data.
- Demo provenance is rejected outside the local stage, including nested statement lines.
- Reversals cannot erase unmatched charges.
- Purge Lambda has its own least-privilege role, reserved concurrency 1 and no HTTP event; template tests enforce this.

## Verified controls

Listed in SECURITY.md with the test for each. The suite runs on the in-memory repository and, separately, on a DynamoDB-compatible endpoint (moto).

## Not verified

Real DynamoDB Local or DynamoDB behaviour, real AWS, IAM policy simulation, load, penetration tests, iOS code.
