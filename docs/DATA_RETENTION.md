# Data retention (proposal, not implemented end to end)

| Data | Where | Retention |
| --- | --- | --- |
| Financial records and tombstones | Data table `REC#` | Until account deletion |
| Change log | Data table `CHG#` | Preserved in Phase 1 (bounded by 5000-record quota per tenant). Compaction needs a full-resync protocol first (`minRetainedRevision` + 410) |
| Idempotency entries | Ops table | 90 days via TTL; documented retry horizon |
| Rate counters | Ops table | ~5 minutes via TTL |
| Account marker (subject, status, timestamps) | Data table `META` | Kept after deletion in minimal non-financial form solely to prevent revival by stale tokens |
| Logs | CloudWatch | 14 days default, configurable; no bodies/tokens/amounts |
| Backups | DynamoDB PITR | Up to 35 days; deleted data persists in backups until they expire |
| Stack deletion | CloudFormation | Data table and user pool use `Retain`; deleting the stack never deletes user data. User-data deletion is a separate, audited procedure |

Deletion flow: `DELETE /v1/account` (re-auth required) → status `deletion_pending` (immediate freeze) → purge job removes records, changes, idempotency rows, rate rows → status `deleted`. Export (not built) must be user-scoped, short-lived and never log URLs.
