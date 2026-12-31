# Sync architecture review

Sync is optional. A MonLume user can use the iOS app with no account; cloud sync starts only after an explicit, versioned opt-in (`PUT /v1/sync/consent`). Local data stays the working store.

## Model

- Per-tenant contiguous `revision` and an `epoch` (bumped by a cloud wipe).
- One mutation commits as one DynamoDB transaction of four distinct items: record (conditional on version), tenant meta (conditional on revision, epoch, active status, sync enabled, quota), change-log entry, idempotency entry (ops table, 90-day TTL).
- Server versions decide conflicts. Client clocks never order anything.
- Deletes are tombstones. A deleted id cannot be recreated; clients use a new id.
- Statement, correction and source document records are insert-only (`IMMUTABLE_RECORD`). A second statement for the same card and period end is rejected (`DUPLICATE_STATEMENT`). That check is not transactional, so two simultaneous first pushes could both pass; the later derived views deduplicate and flag this.

## Scenarios

| Scenario | Behaviour | Tested |
| --- | --- | --- |
| Device offline for weeks | Outbox replays with original `mutationId`s. Within 90 days, duplicates return the original result. After 90 days the idempotency row is gone, so a replay is re-evaluated: a create of an existing id gives `conflict`, never a silent duplicate. | sync, lifecycle |
| Interrupted push | Retry the same body with the same `mutationId`: `duplicate` with the first result. Same id with a different body: `IDEMPOTENCY_KEY_REUSED`. Each mutation in a batch is independent, so a half-applied batch is safe to resend whole. | sync, sync-robustness |
| Interrupted pull | The cursor advances only when the client persists it. Re-pulling the same cursor returns the same page. | sync |
| Expired or invalid cursor | 410 `RESYNC_REQUIRED` for: older epoch (cloud wipe), cursor ahead of the server (restored backup), cursor below `minRetainedRevision`. Tampered or foreign cursors are rejected as invalid. The 410 body names `/v1/sync/snapshot`. | sync-robustness |
| Full resync | `GET /v1/sync/snapshot` pages live records with a signed token and returns `snapshotRevision` plus `resumeCursor`. Pull from `resumeCursor` to pick up changes made during the snapshot. | sync-robustness |
| Two devices edit one record | Second writer gets `conflict` with `serverRecord`. Client resolves (user choice), resends with `baseVersion = serverRecord.version` and a new `mutationId`. | sync |
| Concurrent pushes from one tenant | Revision counter serializes. Losers see `ContentionError`, retried up to 6 times, then `CONTENTION` (client retries the same mutation). | sync, DynamoDB suite |
| Cloud wipe while a device is offline | Epoch increments. The device's cursor and pushes fail with 410 or `SYNC_NOT_ENABLED`; the user must re-consent and re-upload from local data. | lifecycle |
| Consent version changes | `CONSENT_VERSION_MISMATCH` until the client shows the new text and re-sends consent. | lifecycle |
| Schema migration | Each record stores `schemaVersion`. Reads run `upgradeData` lazily through the `MIGRATIONS` registry (empty today; supported versions `[1]`). Unknown future versions are rejected on push. | sync-robustness |

## Rules for future changes

1. A schema change adds a migration step and a fixture before it ships. Never rewrite stored records in place without a migration test.
2. Change-log compaction is not implemented. Before enabling it, set `minRetainedRevision` atomically with the deletion and test the snapshot path against a stale cursor.
3. A restore from PITR can move the server behind client cursors. That surfaces as 410 (cursor ahead), by design.
4. Quotas: 25 mutations per push, 128 KiB body, page at most 100, 10,000 records per tenant.

## Known limits

- The unique-statement check is a read-then-write.
- Live export and snapshot are not point-in-time consistent; they are paged reads of live data and say so in their manifest.
- Conflict resolution is manual (user choice). There is no field-level merge.

## Imported records (added 31 Dec 2026, not deployed)

`schemaVersion` stays 1: every addition is optional or a new kind. The deployed stack does not have them yet.

| Need | Where it lives |
|---|---|
| Where a document came from, when, and duplicate detection | `sourceDocument.provider`, `importedAt`, `contentSha256` |
| Minimum due, credit limit, available limit as printed | `statement.minimumDueMinor`, `creditLimitMinor`, `availableLimitMinor` (signed) |
| Monthly history | Existing `statement` and `balanceSnapshot` records; history is calculated from them, not stored again |
| Bank transactions | New kind `bankTransaction`, linked to `bankAccount` |
| Card issuer and last four digits | Existing `creditCard.issuer` and `maskedSuffix` |
| Import history, processing status, undo information, email state | Not in the contract. These describe one device and stay there |

**Compatibility.** Schemas are strict, so an older server refuses unknown kinds and fields. `/v1/me` lists `bankTransactions` and `statementDetails` in `capabilities`, and the app sends neither unless it is listed. An app from before this change can't read `bankTransaction`; update every device before turning bank transactions on.

**Consent.** Bank transactions are uploaded only after a second, separate choice in the app. Turning it off stops new uploads and does not delete earlier ones.

**Never sent:** email messages, addresses or IDs, attachments, PDF files, file names, passwords, message text, Google tokens. Strict schemas refuse unknown fields.

**Quota.** One ledger record per bank transaction. Four cards and two accounts at 80 rows a month are about 480 rows a month; card rows are stored inside their statement, so a year is roughly 1,900 bank transactions plus about 220 other records. If every row were its own record it would be about 5,900. The limit is therefore 10,000 (was 5,000). At 25 records per push and 120 requests a minute, 10,000 records need 400 pushes, a little over three minutes at best. `GET /v1/overview` loads all of a tenant's records, so its cost grows with this quota; measure it on the deployed stack before relying on it.
