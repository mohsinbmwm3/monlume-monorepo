# MonLume security design

Status: compiled and tested in the simulator; **not yet verified on a physical device**. See QA.md. No independent audit has been done, and nothing here is a blanket security claim.

## Scope
Local, offline protection of personal finance data on one iPhone or iPad. Demo data is fictional and stays in a plaintext Data Protection file. Real-data entry is on only in Debug builds started with `-MonLumeVaultTesting` (see release gates).

## What is built
| Area | Design | Code |
|---|---|---|
| Cipher | CryptoKit AES-256-GCM, random 96-bit nonce per seal, no custom crypto, no fixed IVs | Core/Security/VaultCrypto.swift |
| Envelope | "MLV" header (version, key version, schema, revision, kind, id) authenticated as AAD together with the vault ID. Tampering, truncation, record swaps and wrong-vault use fail to open | VaultCrypto.swift |
| Keys | One random 256-bit key per vault and version, held as a non-synchronizable Keychain item, `WhenUnlockedThisDeviceOnly`, `.userPresence` access control. Never derived from a PIN, never stored beside ciphertext | VaultKeyManager.swift, KeychainStore.swift |
| Unlock | LocalAuthentication `.deviceOwnerAuthentication` (biometrics, device passcode fallback). A device passcode is required to create a vault | DeviceAuthentication.swift, VaultSession.swift |
| Key lifecycle | Create (never overwrites), load, rotate (add version N+1), re-encrypt in resumable batches, retire only after `keyVersionsInUse` excludes it | VaultKeyManager, EncryptedRecordStore |
| Missing key | Unlock never creates a key. Missing key with existing data gives `keyMissing`, a recovery state | VaultSession.unlock |
| Storage | File per record, manifest written last (commit point), revisioned immutable files, hashed file names, Data Protection `.complete`, excluded from backup. Load fails closed on any missing, swapped, rolled-back or tampered file | EncryptedRecordStore.swift, ProtectedFileStore.swift |
| Migration | Plaintext to vault copy, read back, exact fingerprint comparison, then marker. Source is never modified or deleted | PlaintextMigrator.swift |
| Privacy | Lock on background, shield on inactive/background, in-memory data cleared on lock, balances maskable, export created on demand and removed afterwards | SessionCoordinator, PrivacyShield, SettingsView |
| Money input | Exact decimal parsing, range limits, no trapping conversions | Domain/Money/Money.swift |

## Networking (milestone D1)
HTTPS only outside Debug loopback; ATS on with no exceptions in Release; system trust only; ephemeral session with no cache, cookies or credential storage; redirects refused; no tokens, amounts or response bodies in logs; `x-local-identity` exists only in a `#if DEBUG` file. Details and limits: NETWORKING.md. Not yet verified on a device or against a deployed stack.

## Imported statements
Files are read in memory and never kept; passwords are used once and never stored or logged. Card numbers are cut to four digits on extraction. Files shared into the app are deleted from its Inbox once read. An open preview is discarded when the app leaves the foreground. Sign-in uses a private browser session, so switching accounts always asks who you are.

## Backup and restore
One file holds every record, including those cloud sync leaves out (import history, balance origins, and bank transactions unless chosen). It is sealed with AES-256-GCM under a key made from a passphrase (PBKDF2-HMAC-SHA256, 600,000 rounds, random salt, 12 characters minimum). The user saves it where they like, including iCloud Drive; MonLume never receives it. It excludes the vault key, sign-in, Gmail access and sync state. Restore shows what the file holds, then replaces everything or changes nothing, and unlinks cloud sync. Anyone with the file can guess passphrases offline, so its strength is the passphrase's strength.

## Gmail
Separate Google sign-in, read-only scope, PKCE in the system browser. The refresh token is in the Keychain (this device only, not backed up). The app talks only to Google's fixed hosts and requests attachments, not message text. Emails, attachments and passwords are never stored. A failed revocation is reported, not hidden. Off without a client ID, and absent from Release builds.

## Cloud sync is not end-to-end encrypted
Records are encrypted on the phone, in transit and on AWS's disks, but the MonLume service can read them. Sync is also not a full backup.

## Known limits (stated plainly)
- Keys are Keychain items, not Secure Enclave keys. Swift gives no guaranteed zeroisation of every in-memory copy.
- Record kind and ID, key version and revision are in the plaintext, authenticated header. Payloads, amounts and names are not.
- File sizes and record counts are visible to someone with file access.
- A jailbroken or compromised running device can read data while unlocked.
- Rollback of the whole store to an older consistent snapshot is not detected (no monotonic counter yet).
- Deleting the app or losing the phone makes the vault unreadable. A backup file and its passphrase are the only way back. Nothing makes backups automatically, and a forgotten passphrase can't be recovered.

## Decisions recorded (30 Dec 2026, from owner review; confirm before treating as final)
- Recovery: recommended direction is an encrypted, portable backup and restore, with optional cloud recovery later. The encrypted backup is built (below) and tested in the simulator; not yet tried on a device.
- Storage: keep the encrypted file store provisionally; benchmark with 50,000 transactions before deciding on a database-backed store.
- Plaintext sources: keep until migration and recovery are verified.
- Wire money: JSON string of minor units (implemented as `WireMinor`).

## Release gates (owner approval required before real data)
1. **Recovery policy.** Chosen: encrypted backup file, kept by the user in cloud storage. Until it is verified on a device, `AppConfig.realDataEntryEnabled` is false in Release builds.
2. **Store technology.** The project had no SwiftData; a file-per-record encrypted store was chosen over a SwiftData envelope. Confirm or redirect before rollout.
3. **Migration rollout.** Approve when (or whether) plaintext sources may be removed. Today they are only ever retained.
4. **Device verification.** Keychain `.userPresence`, biometrics, lockout, backup exclusion and Data Protection must be tested on a physical device. The simulator cannot prove them.
5. **Independent review** of the crypto and key lifecycle if the app will hold real data.

## Never stored
PAN, CVV, PINs, passwords, OTPs, emails, attachments, bank message text. Gmail's refresh token is kept in the Keychain only. Nothing sensitive in UserDefaults, URLs, logs or analytics.
