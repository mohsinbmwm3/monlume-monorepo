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
| Execution IAM | API role: GetItem, PutItem, UpdateItem, Query on both tables (transactions need only the item-level actions), read one SSM parameter. Purge role: adds DeleteItem, BatchWriteItem and the `gsi1` index | Unchanged; bounded by an IAM permissions boundary (bootstrap) |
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

`monlume-developer` cannot create IAM or CloudFormation resources today, and should not gain admin. `infra/bootstrap.yaml` creates, derived from `template.yaml`:

1. `monlume-dev-artifacts-845346050401-us-east-1`: private S3 bucket (block public access, SSE-S3, TLS only, 30-day expiry).
2. `monlume-dev-cfn-exec`: CloudFormation execution role, scoped to `monlume-dev-*` resources by ARN. It can create IAM roles only named `monlume-dev-*`, only with the permissions boundary attached, and attach only `AWSLambdaBasicExecutionRole`. `iam:PassRole` only to Lambda.
3. `monlume-dev-lambda-boundary`: upper bound for the Lambda roles (own logs, app tables, one SSM parameter).
4. `monlume-dev-developer-deploy`: attached to `monlume-developer`. It can create change sets only if they name the execution role, pass only that role to CloudFormation, use the artifact bucket, write (not read) `/monlume/dev/*` SSM parameters, manage synthetic Cognito users, and read-only verify. No IAM writes (explicitly denied), no Organizations, no billing.
5. Two optional policies that are **not attached by default**: `monlume-dev-execute-changeset` and `monlume-dev-delete-stack`. You switch them on by updating the bootstrap stack (`AllowExecuteChangeSet=true`, `AllowStackDeletion=true`) and switch them off again afterwards.

Console steps:

1. Sign in to the console as the account's administrative user (not root, unless you have no other admin, and then only for this one step).
2. Region `us-east-1`. CloudFormation, Create stack, With new resources, upload `backend/infra/bootstrap.yaml`.
3. Stack name `monlume-dev-bootstrap`. Leave defaults. Acknowledge that it creates IAM resources (`CAPABILITY_NAMED_IAM`).
4. Review the change set summary, create. Copy the three outputs.
5. Tell me it is done. I will not receive credentials.

Account-wide or shared effects: a CloudWatch Logs **resource policy** is written for API Gateway access logs (account and region wide, standard AWS behaviour). Cognito, DynamoDB and Lambda resources are new and named `monlume-dev-*`. The first use of a service can create a service-linked role; that is not pre-granted, so if one is needed the deploy fails and tells you. Nothing existing is modified.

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
| IAM | 2 Lambda execution roles (bounded), 1 execution role, 1 boundary policy, 3 managed policies (bootstrap) |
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

1. Approve this plan and the bootstrap stack (section 4); run the bootstrap in your console.
2. Alert email address.
3. Budget amount and currency (section 7).
4. Permission to install SAM CLI (user-scoped) if `preflight.sh` reports it missing.
5. Confirm `monlume://auth/callback` and `monlume://auth/logout` with the iOS team.
6. Confirm results of `bash scripts/aws/preflight.sh` (identity, Lambda limits).

## 9. Sequence after approval

1. `preflight.sh` (identity guard, limits). 2. `create-cursor-key.sh`. 3. `AWS_ALERT_EMAIL=... MONLUME_BUDGET_USD=... bash scripts/aws/changeset.sh` builds both Lambdas and **creates but does not execute** a change set, printing every resource change. 4. You review. 5. You set `AllowExecuteChangeSet=true` on the bootstrap stack. 6. `I_APPROVE_CHANGESET=<name> bash scripts/aws/execute-changeset.sh`. 7. Post-deployment verification (`docs/DEPLOYMENT_READINESS.md`, `tests/aws/auth.aws.test.ts`). 8. Switch `AllowExecuteChangeSet` back to `false`.

The standard verification (`npm ci`, `npm run check`, `npm audit`, secret scan, SAM validate, bundle check) runs on Node 24 immediately before step 3.

## 10. Rollback and cleanup runbook

- Failed create: CloudFormation rolls the stack back; failure events are printed and kept. Nothing is weakened to force success. Fix the cause and create a new change set.
- Bad update: create a change set from the previous commit and apply the same way.
- Remove the app: set `AllowStackDeletion=true`, `aws cloudformation delete-stack --stack-name monlume-dev --role-arn <exec role>`. The **data table and user pool are `Retain`**: delete them separately and deliberately (`aws dynamodb delete-table`, Cognito console) when you are sure no data is needed. Delete SSM `/monlume/dev/cursor-signing-key` and the retained log groups if any.
- Remove bootstrap: empty the artifact bucket, then delete `monlume-dev-bootstrap` in the console.
- The CloudWatch Logs resource policy for API access logs may remain; it is harmless and account-wide.
