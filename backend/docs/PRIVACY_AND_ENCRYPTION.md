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

## Decision for this milestone

Cloud sync stays **server-readable**, protected by TLS, encryption at rest and strict access control. MonLume must not claim end-to-end or zero-knowledge encryption. A zero-knowledge mode would need its own design (below).

## Future option: end-to-end encryption

Options:

1. Keep server-side compute (current). Simple, strong server validation, plaintext on the server.
2. End-to-end encrypted opaque blobs. The server would sync ciphertext only. Overview, reconciliation and cost-of-credit would move to every client, duplicating the engine on iOS, Android and web, and the server could no longer validate money fields or references. Key recovery becomes a product problem (a lost key means lost cloud data).
3. Hybrid: encrypted blobs for sensitive free text; plaintext for numbers the server computes on.

Decided for now: option 1, with opt-in consent and honest wording. Revisit before general release.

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

## Transport

- Clients reach API Gateway over HTTPS. The default `execute-api` endpoint accepts TLS 1.2 and newer; a custom domain would let us set the security policy explicitly and disable the default endpoint. Awaiting AWS: confirm with a TLS scan of the deployed endpoint.
- Lambda talks to DynamoDB and SSM through the AWS SDK over TLS with IAM role credentials. There is no Function URL, VPC or other entry point.
- Authenticated handler responses carry `Cache-Control: no-store`.

## Server-side keys: AWS-managed or customer-managed KMS

| | AWS-managed key (current) | Customer-managed key (deferred) |
| --- | --- | --- |
| Cost | None | About 1 USD per key per month plus request charges |
| Rotation | Automatic, AWS-controlled | Annual automatic rotation, optional |
| Control | None over the key policy | Key policy, grants, disable and schedule deletion |
| Audit | Limited | CloudTrail records key use per request |
| Blocks a compromised Lambda role | No | No (the role must be able to use the key) |
| Blocks a principal without key access | Partly (IAM on the table still decides) | Yes, even with table permissions |
| Risk | Less control | Mis-set policy or deleted key makes data unreadable |

Recommendation: stay on the AWS-managed key for synthetic dev data; decide before real data, with the security review.

## Secrets

- Cursor-signing key: SSM Parameter Store SecureString (base64, 32 bytes), created out of band, read by the API Lambda only, never in the template, repo or logs. Rotation procedure is in `SECURITY_REVIEW.md`. Secrets Manager (about 0.40 USD per secret per month) is an option if automatic rotation is wanted.
- No other server secrets exist. Cognito app client has no secret.

## Design only: envelope encryption for future provider credentials

Not implemented, and no provider integration exists. If MonLume later stores third-party credentials or tokens (for example an aggregator access token), do not put them in ordinary records.

1. Separate `credentials` table or item type with its own IAM role used only by the code path that needs it.
2. Per-item data key from KMS `GenerateDataKey` using a **customer-managed** key; encrypt with AES-256-GCM; store ciphertext, encrypted data key, key id and nonce. Bind the subject and credential id as associated data so ciphertext cannot be moved between users.
3. Decrypt only inside the worker that calls the provider; never return plaintext in an API response or log.
4. Deletion removes the item and revokes the token at the provider. Account purge covers it.
5. Never store full card numbers, CVV, banking passwords, PINs or OTPs, with or without encryption.

## Logging and tracing

Application logs use an allowlist (request id, route, status, class, counters). API Gateway access logs have fixed fields without IP, headers, query or body. X-Ray tracing is off. Tests assert that amounts, names, tokens and subjects do not appear in logs or error bodies.
