# Monorepo guide

One Git repository, one product. No submodules and no nested repositories.

```
monlume/
  ios/         SwiftUI app, tests, XcodeGen project.yml, iOS docs
  backend/     TypeScript backend, AWS SAM template, backend docs and tests
  android/     Reserved (README only)
  contracts/   API contract and golden fixtures shared by every client and the backend
  docs/        Shared documentation (this file, ARCHITECTURE.md)
  scripts/     verify.sh, sync-contracts.sh, scan-secrets.sh
  .github/workflows/  backend-ci, ios-ci, contracts
```

## Run it
Backend (Node 22+; CI uses 24):

    cd backend && npm ci && npm run check && npm run build
    npm run local                      # mock API on http://127.0.0.1:8787
    npm run test:ddb                   # needs DynamoDB Local (docker compose up -d dynamodb-local)

iOS (Xcode 16+, `brew install xcodegen`):

    cd ios && xcodegen generate
    xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
    bash tools/check_boundaries.sh

Everything: `scripts/verify.sh` (skips iOS when Xcode is missing).

The Xcode project is generated and git-ignored. Re-run `xcodegen generate` after adding or moving files.

## Contract rules
- `contracts/` is canonical. Money is integer minor units, sent as JSON strings.
- Changing a fixture: edit `ios/tools/gen_demo_statements.py`, run it, then `scripts/sync-contracts.sh`, commit all outputs together.
- CI fails when `backend/tests/fixtures/ios/` drifts from `contracts/fixtures/` or when the generator output differs from what is committed.

## CI
Each workflow runs only for its paths plus `contracts/**`. None deploys, none uses AWS credentials. There is no Android workflow until an Android app exists. The iOS workflow has not yet run on a real runner.

## Safety
Only fictional data belongs here. Never commit credentials, keys, certificates, `.env` files, real financial records or local databases; `.gitignore` blocks the common ones and `scripts/scan-secrets.sh` is a heuristic backstop. AWS deployment needs explicit owner approval (`backend/docs/DEPLOYMENT.md`).

## History
`backend/` was imported with `git subtree add` (no squash); its original commits, including 8cb5755, 6d3145a, 0065562, e427b65 and 6454e16, keep their hashes. The iOS work was committed in dependency order during migration; it had no prior Git history. Intermediate iOS commits were not compiled individually. Only the final tree is the unit of verification.

## iOS to backend (read-only)
`ios/docs/NETWORKING.md` describes the client, the Debug local-backend setup and the remaining contract differences. `scripts/check-wire-contract.py` compares the Swift DTOs with the backend's example responses and runs in the `contracts` workflow.
