# Personal beta readiness

Status on 31 Dec 2026, branch `feature/d2-sync-integration`. All testing used fictional data.

**Verdict**

| Use | Ready? |
|---|---|
| Installing on your iPhone with fictional data | Yes, after you pick a signing team |
| Real statements, on the device only | Not yet: needs the iPhone checks and your recovery decision |
| Real data with cloud sync | Not yet: a script passed most live AWS checks, but the app itself hasn't signed in. It also needs alarm email confirmation, iPhone checks, real statement checks, MFA, and enabling Release real-data entry |

## Test results

| Check | Result |
|---|---|
| iOS suite with both local servers | 316 passed, 0 skipped |
| Backend suite | 354 passed, 20 skipped (they need DynamoDB Local or AWS). One test timed out in an earlier run alongside other suites |
| Backend suite with DynamoDB Local | 365 passed, 9 skipped (the signed-in AWS tests) |
| Live AWS auth suite (`tests/aws/auth.aws.test.ts`) | 8 passed, 1 skipped (10-minute expired-token wait) |
| Wire contract, module boundaries, secret scan | Pass |
| Git history scan (keys, tokens, private keys, document files) | No findings; pattern-based only |
| Debug build for a device (unsigned) | Succeeds |
| Release build | Succeeds; contains no Cognito or API identifiers and no test identity |

## Live AWS results

**Verified, without signing in**

- All 13 protected calls tried return 401 with no token, a forged token or the local-test header. The export download route wasn't tried.
- Plain HTTP doesn't connect. `/health` returns 200.
- Cognito refuses an unknown redirect, the implicit flow, unknown scopes, plain PKCE, and made-up codes or refresh tokens.
- In the simulator, the app opens the real Cognito sign-in page, and cancelling it changes nothing.

**Verified, signed in.** A Node.js script made these calls with two fictional accounts, both deleted from Cognito afterwards. The iOS app's own sign-in
and sync code did **not** run against AWS, so its results come from the local backend and stand-ins.

| Check | Tested locally | On AWS |
|---|---|---|
| Sign-in with PKCE (S256), sign-out (`/oauth2/revoke`) | With stand-ins | **Passed** |
| Refresh-token rotation and rejection after 10 s grace | With stand-ins | **Passed** (`invalid_grant` after 12 s) |
| `auth_time` stability across refresh | Not testable locally | **Passed** (`auth_time` unchanged on refresh) |
| Protected API authorization & ID-token rejection (`auth.aws.test.ts`) | Local backend | **Passed** (8 passed, 1 skipped) |
| Scope enforcement at API Gateway (`read+write` denied export/delete) | Local backend | **Passed** (403) |
| Export and deletion straight after a fresh sign-in (`prompt=login`) | Local backend | **Passed** |
| Refusal when the sign-in is too old | Local backend | Not tested |
| Refusal of an expired access token | Local backend | Not tested |
| Consent, push, two-device snapshot/pull, overview | Local backend | **Passed** |
| Account isolation (two distinct Cognito users) | Local backend | **Passed** (0 cross-account records) |
| Wipe accepted (`wipePending: true`); deletion accepted and `/v1/me` then blocked (`403 ACCOUNT_FROZEN`) | Local backend | **Passed** |
| Data routes blocked after deletion | Local backend | Not tested: the script stopped at this step |
| Purge finishing after a wipe or deletion | Local backend | Not confirmed; the purge-failure alarm was OK 11 minutes later |

## Security and data integrity

**Fixed in this milestone, each with tests**

| Problem | Now |
|---|---|
| Uploading after download-only could overwrite newer cloud edits | Differences become conflicts for you to settle |
| After an export or deletion sign-in, that limited token stayed in use for up to 10 minutes, so uploads could fail | Dropped and revoked straight away |
| If the vault locked during that sign-in, the "same account" check was skipped | Always compared with the account before |
| A token refresh finishing during that sign-in could sign you out | The new token is kept |
| Export files survived if the app was killed | Removed at next launch |
| A stray demo record among real ones could be queued | Never queued; the server also refuses them |
| A first, old statement replaced a balance you typed later | Your balance stays unless you turn the update on |
| A bank named inside a transaction could decide the statement type | Transactions are ignored when identifying the issuer |
| Refunds paid by UPI counted as payments; bounced payments counted as spending | Classified correctly |
| The same transaction worded differently, or a different card number, passed silently | Both are pointed out in the preview |

**Remaining, by design or awaiting a decision**

- **Vault recovery (built, check on the iPhone).** Settings > Backup makes an encrypted file you can save to iCloud Drive. It holds everything on
  the phone. Keep the passphrase somewhere else: without it the file can't be opened. Backups aren't automatic. Cloud sync isn't a full backup.
- **Old plaintext file (undecided; kept for now).** `monlume-state.json` from before the vault stays after migration, protected by iOS file
  protection only. It will not be deleted without your explicit approval.
- **Exports are readable files** once shared. Until then they sit in the app's temporary folder with iOS file protection.
- **Shared statements.** iOS puts a copy in the app's Inbox. It is deleted once read; if the app is killed first, it stays there.
- **Face ID.** The key accepts Face ID or the passcode, so anyone with the passcode can open the vault. Adding a new face doesn't lock you out.
- **After reinstalling,** the old key is still in the Keychain and is reused, but the old data is gone.
- **Logs.** The app logs only request paths and retry counts, never values. It has no crash-reporting service. System crash reports weren't examined.

**What each protection means**

| Protection | Covers | Doesn't cover |
|---|---|---|
| Vault (AES-256-GCM) | Data on the phone while locked | Anyone who can unlock the phone and vault |
| HTTPS | Data travelling to AWS | Data once it arrives |
| DynamoDB encryption (KMS) | AWS's stored disks | The MonLume service and anyone with table access |
| End-to-end encryption | **Not provided** | Synced data can be read by the service |

## Statement parser limitations

- ICICI Amazon Pay, Scapia Federal, HSBC and RBL layouts were written from general knowledge. **None has been tested on a real statement.**
- Lines with no recognised wording count as a purchase or refund. Check the preview.
- Without a previous balance and total due, nothing can be reconciled and the card's balance isn't changed.
- A PDF and a CSV of the same period may word transactions differently. Matches are flagged, not merged.
- Scanned PDFs and Excel files aren't supported.
- Statements over 250 lines stay on the device. Import history never syncs. Bank transactions sync only if you choose it, once the new server version is deployed.
- If cloud sync is already on with upload approved, a new import uploads at the next sync. For a device-only test, keep sync off.

## Installing on your iPhone

The iPhone 14 Pro is paired. The iPhone 12 Pro is currently unavailable.

1. Create `ios/Config/Local.xcconfig` containing `DEVELOPMENT_TEAM = <your personal team ID>`. Git ignores it. **Use your personal team, not the
   Autodesk identity that is also on this Mac.** The ID is in Xcode > Settings > Accounts.
2. In `ios/`, run `xcodegen generate` and open `MonLume.xcodeproj`.
3. If Xcode says `com.example.monlume` isn't available, stop: the bundle identifier needs changing, which is your decision.
4. Edit Scheme > Run > Arguments: tick `-MonLumeVaultTesting`. Vault setup only appears in a run started from Xcode with this ticked.
5. Select the iPhone and Run. Trust the developer in Settings > General > VPN & Device Management if asked.

With a free Apple team the app stops opening after 7 days. Run it again from Xcode; **don't delete the app**, because that deletes the vault.

## iPhone checklist

Fictional data first. Stop at the first failure.

**Vault and biometrics**
- [ ] Vault setup asks for Face ID and finishes
- [ ] Cancelling Face ID leaves the app locked, with an Unlock button
- [ ] After failed Face ID, the passcode works
- [ ] Leaving the app locks it, and the app switcher shows no figures

**Persistence and offline**
- [ ] Add a card, force-quit, reopen from the Home Screen: it is there
- [ ] Restart the phone: the data is there after unlocking
- [ ] In Airplane Mode, everything except sync works
- [ ] Run again from Xcode: the data is still there

**Sign-in (test account, fictional data)**
- [ ] Settings > Cloud sync opens the Cognito page and signs in. Have the password ready: leaving the app locks the vault
- [ ] Upload, then sync again after 15 minutes without signing in again
- [ ] Export asks for a fresh sign-in, and normal sync still works afterwards
- [ ] Use a different account: nothing moves until you choose

**Backup** (fictional data; do this before any real statement)
- [ ] Settings > Backup: save a file to iCloud Drive, and keep its passphrase away from the phone
- [ ] Add another card, then restore the file: the comparison is right, and the extra card is gone afterwards
- [ ] A wrong passphrase is refused and nothing changes

**Real statement, sync off** (only after the backup checks pass)
- [ ] Settings shows cloud sync is off. If it was on for the tests above, turn it off and remove the fictional data first
- [ ] Turn on Airplane Mode for the import
- [ ] Import one statement; compare the total, minimum, due date and every line with the PDF
- [ ] The preview says the transactions add up to the total due
- [ ] Import the same file again: it is refused
- [ ] Undo the import: the card returns to what it was
- [ ] If a layout isn't recognised, share only the anonymised layout the app offers

## Before real data can be synced

1. Sign in and sync from the app itself with a fictional account, including the untested rows above.
2. Confirm the alarm email subscription.
3. Pass the iPhone checklist.
4. Check each issuer's parser against a real statement on the phone.
5. Decide whether you accept that the service can read synced data.
6. Decide whether to delete the old plaintext file (`monlume-state.json`) after migration.
7. Turn on MFA for your own account.
8. Allow real data in the build: `AppConfig.realDataEntryEnabled` is off in Release on purpose.

Part B was approved on 31 Dec 2026 with the gaps above still open.

## Before Gmail is used

1. Create the Google client ID (steps in [DATA-SOURCES.md](DATA-SOURCES.md)) and put it in `ios/Config/Local.xcconfig`.
2. Pass the backup checks, and import one real statement per bank from a file first. If its layout isn't read, Gmail won't read it either.
3. Keep cloud sync off for the first scan. Scan one month, compare with the PDFs, then six months.
4. Check that each bank's emails were found; the sender addresses are assumptions.
5. Disconnect, and check MonLume is gone from your Google account's third-party access page.
