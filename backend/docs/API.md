# API guide

The authoritative contract is `openapi.yaml`; this page lists behaviours that are easy to miss.

- Money fields: decimal strings of integer minor units (`"28500000"` = INR 285,000.00). Omit unknown amounts; never send `"0"` for unknown.
- Create with `baseVersion: 0`. Edit with the last server `version`. On `conflict`, show the user the `serverRecord`, let them resolve, resend with `baseVersion = serverRecord.version` and a **new** `mutationId`.
- Retry network failures with the **same** `mutationId` and identical body; you get `duplicate` with the original result. Same id with a different body is `invalid` (`IDEMPOTENCY_KEY_REUSED`).
- `CONTENTION` conflict: retry the same mutation after a short backoff.
- Delete creates a tombstone; the id cannot be recreated. Use new ids for re-creation.
- Parent records (`bankAccount`, `creditCard`, `investmentHolding`) must be pushed before (or earlier in the same batch as) children; children must use the same currency as the parent.
- Pull: persist `nextCursor` only after applying the page. Your own pushes appear in pull; dedupe by `revision`. On 410 `RESYNC_REQUIRED` clear the cursor and rebuild.
- Scopes: `monlume/read`, `monlume/write`, `monlume/export`, `monlume/account-delete`. Export, deletion and cloud wipe also need a sign-in within the last 5 minutes. See `AUTHORIZATION_MATRIX.md` and `AUTHENTICATION.md`.
- Errors: `{"error":{"code","message","requestId"}}`.
- Cloud sync is opt-in. `PUT /v1/sync/consent` with `state: enabled` and the current `consentVersion` (see `/v1/me` `sync.requiredConsentVersion`). Until then, sync-dependent routes return 403 `SYNC_NOT_ENABLED`.
- `DELETE /v1/sync/data` (recent auth) returns 202, disables sync and schedules the wipe. After a wipe, 410 `RESYNC_REQUIRED` and a new epoch mean: re-consent and re-upload from local data.
- Full resync: `GET /v1/sync/snapshot`, then pull from `resumeCursor`.
- Export: `POST /v1/account/export` then page `GET /v1/account/export/{exportId}` (valid 24 hours, 3 per day).
- Limits: 25 mutations, 128 KiB body, page ≤ 100, 10,000 records per user, 120 requests/minute per user (local mock is relaxed).
- Status codes: 200, 202 (delete), 400, 401, 403 (`INSUFFICIENT_SCOPE`, `REAUTH_REQUIRED`, `ACCOUNT_FROZEN`, `ACCOUNT_DELETED`, `SYNC_NOT_ENABLED`), 409 (`WIPE_IN_PROGRESS`); `CONSENT_VERSION_MISMATCH` is 400, 404, 410, 413, 415, 429, 501 (plan preview only), 500.
