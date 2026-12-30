# monlume-backend

Secure serverless backend foundation for MonLume (iOS now; Android and web later). TypeScript, Node.js 24 runtime target, AWS Lambda + HTTP API + Cognito + DynamoDB, defined with AWS SAM and an OpenAPI 3.1 contract.

**Status: local-first foundation. Nothing is deployed. No AWS resources exist. Fictional data only.** This scaffold is not production-secure or legally compliant; see `docs/SECURITY.md` and `docs/THREAT_MODEL.md`.

## Quick start

```bash
npm ci
npm run check        # typecheck + lint + tests + secret scan
npm run local        # mock API on http://127.0.0.1:8787 (synthetic identities, in-memory, seeded)
npm run smoke        # in another shell: smoke test against the local server
npm run build        # typecheck + esbuild bundle check (verifies no local code ships)
npx tsx scripts/gen-examples.ts   # regenerate docs/examples (a test fails if they drift)
```

Local server: send `x-local-identity: alice` (seeded with fictional data) or `bob` (empty). Optional `x-local-scopes` and `x-local-auth-age` (seconds) simulate scopes and re-authentication age. The local server refuses to start in AWS, with `NODE_ENV=production`, or with a non-local stage.

## Layout

- `docs/openapi.yaml`: the API contract (source of truth for clients). `docs/examples/*.json`: real outputs of the code.
- `src/api`: router, HTTP helpers, errors. `src/auth`: token-context checks. `src/sync`: schemas, mutation engine, pull. `src/domain`: pure money, card, charge, wealth, overview logic. `src/repositories`: interface, in-memory fake, DynamoDB implementation. `src/local`: local-only server and synthetic identities (never bundled).
- `template.yaml`: proposed SAM stack (not deployed). `docs/*.md`: architecture, security, threat model, retention, deployment, iOS integration.

## Node version

Lambda runtime target is `nodejs24.x`. Local tooling here was exercised on Node 22 (the only version available when this was written); the code uses no Node 24-only APIs, but re-run `npm run check` on Node 24 before deployment.
