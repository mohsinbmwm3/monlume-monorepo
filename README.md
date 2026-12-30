# MonLume

See your money clearly. Personal financial intelligence, built as one product with three parts.

| Directory | What it is | Status |
|---|---|---|
| `ios/` | Native SwiftUI app (iOS and iPadOS 17+) | Source complete; first build and test run pending |
| `backend/` | TypeScript serverless backend and AWS SAM template | Local and DynamoDB Local verified; not deployed |
| `android/` | Future Kotlin and Jetpack Compose app | Reserved |
| `contracts/` | API contract and shared golden fixtures | Canonical source for both clients and the backend |
| `docs/` | Product, architecture and engineering docs | |
| `scripts/` | Shared verification scripts | |

All data in the repository is fictional. Real financial data must never be committed. No part of this repository is deployed to AWS.

## Quick start

Backend (Node.js 22 or newer):

    cd backend
    npm ci
    npm run check        # typecheck, lint, tests, secret scan
    npm run build

iOS (Xcode 16 or newer, XcodeGen):

    cd ios
    xcodegen generate
    open MonLume.xcodeproj
    xcodebuild test -scheme MonLume -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

Whole repository:

    scripts/verify.sh

See `docs/MONOREPO.md` for layout, CI and contract rules.
