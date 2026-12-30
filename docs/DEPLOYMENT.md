# Deployment plan (FOR OWNER APPROVAL; nothing has been or will be deployed without it)

## Prerequisites (owner)
1. A **dedicated personal AWS account** (or an isolated one you own); not employer, not the Resume Builder account. Name the AWS CLI profile and confirm region `ap-south-1` (verify Lambda `nodejs24.x`, Cognito, DynamoDB availability there first).
2. Temporary credentials (IAM Identity Center or short-lived role); no long-lived keys in files.
3. Install SAM CLI; run `sam validate --lint` and `sam build` locally.
4. Create SSM SecureString `/monlume/dev/cursor-signing-key` (base64 of 32 random bytes) manually.
5. Decide: callback/logout URIs (e.g. `monlume://auth/callback`), alert email, budget amount.

## Resource inventory (dev stack `monlume-dev`)
Cognito user pool, resource server, public app client, hosted-UI domain; HTTP API + `$default` stage; 1 Lambda (arm64, 512 MiB, 15 s, reserved concurrency 5); 2 DynamoDB on-demand tables (data with PITR, ops with TTL); 2 CloudWatch log groups (14-day retention); 5 alarms; 1 SNS topic + email subscription; 1 Budgets budget. IAM role for the Lambda (least privilege, in template).

## Estimated cost (indicative, NOT verified with the AWS pricing calculator)
At near-zero synthetic traffic expect roughly single-digit USD per month or less, dominated by small fixed items (CloudWatch alarms ~ $0.10 each, PITR and storage on near-empty tables, logs). Per-request services (HTTP API, Lambda, DynamoDB on-demand, Cognito within free tier) scale with use. Confirm with the pricing calculator before approving. Budget alerts are monitoring, not a cap.

## Evaluations pending
- **Customer-managed KMS** for DynamoDB: adds key cost (~$1/month/key plus requests), gives key-policy control and audit; rotation annual. Default AWS-managed encryption does not stop a compromised privileged identity. Decide before real data.
- **REST API + WAF** (or CloudFront edge) before general release; HTTP API cannot attach WAF. No direct-origin bypass if an edge is added.
- Cognito refresh-token rotation, MFA policy, Google/Apple IdPs (secrets from Secrets Manager, never in the template).

## Steps (after approval)
`sam build` → `sam deploy --guided --profile <approved> --region ap-south-1` (confirm changeset) → record outputs → smoke with synthetic accounts → real OAuth/PKCE test → negative auth + two-user isolation tests → inspect logs.

## Rollback
`sam deploy` previous template/version. Data table, user pool are `Retain`: a rollback or stack delete leaves data intact. To remove everything: delete stack, then (explicitly, separately) delete retained table/pool and SSM parameter.

## Questions for the owner
1. AWS account/profile and region confirmation? 2. Budget amount and alert email? 3. Callback URI scheme? 4. Google/Apple sign-in in dev or Cognito-only first? 5. Accept 90-day idempotency horizon and 14-day log retention? 6. CMK now or later?
