# AWS development deployment plan (Milestone E)

**Status: prepared, not executed. No AWS resource exists. Nothing is created until the owner approves section 8, then approves a reviewed change set.**

Development only. Fictional data only. No production, custom domain, public onboarding, NAT, EC2 or Kubernetes.

## 1. Fixed targets

| Item | Value |
| --- | --- |
| Account | 845346050401 (dedicated personal account) |
| Identity | IAM user `monlume-developer`, profile `monlume-dev`, temporary credentials, isolated config under `~/.aws-monlume/` |
| Region | `us-east-1` |
| Stacks | `monlume-dev-bootstrap` (once, by the owner in the console), `monlume-dev` (the app) |
| Stage | `dev` |

Every script in `scripts/aws/` sources `env.sh` (points the CLI at `~/.aws-monlume`, refuses ambient credentials) and calls `require_identity`, which aborts unless the account and the exact IAM user ARN match, and refuses root or assumed roles. `~/.aws` is never read. Run them in a clean shell after `aws login --profile monlume-dev` using the isolated environment. The login cache path in `env.sh` is an assumption; override `AWS_LOGIN_CACHE_DIRECTORY` if yours differs.

The authoring sandbox cannot reach your AWS account, credentials or Mac tooling, so **nothing here was run against AWS**. The scripts and templates are statically tested only.

## 2. Preflight findings (blockers resolved in the template)

| Blocker | Finding | Resolution |
| --- | --- | --- |
| Refresh token rotation vs `ALLOW_REFRESH_TOKEN_AUTH` | Cognito documents rotation as incompatible with the `REFRESH_TOKEN_AUTH` flow | `ExplicitAuthFlows: []`. Refresh uses the OAuth token endpoint (`grant_type=refresh_token`) or `GetTokensFromRefreshToken`. Hosted-UI sign-in with an empty flow list is unverified until deploy |
| Rotation needs a feature plan | Rotation is available on Essentials and Plus | `UserPoolTier: ESSENTIALS` (10,000 MAU free per AWS; confirm on the pricing page) |
| OIDC scopes | The pool needs `openid` for standards-conformant sign-in | Client scopes: `openid`, `monlume/read`, `monlume/write`, `monlume/export`, `monlume/account-delete`. iOS requests `openid monlume/read monlume/write`; step-up adds the sensitive scope |
| Registration | Self sign-up was open | `AllowAdminCreateUserOnly: true`; test users are created by you with `admin-create-user` |
| Callback and logout | iOS registers no URL scheme yet | `monlume://auth/callback` and `monlume://auth/logout`, exact. iOS must register scheme `monlume` and use these |
| Lambda `nodejs24.x` | Template lints clean; availability in `us-east-1` is not verifiable offline | Change set creation will reject it if absent. Fallback is a one-line runtime change, needing your approval |
| Reserved concurrency | Lambda requires the account to keep at least 100 unreserved; new accounts can have low quotas | `ReservedConcurrency` is now optional (0 disables). `preflight.sh` reads your account settings. If Unreserved is below 106, use 0 and rely on the gateway throttle (10 rps, burst 20) plus alarms |
| Execution IAM | API role: GetItem, PutItem, UpdateItem, Query on both tables (transactions need only the item-level actions), read one SSM parameter. Purge role: adds DeleteItem, BatchWriteItem and the `gsi1` index | Now two explicit named roles in `template.yaml`, each with the mandatory permissions boundary (bootstrap) |
| SSM and KMS | `GetParameter` with decryption of a SecureString that uses the default `aws/ssm` key needs no extra IAM grant | No customer-managed key (deferred). Boundary allows `kms:Decrypt` only via SSM |
| DynamoDB | SSE (AWS managed key), PITR on the data table, TTL on ops, sparse `gsi1` | Unchanged; verified post-deploy |
| Purge schedule | `rate(15 minutes)` SAM Schedule event, no HTTP trigger | Unchanged |
| Budget currency | INR 500 is not USD 500 | Currency fixed to USD (the account's billing currency, to be confirmed by you). Proposed threshold below. Alerts at 50, 80 and 100 percent actual plus 100 percent forecast. **Alerts do not cap spending** |
| Region references | `ap-south-1` appeared in tests, OpenAPI and docs | Changed to `us-east-1`; OpenAPI regenerated; tests unchanged in behaviour |

## 3. Tooling on your Mac

I cannot inspect your Mac. Run `bash scripts/aws/preflight.sh` (read-only; after the identity guard). It reports AWS CLI version, SAM CLI presence, Node major and Lambda account limits.

- AWS CLI: reported installed.
- SAM CLI: if missing, I need your approval to install it. Suggested, user-scoped, no Docker: `pipx install aws-sam-cli`. Corporate tooling and global config are left alone.
- Node 24: needed for the verification suite and `sam build` (esbuild). Use a version manager or a local install in the project; do not change your global Node without approval.
- Docker is not needed (`sam build` uses esbuild locally).

## 4. Permissions and bootstrap (you, in your personal admin console)

`monlume-developer` cannot create IAM or CloudFormation resources today, and should not gain admin. `infra/bootstrap.yaml` creates the following, derived from `template.yaml` and hardened in Milestone E2.

1. **Artifact bucket** `monlume-dev-artifacts-845346050401-us-east-1`: private, **versioned**, SSE-S3, TLS only, objects and old versions expire after 90 days. The bucket policy denies the developer user deleting objects or versions and changing versioning, lifecycle or policy. Reviewed Lambda artifacts are pinned to S3 version ids in the change set.
2. **Permissions boundary** `monlume-dev-lambda-boundary`: own logs, the app tables, one SSM parameter. It is mandatory: `template.yaml` has no default for `RoleBoundaryArn` and pins its name by pattern, and the execution role can create a runtime role only if the request carries exactly this boundary.
3. **Execution role** `monlume-dev-cfn-exec` (trust: `cloudformation.amazonaws.com`). Resource permissions are scoped by ARN or name prefix. IAM is limited to **two exact roles**, `monlume-dev-api-role` and `monlume-dev-purge-role`, which are now explicit resources in `template.yaml` (so there is no wildcard role management and no managed-policy attachment). Explicit denies protect the execution role itself, the boundary, the deployer policies and the developer user from any change by the execution role, and deny boundary removal, `AttachRolePolicy`, trust-policy edits, new users, access keys and service-linked roles.
4. **Deployer policy** `monlume-dev-developer-deploy`, attached to `monlume-developer`: create change sets only when they name the execution role; pass only that role, only to CloudFormation; read the `monlume-dev-bootstrap` stack outputs (needed by `changeset.sh`); versioned artifact upload without delete; write (not read) `/monlume/dev/*` SSM parameters; Cognito administration limited to pools tagged `app=monlume, stage=dev` (and, after you set `UserPoolId`, to that exact pool); read-only verification. IAM writes, Organizations and billing are explicitly denied.
5. **Not attached by default**: `monlume-dev-execute-changeset` (also pinned to one change set name through `cloudformation:ChangeSetName`) and `monlume-dev-delete-stack`.

Console steps:

1. Sign in as the account's administrative user (not root unless you have no other admin, and then only for this step). Region `us-east-1`.
2. CloudFormation, Create stack, With new resources, upload `backend/infra/bootstrap.yaml`. Stack name `monlume-dev-bootstrap`. Keep defaults. Acknowledge that it creates **named** IAM resources (`CAPABILITY_NAMED_IAM`).
3. Review the change set preview and create. Copy the three outputs.
4. Tell me it is done. I never receive credentials.

After the app stack exists: update the bootstrap stack with `UserPoolId` set to the stack output, which narrows Cognito permissions to that exact pool.

Account-wide or shared effects: a CloudWatch Logs **resource policy** for API Gateway access logs (standard AWS behaviour). Nothing existing is modified. First use of some services can need a service-linked role; creating one is **denied** for both identities, so a deploy would fail with a clear error and you decide.

## 5. Resource inventory (stack `monlume-dev` plus bootstrap)

| Group | Resources |
| --- | --- |
| Identity | Cognito user pool (Essentials, invite-only, MFA optional), resource server `monlume`, public app client (no secret, code + PKCE, rotating refresh tokens), hosted domain `monlume-dev-845346050401` |
| API | HTTP API (`$default` stage, JWT authorizer, 15 routes, throttle 10 rps burst 20, access logs) |
| Compute | API Lambda (arm64, nodejs24.x, 512 MiB, 15 s), purge Lambda (120 s), optional reserved concurrency |
| Data | DynamoDB data table (on-demand, SSE, PITR, `gsi1`, retained on delete) and ops table (TTL) |
| Schedule | EventBridge rule `rate(15 minutes)` for the purge Lambda |
| Observability | 3 log groups (14-day retention), 6 CloudWatch alarms, SNS topic with your email |
| Cost control | 1 AWS Budget (alerts only) |
| Secret | SSM SecureString `/monlume/dev/cursor-signing-key` (created by script, value never shown) |
| IAM | App stack: 2 explicit, named Lambda runtime roles (`monlume-dev-api-role`, `monlume-dev-purge-role`), both bounded. Bootstrap: 1 execution role, 1 boundary policy, 3 managed policies |
| Storage | 1 private S3 artifact bucket (bootstrap) |

Not created: custom domain, WAF, VPC, NAT, EC2, Kubernetes, customer-managed KMS keys, Secrets Manager, X-Ray.

## 6. Monthly cost estimate (us-east-1, development)

Prices are from AWS pricing pages as retrieved today and some figures were only partly confirmed by search; confirm in the AWS Pricing Calculator before approving. Usage assumed: one developer, under 100,000 requests a month, a few MB of synthetic data.

| Item | Idle | With dev usage | Basis |
| --- | --- | --- | --- |
| Cognito (Essentials) | 0 | 0 | 10,000 MAU free; a handful of users |
| API Gateway HTTP API | 0 | under 0.10 | 1.00 per million requests (first 12 months include 1 million free) |
| Lambda | 0 | 0 | Always-free 1 million requests and 400,000 GB-seconds; purge runs 2,880 short invocations a month |
| DynamoDB on-demand | 0 | under 0.10 | Pay per request; 25 GB storage free; synthetic data is KBs |
| DynamoDB PITR | about 0 | about 0 | About 0.20 per GB-month, GBs are zero |
| CloudWatch alarms | 0 to 0.10 | 0 to 0.10 | 0.10 per alarm per month beyond the free allowance (10 standard alarms per AWS; we have 6) |
| CloudWatch Logs | 0 | under 0.10 | 5 GB ingestion free; 14-day retention |
| SNS email | 0 | 0 | First 1,000 email deliveries free |
| EventBridge rule | 0 | 0 | AWS scheduled events are not charged (confirm) |
| Budgets | 0 | 0 | First two action-enabled budgets free; this budget has no actions |
| SSM standard parameter, default key | 0 | 0 | Standard parameters have no charge (confirm) |
| S3 artifacts | under 0.01 | under 0.01 | A few MB for 30 days |
| KMS | 0 | 0 | AWS managed keys only |
| **Total** | **about 0 to 0.50** | **about 0.50 to 1.50** | Upper bound includes 6 alarms at full price |

Usage-dependent items are API requests, DynamoDB requests and CloudWatch log volume. A runaway client is the main risk; the gateway throttle, per-user limiter, alarms and the budget limit and report it, but **budget alerts are notifications, not a hard spending cap**.

## 7. Budget proposal (needs your confirmation)

Threshold USD 10 a month, in USD, notifications at 50, 80, 100 percent actual and 100 percent forecast, to an email you give me. The INR 500 placeholder (about USD 6) is not being reinterpreted; tell me if you want USD 5, 6, 10 or another figure, and confirm your account is billed in USD.

## 8. What I need from you to proceed

1. Approve this plan and the bootstrap stack (section 4); run the bootstrap in your console (`CAPABILITY_NAMED_IAM`).
2. Alert email address.
3. Budget amount and currency (section 7).
4. Permission to install SAM CLI (user-scoped) if `preflight.sh` reports it missing.
5. Confirm `monlume://auth/callback` and `monlume://auth/logout` with the iOS team.
6. Confirm results of `bash scripts/aws/preflight.sh` (identity, Lambda limits).

## 9. Sequence after approval (every step is gated)

1. `bash scripts/aws/preflight.sh`: identity guard, tooling, and per-check results: `OK`, `ACCESS_DENIED` (policy missing or too narrow), `MISSING` (resource absent, expected before bootstrap), `AUTH` (log in again), `THROTTLED`, `OTHER` (message shown).
2. `bash scripts/aws/create-cursor-key.sh`: a Node SDK script (`create-cursor-key.mjs`) resolves the isolated profile's credentials once, verifies the exact account and IAM user with those same credentials, checks the parameter's metadata, then writes a random 32 byte base64 SecureString with `Overwrite: false`. The key stays in memory: it is not printed, written to disk, or passed in argv, and an existing parameter is never touched. Any lookup or identity failure aborts before a write.
3. `AWS_ALERT_EMAIL=... MONLUME_BUDGET_USD=... bash scripts/aws/changeset.sh`. It first runs the **verification gate** (`verify-before-changeset.sh`: Node 24.x only, clean committed tree on `deploy/backend-dev-aws`, `npm ci`, `npm run check` with typecheck, lint, all tests, secret scan, `npm run build`, `npm audit --audit-level=high`, `sam validate --lint`, cfn-lint) and aborts on any failure. Then it builds, packages with `sam package --use-json`, **pins each Lambda artifact to its S3 version id**, creates a change set named `monlume-dev-<commit>-<timestamp>` with the execution role, `CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND`, and prints its **exact ARN, a digest of the resource changes and the change table**. It writes `.deploy/review-<name>.json` (git-ignored). Nothing is executed.
4. You review the table. Check that it creates only the resources in section 5, with exactly two IAM roles.
5. Execute the reviewed change set. **Preferred (owner path):** in the console, stack `monlume-dev`, Change sets, open that exact name, confirm the ARN, Execute. **Script path:** update the bootstrap stack with `AllowExecuteChangeSet=true` and `ApprovedChangeSetName=<name>`, then `I_APPROVE_CHANGESET_ARN=<arn> I_APPROVE_DIGEST=<digest> bash scripts/aws/execute-changeset.sh`. The script refuses unless the ARN is a `monlume-dev` change set in the approved account and region, its manifest, the reviewed commit, the live changes digest and every artifact version still match, and it executes by ARN, never by "latest".
6. Verify (`docs/DEPLOYMENT_READINESS.md`, `tests/aws/auth.aws.test.ts`, which also needs `MONLUME_AWS_LIVE=1`).
7. Set `AllowExecuteChangeSet` back to `false`; set `UserPoolId` to narrow Cognito permissions.

## 10. Rollback and cleanup runbook

- **Failed create or update:** CloudFormation rolls back; failure events are printed and kept. Nothing is weakened. Fix the cause, commit, and create a **new** change set (old ones are never reused: each is bound to its commit and digest). Delete stale change sets with `aws cloudformation delete-change-set --change-set-name <arn>`.
- **A failed first create leaves the stack in `ROLLBACK_COMPLETE`:** it cannot be updated. The data table and user pool now use `RetainExceptOnCreate`, so a failed first create removes them; stacks created before that change used `Retain` and can leave them behind. Check the console for retained resources, delete the stack (needs `AllowStackDeletion=true`), remove any retained leftovers, then create again.
- **Change set creation failed:** nothing was deployed. `changeset.sh` prints AWS's reason. The stack stays in `REVIEW_IN_PROGRESS`; fix the cause and run `changeset.sh` again (it requests `CREATE` in that state).
- **Bad update that succeeded:** check out the previous good commit on this branch (clean tree), run `changeset.sh` to produce a change set back to that state, review and execute as usual. Lambda code is restorable from the retained, versioned artifacts for up to 90 days.
- **Revoke deployment ability at once:** in the console detach `monlume-dev-developer-deploy` (and the execute policy) from `monlume-developer`, or set `AllowExecuteChangeSet=false`.
- **Remove the app:** set `AllowStackDeletion=true`, then `aws cloudformation delete-stack --stack-name monlume-dev --role-arn <exec role>`. The data table and user pool are kept on stack deletion (`RetainExceptOnCreate`): delete them separately when you are sure no data is needed. Delete SSM `/monlume/dev/cursor-signing-key` and any retained log groups. The two runtime roles are stack resources and go with the stack.
- **Remove bootstrap (last):** the artifact bucket is versioned, so delete **all versions and delete markers** (console "Empty bucket" does this), then delete `monlume-dev-bootstrap` in the console.
- The CloudWatch Logs resource policy for API access logs may remain; it is harmless and account-wide.

## 11. Verification against AWS documentation (Milestone E2)

Checked on the AWS documentation pages current at the time of writing; behaviour not confirmable without deploying is marked.

| Item | Result |
| --- | --- |
| Named IAM roles need `CAPABILITY_NAMED_IAM` | Confirmed (AWS::IAM::Role reference). Both runtime roles and the bootstrap roles are named, so scripts and `samconfig.example.toml` use `CAPABILITY_NAMED_IAM`. `CAPABILITY_AUTO_EXPAND` is also passed for the SAM transform; the guidance found says to pass each flag the template needs |
| `PermissionsBoundary` on `AWS::IAM::Role`; `RoleName` | Property names validated by cfn-lint against the CloudFormation schemas it ships (version 1.58) |
| `UserPoolTier`, `UserPoolTags`, `RefreshTokenRotation` on Cognito resources | Same: validated by cfn-lint. Rotation/flow incompatibility confirmed in the Cognito developer guide |
| `cloudformation:RoleArn` (CreateChangeSet, DeleteStack), `cloudformation:ChangeSetName` (CreateChangeSet, ExecuteChangeSet) | Confirmed in the Service Authorization Reference. The documented spelling is `RoleArn`; IAM key names are case-insensitive. **Unverified:** whether `ChangeSetName` matches when ExecuteChangeSet is called with an ARN rather than a name. That is one reason the owner console path is preferred |
| Cognito `aws:ResourceTag` on user pool actions; `aws:RequestTag` on `CreateUserPool` | Confirmed for the actions used (including `AdminCreateUser`, `DescribeUserPool`, `DeleteUserPool`). `DescribeUserPoolDomain` has no resource type, so it is `*` |
| Service role trust conditions `aws:SourceArn` / `aws:SourceAccount` | The CloudFormation page documents them for **registry extension** roles only, not stack service roles. **Left out deliberately**: an unverified condition could break AssumeRole. Compensating control: only the developer policy can pass the role, only to CloudFormation |
| `CodeUri` as `{Bucket, Key, Version}` | Confirmed in the SAM docs; `changeset.sh` rewrites packaged artifacts to this form |
| `sam package --use-json` | Used to edit the packaged template safely; the flag is in the SAM CLI reference as far as I can confirm offline (**verify with `sam package --help` on your Mac**) |
| SAM-created IAM resources | With an explicit `Role` on each function, SAM creates no execution roles, so the bootstrap does not need `AttachRolePolicy` or wildcard role names. **Unverified until the change set is created:** any role SAM might still add (the change set table will show every IAM resource) |
| IAM `iam:PassedToService`, `iam:PermissionsBoundary` | Standard IAM condition keys for PassRole and CreateRole / PutRolePermissionsBoundary |
| SAM transform and the execution role | Observed on AWS: when a change set names a service role, that role also needs `cloudformation:CreateChangeSet` on `transform/Serverless-2016-10-31`. Added, scoped to that transform |
| Permissions CloudFormation needs per resource type | `infra/provider-permissions.json` is a snapshot of the handler permissions AWS declares for all 15 deployed types. `tests/unit/provider-permissions.test.ts` fails if one is neither granted nor excluded with a reason, if a new resource type has no snapshot, or if the template starts using an excluded feature. Declared permissions are a strong guide, not proof: services can check more than they declare. Refresh the snapshot when resource types change |
| API Gateway service-linked role | Documented: creating an API creates `AWSServiceRoleForAPIGateway`. Our identities are denied `iam:CreateServiceLinkedRole`, so the owner must make sure the role exists before executing |
| Lambda requires 100 unreserved concurrency | Documented in the Lambda concurrency guide |
| Autonomous AWS behaviour such as service-linked-role creation, first-use permissions of API Gateway access logging | **Unverified** until deploy |
