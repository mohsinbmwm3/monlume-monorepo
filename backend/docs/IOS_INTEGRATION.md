# iOS integration guide

You can start without AWS: run the mock (`npm run local`, http://127.0.0.1:8787) or read `docs/examples/*.json` (generated from real handler output; fictional). `docs/openapi.yaml` is authoritative. The iOS repo has not been modified and no Swift was built against this contract.

## 1. Money: decimal strings

Every `*Minor` field on the wire is a JSON **string** of integer minor units (paise), for example `"28500000"` = INR 285,000.00. Negative values are allowed (reversals, deficits).

Rules for the adapter:

- Decode: accept only `^-?(0|[1-9][0-9]{0,13}|100000000000000)$`, then `Int64(string)`. The bound equals the app's `Money.maxInputPaise`. Reject anything else: decimal points, exponents, `+`, leading zeros, spaces, locale separators.
- Encode: `String(value)` from `Int64`. Never `Double`, `Float`, `NSNumber`, `NumberFormatter` or `Decimal(string:)` for canonical values.
- Unknown amounts are omitted or null. Never send `"0"` for unknown.
- Ratios (`*Bps`) are integers for display only.

```swift
// Sketch only (not compiled). Put in the DTO layer, not in domain models.
struct MinorString: Codable {
    let value: Int64
    init(_ value: Int64) { self.value = value }
    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard s.range(of: #"^-?(0|[1-9][0-9]{0,13}|100000000000000)$"#, options: .regularExpression) != nil,
              let v = Int64(s) else { throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "invalid minor amount") }
        value = v
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(String(value)) }
}
```

## 2. Local-first and consent

- The app works fully with no account. Do not call the API until the user opts in to sync.
- Sign in, then `GET /v1/me`. If `sync.state` is not `enabled`, show the consent text (see `PRIVACY_AND_ENCRYPTION.md`: server-readable, not end-to-end encrypted), then `PUT /v1/sync/consent {"state":"enabled","consentVersion": sync.requiredConsentVersion}`.
- A new `requiredConsentVersion` returns 400 `CONSENT_VERSION_MISMATCH`: show the new text, resend.
- Turning sync off: `PUT /v1/sync/consent {"state":"disabled", ...}`, then offer `DELETE /v1/sync/data` (needs a fresh sign-in, returns 202).
- **Never upload demo data.** `provenance: demo` is rejected outside the local stage. Keep demo records in a separate local store and exclude them from the outbox.

## 3. Authentication

See `AUTHENTICATION.md`. Summary for the client:

1. `ASWebAuthenticationSession` to the Cognito hosted UI, authorization code with PKCE S256, random `state` and `nonce`, exact callback `monlume://auth/callback`. Request `monlume/read monlume/write`.
2. Send the access token only. Keep the refresh token in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), the access token in memory.
3. Refresh about 60 seconds before the 10 minute expiry, using the Cognito OAuth token endpoint (`grant_type=refresh_token`); the password and `REFRESH_TOKEN_AUTH` API flows are not enabled. Request `openid monlume/read monlume/write`. **Refresh tokens rotate**: write the new refresh token to Keychain before using the new access token, and never reuse the old one (a 10 second retry grace exists for lost responses).
4. On 401: refresh once, retry once. If refresh fails, sign out locally and keep local data.
5. On 403 `REAUTH_REQUIRED` (or before export, deletion, cloud wipe): run a step-up sign-in that forces a fresh login and, for export or deletion, requests `monlume/export` or `monlume/account-delete`. Use that session for one call, then discard and revoke it.
6. Separate local stores and outboxes per user id from `/v1/me`.

## 4. Error format

All errors: `{"error":{"code","message","requestId","details?"}}`. Never display `message` verbatim; map `code`. Log `requestId` only.

| Status and code | App behaviour |
| --- | --- |
| 400 `VALIDATION_FAILED`, `INVALID_CURSOR`, `UNSUPPORTED_SCHEMA_VERSION`, `CONSENT_VERSION_MISMATCH` | Fix the request. `INVALID_CURSOR` after a server key rotation: treat as resync |
| 401 `UNAUTHENTICATED` | Refresh once, else sign out |
| 403 `INSUFFICIENT_SCOPE` | Programming error; request the right scope |
| 403 `REAUTH_REQUIRED` | Step-up sign-in |
| 403 `SYNC_NOT_ENABLED` | Show consent screen |
| 403 `ACCOUNT_FROZEN`, `ACCOUNT_DELETED` | Sign out, clear cloud mirror, keep or offer export of local data |
| 409 `WIPE_IN_PROGRESS` | Retry later |
| 410 `RESYNC_REQUIRED` | See section 5 |
| 413, 415 | Client bug |
| 429 `RATE_LIMITED` | Back off with jitter |
| 5xx | Retry the same request (same `mutationId`) with backoff |

## 5. Sync rules

- Outbox rows hold `mutationId`, `kind`, `recordId`, `baseVersion`, payload. Create with `baseVersion: 0`.
- Retry with the same `mutationId` and identical body; get `duplicate` with the original result.
- `conflict`: show the user `serverRecord`, resend with `baseVersion = serverRecord.version` and a new `mutationId`.
- Persist the pull cursor only after applying the page. Dedupe your own writes by `revision`.
- 410 `RESYNC_REQUIRED`: clear the cursor, page `GET /v1/sync/snapshot` until `hasMore` is false, replace the server mirror, then pull from `resumeCursor`. After a cloud wipe (new `epoch`) the user must re-consent and re-upload from local data.
- Limits: 25 mutations, 128 KiB body, page at most 100, 10,000 records, 120 requests per minute.
- Statements, corrections and source documents are insert-only.

## 6. Export and deletion

- Export: fresh sign-in with `monlume/export`, `POST /v1/account/export` (3 per day), then page `GET /v1/account/export/{exportId}` within 24 hours. Pages are live reads; no files or links.
- Deletion: fresh sign-in with `monlume/account-delete`, `DELETE /v1/account` (202). Access freezes at once. Local data stays; tell the user backups expire within 35 days.

## 7. Feature to endpoint mapping

| App area | Backend support | Status |
| --- | --- | --- |
| Authentication | Cognito hosted UI; `GET /v1/me` | Awaiting AWS |
| Sync, consent | `PUT /v1/sync/consent`, push, pull, snapshot, `DELETE /v1/sync/data` | Verified locally |
| Home | `GET /v1/overview` (net worth, cash, card balances, warnings) | Verified locally |
| Cards | Records `creditCard`, `cardSnapshot`, `cardTransaction`; limits and utilisation in overview | Verified locally |
| Cost of Credit | `GET /v1/cost-of-credit`, `GET /v1/audit/charges` (INR only; other currencies excluded with a warning) | Verified locally; matches iOS golden fixtures |
| Statement reconciliation | Records `statement`, `correction`; `GET /v1/reconciliation` | Verified locally. Corrections are stored but **not applied** by the engine |
| EMIs | Records `loan` linked to `cardId`; `EMI_PRINCIPAL_MISMATCH` warning in reconciliation | Partial: no dedicated EMI endpoint |
| Wealth | Records `investmentHolding`, `valuationSnapshot`, `netWorthSnapshot`, `goal`; overview | Verified locally |
| Plan | Record `planAssumptions` stored; `POST /v1/plan/preview` returns 501 | **Not implemented** (hide the feature; see `/v1/me` `capabilities.planPreview`) |
| Account settings | `/v1/me`, consent, export, deletion, cloud wipe | Verified locally |
| Statement import and parsing | Not on the backend; parse on device and push the result as `statement` records | Not implemented |
| iOS `/v1/lines/{id}/evidence`, `/v1/corrections`, `POST /v1/statements` | Not endpoints; use sync records | Not implemented |
| Preferences | Local only | By design |

Field differences from the iOS models are listed in `IOS_CONTRACT_ALIGNMENT.md`.

## 8. Environments

Base URL is build configuration (Debug: local mock on 127.0.0.1 with an ATS exception for Debug only; later: the approved dev stack). No secrets in the bundle. Local mock auth headers (`x-local-identity: alice|bob`, `x-local-scopes`, `x-local-auth-age`) do nothing on AWS.

## 9. Steps for the iOS team, in order

1. Add the DTO layer with `MinorString` and decode `docs/examples/*.json` as fixtures.
2. Implement the field mapping from `IOS_CONTRACT_ALIGNMENT.md`.
3. Run the adapter against `npm run local` (alice has sync enabled, bob does not).
4. Build the consent flow and the outbox with demo-data exclusion.
5. Implement conflict, 410 resync and error handling per sections 4 and 5.
6. After a dev stack is approved and deployed: real sign-in, refresh rotation, step-up flows, and the checks in `DEPLOYMENT_READINESS.md`.
