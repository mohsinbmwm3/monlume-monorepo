# MonLume overnight report, 31 Dec 2026

Branch `feature/d2-sync-integration`. Nothing pushed, merged or deployed. AWS infrastructure untouched. Synthetic data only.

**In short:** statement import works from file to synced balance in the simulator. Every test passes. Live sign-in, your iPhone and real
statements are untested, and each needs you.

## Do these first

1. **Fill in three Cognito values** in `ios/Config/Dev.xcconfig`. They are blank, so cloud sign-in can't work yet.
2. **Install on your iPhone** (steps below).
3. **Try one real statement with cloud sync off.** Check every figure in the preview. If it isn't recognised, share the layout the app offers; it has names, dates and amounts removed.

Keep your original PDFs. If you delete the app or lose the phone, the vault can't be recovered.

## What's new

- **Statement import:** PDF and CSV, from Files or the share sheet. ICICI Amazon Pay, Scapia Federal, HSBC, RBL, and bank statements with a running balance.
- **Password-protected PDFs:** the password is used once in memory and never stored.
- **What it reads:** transactions, statement and due dates, total and minimum due, payments, interest, taxes, fees, refunds and EMIs.
- **Checks before saving:** you see a preview, duplicates are skipped, and transactions must add up to the printed total or you have to agree to import anyway.
- **Undo** for each import, including on the server and other devices.
- **Dated bank balances,** and card payments from a bank account.
- **Source labels:** each card, account and cash balance shows where it came from, plus its as-of date and last update when known.
- **Data sources screen** in Settings. Gmail, Account Aggregator and bill fetch are listed there as not available.

## Problems fixed

- **Sign-in shared Safari's cookies,** so "Use a different account" could silently sign the old account back in.
- **Possible data loss:** the empty Cost of credit screen offered to load demo data over your real cards without asking.
- **Extra bank accounts from the cloud** were ignored. They now appear and count towards net worth.
- **Out-of-date docs** claiming nothing had been compiled.

## Commits

| Commit | What |
|---|---|
| `631702e` | Private sign-in session |
| `ae5a0a7` | Parsers, import planner, bank balances |
| `1076de4` | Import screens, sharing, data sources, undo |
| `066b4fe` | Import, sync and undo test on two devices |
| Latest | Docs and this report |

## Test results

| Check | Result |
|---|---|
| iOS suite, both local servers running | 305 passed, 0 failed, 0 skipped |
| Backend suite | 354 passed, 20 skipped (they need DynamoDB or AWS) |
| Backend suite on Amazon's DynamoDB Local 3.3.2 | 365 passed, 9 skipped (AWS sign-in tests) |
| Type check, lint, secret scans, contract and boundary checks | Clean |
| `npm audit`, production packages | 0 vulnerabilities |
| Release build (unsigned) | Builds; no dev server, test identity or vault-testing switch inside |
| Simulator: import by Files, wrong then right password, duplicate refused, sync, relaunch, undo | Passed |
| Simulator: share from Files, unlock, preview, discarded on leaving the app | Passed |
| AWS `/health`, and `/v1/me` without sign-in | 200, and 401 as intended |

## Not tested

- **Real statements.** The parsers were written from general knowledge of these layouts. Expect some to need adjusting.
- **Live Cognito sign-in,** token refresh, and sync with AWS. The code is tested against mocks and the local backend only.
- **A physical iPhone:** Face ID, Keychain and file protection.
- **Sharing from Mail, WhatsApp or bank apps.** Only sharing from Files was tried.

## Remaining issues

- **No vault recovery.** This is the main risk for real data, and still an open release decision.
- **Bank transactions and import history don't sync.** The server has no record type for them, and changing that needs your review.
- **Statements over 250 lines** stay on the device, and the preview says so.
- **Excel files and scanned PDFs** aren't supported.
- **Synced data is readable by the service.** It is encrypted in transit, not end to end. Consent text says this.
- **Docker** quits at launch because its terms haven't been accepted on this Mac. I ran DynamoDB Local with Java instead. The backend docs still list that run as an open release blocker; I left them for the AWS workstream.

## Install on your iPhone

1. `cd ios && xcodegen generate`, then open `MonLume.xcodeproj`.
2. MonLume target, Signing & Capabilities: choose your team. If Apple refuses `com.example.monlume`, stop and decide on a new identifier.
3. Product, Scheme, Edit Scheme, Run, Arguments: add `-MonLumeVaultTesting`. Leave `-MonLumeLocalBackend` off.
4. Choose your iPhone and press Run. If asked, trust the certificate in Settings, General, VPN & Device Management.
5. Choose to add your own finances, then create the vault. Later launches from the home screen don't need the argument.

## Check live cloud sync

Use a made-up card for all of this.

1. Get the three Cognito values with the command in `ios/docs/AWS-DEV.md`, fill them in, run `xcodegen generate` and reinstall.
2. Create a test user in the user pool.
3. Settings, Cloud sync, Turn on. Sign in, change the temporary password, and upload.
4. Install on a second device or simulator with the same user. The card should appear. Change it on one and check the other.
5. Turn on airplane mode, make a change, reconnect. It should sync once.
6. Wait over 10 minutes and sync again, which tests token refresh. Then relaunch, which tests session restore.
7. Sign in as a second user. None of the first user's data should appear.
8. Delete the cloud copy and check the local data is still there.

## What automatic data needs from you

| Source | Needs |
|---|---|
| Gmail | A Google Cloud project. Personal use is exempt from Google's review; a public release is not. |
| Account Aggregator | An agreement with a regulated firm. MonLume can't join by itself. |
| Card bill fetch | An agreement with a Bharat Connect operating unit or agent. Gives amounts and due dates, not transactions. |

I'd start with Gmail for personal use, read only on your phone. Details are in `docs/DATA-SOURCES.md`.
