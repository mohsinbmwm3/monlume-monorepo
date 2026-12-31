# MonLume

See your money clearly. Personal financial intelligence, built as one product with three parts.

| Directory | What it is | Status |
|---|---|---|
| `ios/` | Native SwiftUI app (iOS and iPadOS 17+) | Builds and passes its tests in the simulator; not yet run on an iPhone |
| `backend/` | TypeScript serverless backend and AWS SAM template | Development stack deployed (docs/AWS_DEPLOYMENT_STATUS.md); signed-in use not yet verified |
| `android/` | Future Kotlin and Jetpack Compose app | Reserved |
| `contracts/` | API contract and shared golden fixtures | Canonical source for both clients and the backend |
| `docs/` | Product, architecture and engineering docs | |
| `scripts/` | Shared verification scripts | |

All data in the repository is fictional. Real financial data must never be committed. Only a development stack is deployed, and it must hold fictional data only.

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
