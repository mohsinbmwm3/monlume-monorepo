# API guide

The authoritative contract is `openapi.yaml`; this page lists behaviours that are easy to miss.

- Money fields: decimal strings of integer minor units (`"28500000"` = INR 285,000.00). Omit unknown amounts; never send `"0"` for unknown.
- Create with `baseVersion: 0`. Edit with the last server `version`. On `conflict`, show the user the `serverRecord`, let them resolve, resend with `baseVersion = serverRecord.version` and a **new** `mutationId`.
- Retry network failures with the **same** `mutationId` and identical body; you get `duplicate` with the original result. Same id with a different body is `invalid` (`IDEMPOTENCY_KEY_REUSED`).
- `CONTENTION` conflict: retry the same mutation after a short backoff.
- Delete creates a tombstone; the id cannot be recreated. Use new ids for re-creation.
- Parent records (`bankAccount`, `creditCard`, `investmentHolding`) must be pushed before (or earlier in the same batch as) children; children must use the same currency as the parent.
- Pull: persist `nextCursor` only after applying the page. Your own pushes appear in pull; dedupe by `revision`. On 410 `RESYNC_REQUIRED` clear the cursor and rebuild.
- Limits: 25 mutations, 128 KiB body, page ≤ 100, 5000 records per user, 120 requests/minute per user (local mock is relaxed).
- Status codes: 200, 202 (delete), 400, 401, 403 (`INSUFFICIENT_SCOPE`, `REAUTH_REQUIRED`, `ACCOUNT_FROZEN`, `ACCOUNT_DELETED`), 404, 410, 413, 415, 429, 501, 500.
