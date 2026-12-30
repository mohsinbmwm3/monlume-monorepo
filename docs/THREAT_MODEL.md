# Threat model (initial)

Owner for all risks: Mohsin (until named otherwise). Status: design-level plus local tests; nothing validated on AWS.

| Threat | Controls | Tests | Remaining risk |
| --- | --- | --- | --- |
| Broken object-level authorization (read/write another user's record) | Subject-only identity, tenant-prefixed keys, tenant-scoped reference checks, no scans | cross-tenant sync/overview/idempotency/reference tests | DynamoDB key construction unverified on real service; future endpoints must follow the same pattern |
| Token theft / replay | 10-minute access tokens, rotating refresh tokens, step-up sign-in for export and deletion, HTTPS only, no tokens in logs, revocation enabled on client | log-redaction tests | Stolen token works until expiry; no device binding |
| Stale tokens after logout/deletion | Backend status check on every request; deleted marker | freeze + purge tests | Stateless validation of unrelated routes at gateway only; revocation lag up to token lifetime for read-only gateway checks (backend still denies) |
| Identity linking / account takeover | Identity = `sub`; no email merging; Cognito MFA optional | n/a (no linking code) | MFA not enforced; federation not configured; recovery flow risk |
| Forged/malicious sync data | Strict schemas, bounds, enum/ID/date/amount validation, reference + currency checks, quotas | many validation tests | Semantic lies (wrong but valid numbers) cannot be detected; derived views flag unverified/incomplete data |
| Malicious file imports | Not implemented (no uploads in Phase 1) | n/a | Must design quarantine/malware scanning before statement import |
| Logging leaks | Allowlisted logger, JSON access-log format w/o IP/headers/body | redaction + template tests | Lambda platform logs and SDK debug must stay off |
| Overprivileged roles | Inline least-privilege; no Scan/Delete/wildcards; SSM read on one parameter | template test | Review actual deployed policy |
| Dependency compromise | Pinned exact versions, lockfile, `npm audit`, bundled | audit run | No SBOM, no provenance, no install-script policy yet |
| Prompt injection | No AI features exist; `InsightProvider` boundary only | n/a | Must design allowlisted read-only tools before enabling |
| Cost abuse / DoS | Gateway throttle (10 rps, burst 20), Lambda reserved concurrency, per-subject limit, body ≤128 KiB, page ≤100, quotas, alarms, budget | rate-limit, size tests | Throttles/budgets are not hard caps; HTTP API has no WAF; anonymous traffic can reach only `/health` and the authorizer |
| Availability | Stateless Lambda, on-demand DynamoDB | contention tests | Single region; per-tenant revision counter serializes writes |
| Backup & restore | PITR on data table, Retain policy | none | Restore never exercised; restored state may be behind client cursors (410 RESYNC handles) |
| Deletion | Immediate freeze; scheduled purge worker with retries; minimal deleted marker | lifecycle tests | Purge worker implemented (retries, alarm); not run on AWS; PITR retains data up to 35 days after deletion (document to users) |
| Replay / duplicate mutations | Idempotency table w/ payload hash | idempotency tests | 90-day horizon: older retries re-evaluate (conflict) rather than silently duplicate |
| Cursor tampering / cross-tenant cursor | HMAC bound to subject + revision | cursor tests | Key rotation procedure not defined |
