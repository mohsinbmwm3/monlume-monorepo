# Data retention

Implemented and tested locally (in-memory and DynamoDB-compatible endpoint). Not run on AWS.

| Data | Where | Retention |
| --- | --- | --- |
| Financial records and tombstones | Data table `REC#` | Until account deletion |
| Change log | Data table `CHG#` | Preserved in Phase 1 (bounded by 10,000-record quota per tenant). Compaction needs a full-resync protocol first (`minRetainedRevision` + 410) |
| Idempotency entries | Ops table | 90 days via TTL; documented retry horizon |
| Rate counters | Ops table | Minutes (per-minute limiter) to 2 days (export counter) via TTL |
| Export jobs | Ops table | Valid 24 hours, then `EXPORT_EXPIRED`; removed on wipe or deletion |
| Consent record | Data table `META` | Version and timestamp, kept after a cloud wipe, removed to a minimal marker on account deletion |
| Account marker (subject, status, timestamps) | Data table `META` | Kept after deletion in minimal non-financial form solely to prevent revival by stale tokens |
| Logs | CloudWatch | 14 days default, configurable; no bodies/tokens/amounts |
| Backups | DynamoDB PITR | Up to 35 days; deleted data persists in backups until they expire |
| Stack deletion | CloudFormation | Data table and user pool use `RetainExceptOnCreate` (removed only if their first creation rolls back); deleting the stack never deletes user data. User-data deletion is a separate, audited procedure |

## Deletion and wipe

`DELETE /v1/account` (recent auth required) freezes the account at once and schedules a purge job. `DELETE /v1/sync/data` disables sync at once and schedules a cloud wipe; the account stays.

A scheduled worker (`rate(15 minutes)`, reserved concurrency 1) finds due jobs through a sparse index. Each run is idempotent and resumable. Failures retry with backoff from 5 minutes doubling to 6 hours, up to 8 attempts, storing only the error class. After the last attempt the job is marked `failed` and the Lambda errors so the alarm fires. A wipe removes records, changes, idempotency, export and rate rows and increments the epoch. Account deletion removes the same and leaves a minimal `deleted` marker.

Expected timing under normal operation: purge starts within 15 minutes. Backups (PITR, up to 35 days) keep deleted data until they expire; tell users.

## Export

`POST /v1/account/export` (recent auth, 3 per day) then `GET /v1/account/export/{exportId}` pages live records with a signed cursor. No files, buckets or URLs. Tombstones are excluded.
