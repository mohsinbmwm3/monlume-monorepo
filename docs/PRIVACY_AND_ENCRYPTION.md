# Privacy and encryption threat model

Status: design review. Nothing is deployed. This is not a legal or compliance assessment.

## Four different protections

These are often confused. Each protects against a different attacker.

| Layer | What it protects | Who can still read the data | State |
| --- | --- | --- | --- |
| Local vault encryption (iOS) | Data on the phone at rest | The app while unlocked; anyone who passes the device and Keychain gates | Specified in the iOS repo (AES-256-GCM "MLV" envelope, per-vault Keychain key, `.userPresence`). The iOS docs state that code has never been compiled or run, so this is **unverified**. Outside this repo. |
| Transport encryption | Data in flight between app and API | API Gateway and the Lambda terminate TLS, so AWS and the backend see plaintext | TLS to API Gateway (AWS-managed endpoint). Template sets HSTS. Not exercised on a deployed stack. |
| Server-side encryption at rest | Disks and backups in AWS | The Lambda role, any IAM principal with DynamoDB read access, AWS operators within AWS's controls | DynamoDB default encryption with AWS-owned or AWS-managed keys. Customer-managed keys deferred pending security review. |
| End-to-end encryption | Data from everyone except the user's devices | Nobody server-side | **Not implemented.** |

## Consequence: cloud data is readable by the backend

When a user opts in to sync, the server stores and processes plaintext financial records. It must, because overview, reconciliation and cost-of-credit are computed server-side. Say this plainly in the consent text. Local vault encryption does not carry over to the cloud copy.

A compromised privileged AWS identity, a compromised Lambda role, or a logging mistake could expose that data. A customer-managed KMS key would add key-policy control and audit; it would not stop the Lambda role itself from reading.

## Open owner decision: end-to-end encryption

Options:

1. Keep server-side compute (current). Simple, strong server validation, plaintext on the server.
2. End-to-end encrypted opaque blobs. The server would sync ciphertext only. Overview, reconciliation and cost-of-credit would move to every client, duplicating the engine on iOS, Android and web, and the server could no longer validate money fields or references. Key recovery becomes a product problem (a lost key means lost cloud data).
3. Hybrid: encrypted blobs for sensitive free text; plaintext for numbers the server computes on.

Recommendation: ship option 1 only with the opt-in consent, honest wording, and a documented path to revisit before general release. This is a product and security decision for the owner.

## Data inventory

| Data | Local | Cloud (opt-in) | Notes |
| --- | --- | --- | --- |
| Accounts, cards, loans, holdings, goals, statements | Yes | Yes (plaintext, in DynamoDB) | Fictional only until pre-beta gates pass |
| Card numbers, bank credentials, PIN, OTP, CVV | Never | Never | Only `lastFour` or masked suffix is accepted |
| Preferences | Yes | No | Stay local |
| Identity | n/a | Cognito `sub`; email held by Cognito | Backend stores `sub` only |
| Logs | n/a | Request metadata only | No bodies, tokens or amounts; 14-day dev retention |

## Threats and controls

| Threat | Control | Gap |
| --- | --- | --- |
| Lost phone | Local vault encryption | iOS side unverified |
| Network attacker | TLS, HSTS, no CORS | Not tested on a live endpoint |
| Another user's data | Subject-only identity, tenant-prefixed keys | Tested in memory and on a DynamoDB-compatible endpoint; not on AWS |
| Insider or leaked AWS credentials | Least-privilege role, no Scan or wildcard | Plaintext at rest to any principal with read access |
| Backups outlive deletion | PITR 35 days, documented | Users must be told; restore never exercised |
| Consent bypass | Sync routes return 403 `SYNC_NOT_ENABLED` until consent | Local mock only |
| Tracking by log | Allowlisted logger, no IP or headers in access logs | Platform logs must stay at defaults |

## What the app must say to users

- Sync is off by default and can be turned off. Turning it off and choosing "delete cloud data" removes server records (backups expire within 35 days).
- Synced data is encrypted in transit and at rest but is readable by MonLume's backend. It is not end-to-end encrypted.
- Deleting the account removes all server data after the purge worker runs (up to a day under normal operation; backups within 35 days).
