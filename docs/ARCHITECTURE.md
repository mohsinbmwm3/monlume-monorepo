# Architecture

## Shape
Clients → API Gateway **HTTP API** (Cognito JWT authorizer, per-route scopes, throttling) → one modular Lambda (`src/handler.ts` → `createApp`) → DynamoDB (data table + short-lived ops table). No Function URL, VPC, NAT, queues, buckets or servers in Phase 1.

## Key decisions
- **Identity** is only the verified token `sub`. The handler re-checks issuer, client id, `token_use=access`, expiry, subject shape and scope (gateway route scopes match any-of), and fails closed on missing authorizer context. Auth/context code is the only place identity is read.
- **Tenant isolation**: every repository call takes the subject; the DynamoDB partition key is `USER#<sub>`. There is no scan and no cross-tenant query. References between records are resolved inside the same tenant, so another tenant's ids simply do not exist.
- **Money**: bigint minor units, decimal strings on the wire, same-currency arithmetic only, ratios in basis points. Unknown amounts are absent/null, never zero.
- **Sync**: per-tenant monotonic `revision` (contiguous). A mutation commits as one transaction of 4 distinct items: record (conditional on version), tenant meta (conditional on revision, status and quota), change-log entry, idempotency entry (ops table, `attribute_not_exists`, TTL 90 days). Server versions decide conflicts; no client-clock ordering. Deletes are tombstones; a deleted id cannot be reused.
- **Pull**: strongly consistent ordered query on the base table (`CHG#<revision>`), opaque HMAC cursor bound to tenant and revision. Cursor outside retained history, or ahead of the server, returns 410 `RESYNC_REQUIRED`. History is preserved (no compaction yet); per-tenant record quota 5000.
- **Partial success**: each mutation is evaluated independently, in order. Only accepted mutations are stored for idempotency (conflict/invalid are re-evaluated on retry). Contention retries are bounded (6); then `CONTENTION` (retry the same mutation).
- **Derived data** (`/v1/overview`, `/v1/audit/charges`) are pure functions over synced records with source ids; they are never user-editable.
- **Lifecycle**: `DELETE /v1/account` needs `monlume/write` plus `auth_time` ≤ 5 minutes; it freezes access immediately (status check on every request) and a deleted marker prevents revival by a stale token. `purgeAccount` exists and is tested against the in-memory and mocked DynamoDB repositories, but is **not yet wired to a worker/job**. Export is 501.
- **Boundaries for later work** (interfaces only, not implemented): `FinancialDataSource`, `StatementParser`, `InsightProvider`.

## Implemented vs planned
| Area | State |
| --- | --- |
| /health, /v1/me, push, pull, overview, charges audit, delete-account freeze | Implemented, tested (in-memory repo) |
| DynamoDB repository | Implemented; tested with a mocked client only (request shape, error mapping). **Not run against DynamoDB or DynamoDB Local** (download blocked here) |
| Rate limiter (per subject/minute) | Implemented (memory + DynamoDB); DynamoDB variant untested against real service |
| plan/preview, account/export | 501 by design |
| Purge job, export job, compaction/retention of change log | Planned |
| SAM template | Proposed; checked by static tests only; `sam validate --lint` **not run** (SAM CLI not installed) |
| Cognito Google/Apple federation, refresh-token rotation setting | Planned (needs verification against CloudFormation docs) |
| CMK/KMS, WAF/REST API edge | Evaluated in DEPLOYMENT.md, not in the template |

## Known limits
Response size for a 25-mutation batch with many conflicts can approach ~0.5 MB (each conflict returns the server record, ≤ 128 KiB request bounds each record); well under Lambda/API Gateway limits. A single tenant's revision counter serializes its writes (fine for one user's devices; heavy parallel writers see `CONTENTION`).
