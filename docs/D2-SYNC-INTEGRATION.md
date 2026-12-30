# D2: iOS sync integration report

Status: code written on `feature/d2-sync-integration`. **No Swift code (D1 or D2) has been compiled or run**; the sandbox has no Xcode. Backend and protocol behavior was verified with real runs (see Evidence).

## Feature-to-endpoint matrix

| Feature | Endpoint | Status |
|---|---|---|
| Health | GET /health | Fully integrated (Debug view) |
| Identity | GET /v1/me | Fully integrated (sync consent check, account binding) |
| Consent | PUT /v1/sync/consent | Fully integrated (versioned, Settings) |
| Push | POST /v1/sync/push | Fully integrated (tiered batches ≤25 / 128 KiB, idempotent) |
| Pull | GET /v1/sync/pull | Fully integrated (paged, cursor persisted) |
| Snapshot resync | GET /v1/sync/snapshot | Fully integrated (after 410) |
| Cloud wipe | DELETE /v1/sync/data | Integrated (202 queued; completion depends on purge worker) |
| Account deletion | DELETE /v1/account | Integrated (confirmation UI; step-up via OAuth `prompt=login`) |
| Overview | GET /v1/overview | Partial (shown as server summary, never mixed with local totals) |
| Charge audit / Cost of credit | GET /v1/audit/charges, /v1/cost-of-credit | Partial (read-only comparison) |
| Reconciliation | GET /v1/reconciliation | Not integrated in iOS (DTOs/repository pending); checked in Node E2E |
| Plan preview | POST /v1/plan/preview | Backend-not-implemented (501); plan stays local |
| Export | POST /v1/account/export, GET …/{id} | Not integrated in iOS (pending); contract verified only by docs |

## Schema compatibility (summary)

All 14 backend kinds round-trip in the shared fixture `contracts/records/records.v1.json` (19 records; every record passes the backend zod schemas and is canonical). iOS models: bankAccount (cash only), balanceSnapshot, creditCard, cardSnapshot, loan (card-linked), investmentHolding, valuationSnapshot, planAssumptions. Records iOS cannot model (extra bank accounts, balance history, non-card loans, corrections, statements, sourceDocuments, goals/netWorth as applicable) are preserved verbatim in `remoteOnly` and never modified. Known lossy points: wire dates are IST calendar dates (time of day lost); iOS rate % vs wire bps conversion; foreign wire fields carried from the last server copy.

## Backend blockers and findings (no backend changes made)

1. Local mock never runs the purge worker: wipe completion and epoch change cannot be exercised over HTTP locally (covered in-process instead).
2. 410 RESYNC_REQUIRED body for a wipe lacks `snapshotPath` (docs say it has it); the client hardcodes `/v1/sync/snapshot`.
3. Statement uniqueness check is read-then-write (not transactional).
4. Snapshot and export are paged live reads, not point-in-time consistent.
5. Conflict resolution is manual only; no field-level merge.
6. Corrections are stored but not applied by the engine.
7. Docs say Bps ratios are integers but the wire sends strings; docs say `details` but server sends `issues`.
8. Client delete mutations carry no `data`.
9. An unknown future enum value fails strict decode of a whole pull page.

## Evidence (actually run)

- `scripts/verify-record-fixtures.ts`: 19 records, 14/14 kinds, 0 problems.
- `scripts/e2e-local-sync.mjs` against the local backend: 47/47 checks.
- `scripts/e2e-wipe-inprocess.mts`: wipe, epoch, 410, empty snapshot, stale conflict, re-upload: all pass.
- `ios/tools/check_boundaries.sh`: OK. `scripts/check-wire-contract.py`: 0 problems.

## Not run

- Xcode build and all Swift tests (D1 and D2). Swift tests for the sync engine, capture, mapper round-trip and OAuth state/refresh are **not yet written**; only `PKCETests` exists.
- Account export client, reconciliation client, Home/Cards/Wealth/Plan status banners.
- Device-only: Keychain, biometrics, Data Protection, ASWebAuthenticationSession.
- Cognito: not configured; no live authentication has been verified.

Commands for you:

    cd backend && npm run local        # terminal 1
    cd ios && xcodegen generate
    xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

## AWS dev switch checklist

1. Set Info.plist keys: `MonLumeAPIBaseURL`, `MonLumeOAuthIssuer`, `MonLumeOAuthAuthorizeURL`, `MonLumeOAuthTokenURL`, `MonLumeOAuthRevokeURL`, `MonLumeOAuthRedirectURI`, `MonLumeOAuthClientID`; set `APIEnvironments.developmentURL`.
2. Register Cognito callback `monlume://auth/callback` (exact match); public client, PKCE S256, no secret.
3. Confirm `auth_time` survives refresh (step-up for account deletion) and scopes are a subset per request.
4. Confirm the purge worker runs and re-consent after wipe works.
5. Keep ATS on; the local-identity path is Debug-only.
6. Keep `AppConfig.realDataEntryEnabled` off until security review.
