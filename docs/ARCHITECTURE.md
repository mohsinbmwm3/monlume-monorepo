# System architecture

```
 iOS app (SwiftUI)  ──┐                      ┌── DynamoDB (data, ops tables)
 Android (future)   ──┼─ HTTPS + OAuth ─ API Gateway ─ Lambda (TypeScript) ── SSM (cursor key)
                      │   (Cognito, PKCE)    └── purge worker
 contracts/ ──────────┘ shared rules and golden fixtures
```

- **Local first.** iOS works fully offline against an encrypted on-device store. Cloud sync is opt-in (see `D2-SYNC-INTEGRATION.md`).
- **Same numbers everywhere.** The reconciliation and cost-of-credit rules are specified once in `contracts/API_CONTRACT.md`; the Swift engine, the TypeScript engine and the Python reference all reproduce `contracts/fixtures/golden-expected.json`.
- **Money** is integer minor units; JSON carries it as a string.
- **Security docs:** `ios/docs/SECURITY.md` (vault, release gates) and `backend/docs/` (authentication, authorization matrix, threat model, privacy). Release gates in the iOS doc still block real data.
- **Data sources:** statement files, statements found in Gmail and pasted bank messages; see `DATA-SOURCES.md`. No bank, bureau or payment connections.
- **Not built:** Android.
