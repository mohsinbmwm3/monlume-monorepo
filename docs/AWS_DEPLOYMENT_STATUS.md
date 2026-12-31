# AWS deployment status

Read-only inventory taken on 31 Dec 2026. Nothing was changed and no table contents, logs or secret values were read.

Account `845346050401`, region `us-east-1`, profile `monlume-dev`, configuration `~/.aws-monlume/`. The identity was
checked before each batch of calls: IAM user `monlume-developer`, not root.

**Summary.** One development stack is live and healthy. It runs exactly the backend code and template in this repository. Alarm emails are
not being delivered, because the subscription was never confirmed.

## Stacks

| Stack | Status | Created (UTC) | Last updated (UTC) |
|---|---|---|---|
| `monlume-dev` | CREATE_COMPLETE | 2026-12-30 22:23:03 | 2026-12-30 22:24:49 |
| `monlume-dev-bootstrap` | UPDATE_COMPLETE | 2026-12-30 21:13:07 | 2026-12-30 22:20:23 |

`monlume-dev` has 127 events, with no failure or rollback. Termination protection is off on both. In the bootstrap stack, change-set execution
and stack deletion are both switched off (`AllowExecuteChangeSet=false`, `AllowStackDeletion=false`), so a new deployment needs the owner first.

## Resources in `monlume-dev` (40)

| Type | Resources |
|---|---|
| Lambda | `monlume-dev-api`, `monlume-dev-purge`; 15 API invoke permissions, 1 schedule permission |
| API Gateway | HTTP API `cnyqvzuzn3`, `$default` stage |
| Cognito | Pool `us-east-1_Akhlxa3Ks`, client `5ddb7383uqsknmt6hrsuodsekk`, domain `monlume-dev-845346050401`, resource server `monlume` |
| DynamoDB | `monlume-dev-data`, `monlume-dev-ops` |
| IAM | `monlume-dev-api-role`, `monlume-dev-purge-role` |
| EventBridge | Purge rule |
| CloudWatch | 6 alarms; log groups `/monlume/dev/api-lambda`, `/monlume/dev/purge-worker`, `/monlume/dev/http-api-access` |
| SNS, Budgets | Alert topic; `monlume-dev-monthly` (10 USD) |

The bootstrap stack provides the artifact bucket, the CloudFormation execution role and the Lambda permissions boundary. The cursor signing
key is an SSM SecureString, `/monlume/dev/cursor-signing-key`, version 1, created outside the stack.

## Lambda functions

| | `monlume-dev-api` | `monlume-dev-purge` |
|---|---|---|
| Runtime | nodejs24.x, arm64 | nodejs24.x, arm64 |
| Handler | `handler.handler` | `purge-handler.handler` |
| Memory, timeout | 512 MB, 15 s | 512 MB, 120 s |
| Deployed (UTC) | 2026-12-30 22:25:48 | 2026-12-30 22:25:42 |
| Package size | 467,624 bytes | 270,128 bytes |
| Code SHA-256 | `ujFjDwo7xCshowCRyKu2Z0j+MmopALCzXoB4SYwnXWk=` | `ykKwoXaWPFf/Sj12MccNi/lU1epdeMCwpUzGbIjEEhg=` |

## Which commit is deployed

**`568b9a3`, proven.** The deployed packages were downloaded and compared with a fresh build of that commit. Both files are byte-identical:

- `handler.mjs`: `c38ba2115f0f34cf09d2dbd9694b5e69928028666c2e2b3c82e60bae736ec3a7`
- `purge-handler.mjs`: `ac8f2496e5b8a28db31ec700a1f1c30e77c4d75078a89c28a1e1c047909fa08e`

## Artifacts

`backend/scripts/aws/changeset.sh` built the code, uploaded it with `sam package`, pinned the S3 object versions and created a change set.
The bucket is `monlume-dev-artifacts-845346050401-us-east-1`.

| Function | Key | Version |
|---|---|---|
| API | `monlume-dev/568b9a3/084072c798200dbf75dfa41a6e92bce7` | `2DSZweY61Pv97oVdpzjV2LlbQL0g8P93` |
| Purge | `monlume-dev/568b9a3/1810cbca6803db084758410005febe83` | `LU36XpI0560P3m7jyVsGkerj6uy4FJ13` |

## DynamoDB

| | `monlume-dev-data` | `monlume-dev-ops` |
|---|---|---|
| Keys | PK, SK | PK, SK |
| Index | `gsi1` (GSI1PK, GSI1SK), keys only | None |
| Billing | On demand | On demand |
| Encryption | KMS | KMS |
| TTL | Off | On, attribute `ttl` |
| Point-in-time recovery | On, 35 days | Off |
| Deletion protection | Off | Off |

Both reported 0 items. DynamoDB refreshes that count only periodically.

## API and sign-in

- HTTPS only. Throttled at 10 requests a second, burst 20. The access log leaves out IP addresses, headers and bodies.
- JWT authorizer `CognitoJwt`: issuer is the pool above, audience is the app client.

| Routes | Scope |
|---|---|
| `GET /health` | Public |
| `GET /v1/me`, `/v1/overview`, `/v1/audit/charges`, `/v1/reconciliation`, `/v1/cost-of-credit`, `/v1/sync/pull`, `/v1/sync/snapshot`; `POST /v1/plan/preview` | `monlume/read` |
| `POST /v1/sync/push`, `PUT /v1/sync/consent`, `DELETE /v1/sync/data` | `monlume/write` |
| `POST /v1/account/export`, `GET /v1/account/export/{exportId}` | `monlume/export` |
| `DELETE /v1/account` | `monlume/account-delete` |

- Cognito: invite only, email sign-in, passwords of 12 characters or more, optional authenticator-app MFA. About 1 user exists; it wasn't inspected.
- App client: public (no secret), code flow only, access token 10 minutes, refresh token 30 days with rotation, revocation on.
- **Cognito doesn't require PKCE.** A request without it still reaches the login page. The app always sends PKCE (S256), and plain PKCE is refused.

## Schedule and monitoring

- The purge function runs every 15 minutes (enabled).
- Six alarms, all OK: API 4xx and 5xx, Lambda errors and throttles, DynamoDB throttles, purge failures.
- **Alarm emails aren't being delivered.** The subscription is pending: open the AWS confirmation email and confirm it.
- The account allows only 10 concurrent Lambda executions, and none are reserved for MonLume. Enough for one person, not for a launch.

## Deployed compared with the latest local backend

| | Result |
|---|---|
| Function code | Identical. Since `568b9a3` only `src/local/identities.ts` and `src/local/server.ts` changed, and neither is packaged |
| Template | Parameters, conditions, outputs and all 19 plain resources are identical. The two functions' settings match; the rest is generated by SAM |

This compares the template that was deployed. AWS drift detection, which would find manual changes made since, was not run.

## Not visible to this user (access denied)

Function versions, the rule's target list, log group settings, the SNS and dashboard lists, and the bootstrap stack's resources, events and
template. The account has 3 Lambda functions: two are MonLume's, and the third couldn't be identified.
