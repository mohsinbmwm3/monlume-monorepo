# D2: iOS sync integration report

Status: compiled with Xcode 26, tested in the simulator and exercised end to end against the local backend with fictional data. Not tested against AWS or Cognito, or on a physical device.

## Endpoint coverage

"Live" means exercised by the iOS code against the running local backend; "adapter" means tested with a mock transport only.

| Feature | Endpoint | iOS status | Tested |
|---|---|---|---|
| Health | GET /health | Integrated (Debug view) | Live |
| Identity | GET /v1/me | Integrated (account binding, sync state) | Live |
| Consent and withdrawal | PUT /v1/sync/consent | Integrated | Live |
| Push | POST /v1/sync/push | Integrated (batches of at most 25, durable mutation IDs) | Live |
| Pull | GET /v1/sync/pull | Integrated (cursor saved with the data) | Live |
| Snapshot resync | GET /v1/sync/snapshot | Integrated | Live |
| Cloud wipe | DELETE /v1/sync/data | Integrated | Live, purge triggered by the local test control |
| Account deletion | DELETE /v1/account | Integrated | Live; step-up sign-in by adapter only |
| Export | POST /v1/account/export, GET /v1/account/export/{id} | Integrated (complete or discarded; 3 a day) | Live |
| Reconciliation | GET /v1/reconciliation | Integrated (read-only) | Live |
| Overview | GET /v1/overview | Shown as a server summary, separate from local totals | Live |
| Charge audit, cost of credit | GET /v1/audit/charges, GET /v1/cost-of-credit | Read-only comparison | Live |
| Plan preview | POST /v1/plan/preview | **Unsupported**: the backend returns 501; the plan is computed on the device | - |

## Unsupported or limited

- Records iOS has no model for (extra bank accounts, balance history, loans not linked to a card, corrections, source documents) are kept unchanged but can't be edited.
- Amounts above 10^14 minor units aren't synced; they are listed as unsyncable.
- Cash and plan are single records. If deleted in the cloud they can't be recreated there and stay unsyncable.
- List order isn't synced. Conflicts are resolved by choosing a side; there is no field-level merge.
- After switching from download-only to upload, every record that differs from the cloud becomes a conflict to settle.

## Security limitations

- Synced data is readable by the server. It isn't end-to-end encrypted.
- Vault file headers expose each record's kind and ID (authenticated, not encrypted). Amounts and names are encrypted.
- The plaintext `monlume-state.json` from before the vault was set up is kept after migration.
- Export files are plaintext in the temporary directory until discarded, Settings closes or the app next launches.
- OAuth: the real Cognito page opens from the app. A completed sign-in, refresh and step-up have only been tested with adapters (see PERSONAL_BETA_READINESS.md).
- Keychain and biometrics were exercised in the simulator only.
- Keychain keys survive deleting the app. Setting up again after a reinstall reuses the old key.

## Schema compatibility (summary)

All 15 backend kinds round-trip in the shared fixture `contracts/records/records.v1.json` (20 records; every record passes the backend zod schemas and is canonical). iOS models: bankAccount (cash only), balanceSnapshot, creditCard, cardSnapshot, loan (card-linked), investmentHolding, valuationSnapshot, planAssumptions. Records iOS cannot model (extra bank accounts, balance history, non-card loans, corrections, statements, sourceDocuments, goals/netWorth as applicable) are preserved verbatim in `remoteOnly` and never modified. Known lossy points: wire dates are IST calendar dates (time of day lost); iOS rate % vs wire bps conversion; foreign wire fields carried from the last server copy.

## Backend findings (only the local mock server was changed)

1. The local mock runs the purge worker only through `POST /__local/purge`, which exists only with `MONLUME_LOCAL_TEST_CONTROLS=1`.
2. 410 RESYNC_REQUIRED body for a wipe lacks `snapshotPath` (docs say it has it); the client hardcodes `/v1/sync/snapshot`.
3. Statement uniqueness check is read-then-write (not transactional).
4. Snapshot and export are paged live reads, not point-in-time consistent.
5. Conflict resolution is manual only; no field-level merge.
6. Corrections are stored but not applied by the engine.
7. Docs say Bps ratios are integers but the wire sends strings; docs say `details` but server sends `issues`.
8. Client delete mutations carry no `data`.
9. An unknown future enum value fails strict decode of a whole pull page.

## Evidence (actually run)

- iOS suite: 277 run, 277 passed, 0 failed, 0 skipped, with both local backends running. Live tests skip when their backend isn't running.
- Release build succeeds, has no ATS exception, and contains none of the local-identity or launch-argument strings.
- Backend (clean `npm ci` of this branch after merging main): type check clean; 354 tests passed, 20 skipped (2 files).
- UI journey on two simulators sharing one synthetic account: vault setup, add card, consent, upload, export, relaunch and unlock on the first; download on the second. The first was run with a clean Keychain and with a key left by an earlier install.
- The UI journey script isn't part of the repository; the two-device sync itself is covered by `LiveSyncTests`.

To repeat the suite:

    cd backend && npm run local        # terminal 1, port 8787
    scripts/ios-e2e.sh                 # terminal 2, port 8788
    cd ios && xcodegen generate
    xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 17'

## AWS dev switch checklist

1. Set Info.plist keys: `MonLumeAPIBaseURL`, `MonLumeOAuthIssuer`, `MonLumeOAuthAuthorizeURL`, `MonLumeOAuthTokenURL`, `MonLumeOAuthRevokeURL`, `MonLumeOAuthRedirectURI`, `MonLumeOAuthClientID`; set `APIEnvironments.developmentURL`.
2. Register Cognito callback `monlume://auth/callback` (exact match); public client, PKCE S256, no secret.
3. Confirm `auth_time` survives refresh (step-up for account deletion) and scopes are a subset per request.
4. Confirm the purge worker runs and re-consent after wipe works.
5. Keep ATS on; the local-identity path is Debug-only.
6. Keep `AppConfig.realDataEntryEnabled` off until security review.
