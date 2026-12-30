# Deployment readiness checklist

Nothing has been deployed. Tick an item only after you have evidence.

## Verified in the sandbox

Milestone C additions: 265 tests pass (route authorization inventory, scope separation, recent-auth, claim hygiene, account states, leakage, abuse bounds). `sam validate --lint` and cfn-lint pass with the new scopes, 10 minute tokens and refresh rotation. CI workflow added (never deploys).

- [x] Typecheck, lint, 265 tests and secret scan pass on Node 24.24.0 (`npm run check`)
- [x] 11 DynamoDB repository tests and the full suite file by file pass against moto's DynamoDB server
- [x] `sam validate --lint` reports a valid template
- [x] `sam build` succeeds on Node 24; bundle contains no local or test code
- [x] `cfn-lint` clean
- [x] `npm audit`: 0 vulnerabilities
- [x] OpenAPI and examples regenerate with no drift
- [x] TypeScript engine reproduces the iOS golden fixtures

## Milestone E2 additions (static, local)

- [x] Deployment guardrail tests evaluate the bootstrap policies (explicit deny, allow, conditions) for privilege escalation, boundary removal, wildcard IAM scope and unauthorized execution, and were mutation-checked
- [x] Verification gate before any change set (Node 24.x, clean tree, install, check, build, audit, SAM validate)
- [x] Exact-ARN, digest-checked, version-pinned execution path

## Not verified (blocking)

- [ ] Bootstrap stack creates cleanly with the named-IAM capability and the new policies (first AWS action; owner console)
- [ ] Change set shows exactly two IAM roles and no other IAM resource
- [ ] `ChangeSetName` condition behaviour with an ARN-identified ExecuteChangeSet
- [ ] `sam package --use-json` flag on the installed SAM CLI

- [ ] `tests/aws/auth.aws.test.ts` against a deployed dev stack (gateway signature, issuer, audience, expiry, scope, no-store)
- [ ] Cognito: `auth_time` stays fixed on refresh; refresh rotation and revocation; step-up scope subsets and forced re-login; PKCE enforcement; 10 minute access tokens issued
- [ ] TLS 1.2 minimum on the endpoint (scan)
- [ ] DynamoDB encryption, PITR and the sparse index on AWS

- [ ] Real DynamoDB Local run (`docker compose up -d`, then `npm run test:ddb`). moto is a stand-in; semantics can differ.
- [ ] A single full-suite run against moto. Sustained load made the sandbox moto server die, so files ran one at a time with a fresh server.
- [ ] Real Cognito, authorizer and scope behaviour
- [ ] Purge, export, wipe and alarms on AWS
- [ ] Budget amount and USD currency confirmed by the owner
- [ ] `nodejs24.x` available in us-east-1 (change set creation will show)
- [ ] Hosted-UI sign-in works with an empty `ExplicitAuthFlows` list
- [ ] Lambda account limits allow reserved concurrency (else `ReservedConcurrency=0`)
- [ ] iOS adapter built and run against the contract

## Owner decisions

- [ ] Money wire format: decimal strings (current) or JSON numbers
- [ ] End-to-end encryption or server-side compute
- [ ] Customer-managed KMS
- [ ] Dedicated personal AWS account and profile; alert email
- [ ] WAF or REST API edge before general release
- [ ] Consent text and privacy wording for sync

## Provisional settings applied

Region us-east-1; budget threshold in USD (amount to be confirmed; the earlier INR 500 placeholder is not reinterpreted); callback `monlume://auth/callback`; Cognito only; Google and Apple deferred; 90-day idempotency; 14-day log retention; no CMK.

## Pre-deploy steps

1. Create the cursor-signing SSM SecureString out of band.
2. `sam validate --lint`, `sam build`, review the changeset.
3. Deploy only with explicit approval, to the dedicated account.
4. Run negative auth tests, two-user isolation and consent gating against the stack.
5. Exercise delete, export and wipe with synthetic users; confirm the purge schedule and alarm.
6. Inspect logs for bodies, tokens and amounts.

## Pre-beta gates (real data)

Independent security review, restore test, incident runbook, privacy notice and consent text reviewed by Legal, E2EE decision, WAF or edge decision, dependency and SBOM policy.
