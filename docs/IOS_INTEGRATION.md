# iOS integration guide

You can start today without AWS: run the mock (`npm run local`, http://127.0.0.1:8787) or read `docs/examples/*.json` (generated from real handler output; fictional).

## 1. Contract and fixtures
- Generate/validate models from `docs/openapi.yaml` (3.1). Money = `String` of minor units; decode to `Int64`/`Decimal` only at the edge, never `Double`. Dates: ISO-8601 UTC timestamps, `YYYY-MM-DD` business dates.
- `docs/examples/seed.push.request.json` is a full fictional dataset with fixed ids. Use it as a decoding fixture. **Do not push demo fixtures from the app to any real account.** Keep demo data in a separate local store/flag.

## 2. Environment URL
Make the base URL a build configuration (Debug: local mock; later: dev stack URL from the approved deploy). No secrets in the bundle or Info.plist. The local mock is HTTP on localhost; allow it only in Debug via ATS exception for 127.0.0.1.

## 3. Local mock auth
Add headers `x-local-identity: alice|bob`. Optional `x-local-scopes: monlume/read` and `x-local-auth-age: 600` to test 403 and re-auth paths. These headers do nothing on AWS.

## 4. Real auth (after backend deployment is approved)
- Use `ASWebAuthenticationSession`, Cognito hosted UI, authorization-code + **PKCE S256**, random `state` and `nonce`, exact custom-scheme or universal-link callback registered in the app client. Public client: no secret.
- Request scopes `monlume/read monlume/write`; send the **access** token as `Authorization: Bearer`. Never send the ID token.
- Store refresh token in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), access token in memory only. Refresh before expiry; on refresh failure return to signed-out state and keep local data.
- Account deletion needs a fresh sign-in (`auth_time` ≤ 5 minutes): force re-auth, then `DELETE /v1/account`.
- On account switch, keep local stores and outboxes separate per user id from `/v1/me`; never upload one user's queue under another.

## 5. Sync rules
The app works with no account. Local data stays the working store. Cloud sync is off until the user opts in (`PUT /v1/sync/consent`); show the consent text from `docs/PRIVACY_AND_ENCRYPTION.md`. Turning sync off offers cloud wipe (`DELETE /v1/sync/data`). Offline mode must keep working. Outbox rows hold `mutationId`, `kind`, `recordId`, `baseVersion`, payload. See `docs/API.md` for retry/conflict handling. Do not sync real financial records until push/pull is proven end-to-end against the dev stack with synthetic accounts.

## 6. Entity mapping
14 record kinds; see `docs/IOS_CONTRACT_ALIGNMENT.md` for every difference from the iOS models (decimal-string money, `provenance`, opaque ids, statements as records). Flag differences rather than adapting silently. Never send full card/account numbers: only `lastFour`/`maskedSuffix`.

## 7. Unsupported for now
`/v1/plan/preview` returns 501. Handle by hiding the feature (see `/v1/me` `capabilities`).
