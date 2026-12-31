# monlume-backend

Secure serverless backend foundation for MonLume (iOS now; Android and web later). TypeScript, Node.js 24 runtime target, AWS Lambda + HTTP API + Cognito + DynamoDB, defined with AWS SAM and an OpenAPI 3.1 contract.

**Status: local-first, opt-in sync foundation. A development stack is deployed (`../docs/AWS_DEPLOYMENT_STATUS.md`). Fictional data only.** This scaffold is not production-secure or legally compliant; see `docs/SECURITY.md` and `docs/THREAT_MODEL.md`.

## Quick start

```bash
npm ci
npm run check        # typecheck + lint + tests + secret scan
npm run local        # mock API on http://127.0.0.1:8787 (synthetic identities, in-memory, seeded)
npm run smoke        # in another shell: smoke test against the local server
npm run build        # typecheck + esbuild bundle check for both Lambdas (verifies no local code ships)
npm run gen:openapi  # regenerate docs/openapi.yaml from docs/openapi.base.yaml + zod schemas
npm run gen:authz    # regenerate docs/AUTHORIZATION_MATRIX.md from the route table
npm run test:ddb     # full suite against a DynamoDB endpoint (docker compose up -d first)
npx tsx scripts/gen-examples.ts   # regenerate docs/examples (a test fails if they drift)
```

Local server: send `x-local-identity: alice` (seeded with fictional data) or `bob` (empty). Optional `x-local-scopes` and `x-local-auth-age` (seconds) simulate scopes and re-authentication age. The local server refuses to start in AWS, with `NODE_ENV=production`, or with a non-local stage.

## Layout

- `docs/openapi.yaml`: the API contract (source of truth for clients). `docs/examples/*.json`: real outputs of the code.
- `src/api`: router, HTTP helpers, errors. `src/auth`: token-context checks. `src/sync`: schemas, mutation engine, pull. `src/domain`: pure money, card, charge, wealth, overview logic. `src/repositories`: interface, in-memory fake, DynamoDB implementation. `src/local`: local-only server and synthetic identities (never bundled).
- `template.yaml`: SAM stack (deployed as `monlume-dev`). `docs/*.md`: architecture, authentication, authorization matrix, sync, privacy and encryption, security review, financial review, iOS contract alignment, deployment readiness, retention, deployment.

## Node version

Lambda runtime target is `nodejs24.x`. `npm run check`, `npm run build` and `sam build` were run on Node 24.24.0 in the authoring sandbox. Re-run on your machine before deployment.

> This directory is part of the MonLume monorepo (see ../docs/MONOREPO.md). It still installs, builds and tests on its own: `npm ci && npm run check && npm run build`.
