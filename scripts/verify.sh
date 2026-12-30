#!/usr/bin/env bash
# Local verification for the whole monorepo. Skips iOS builds when Xcode isn't available. Never deploys; needs no AWS credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "== contracts"; scripts/sync-contracts.sh --check
echo "== secret scan"; scripts/scan-secrets.sh
echo "== swift DTOs vs backend examples"; python3 scripts/check-wire-contract.py
echo "== ios boundaries"; bash ios/tools/check_boundaries.sh
echo "== ios fixtures reproducible"; (cd ios && python3 tools/gen_demo_statements.py >/dev/null) && git diff --quiet -- contracts ios/MonLume/Data/Demo || { echo "generator output differs from committed files"; exit 1; }
echo "== backend"; (cd backend && npm ci && npm run check && npm run build)
if command -v xcodebuild >/dev/null && command -v xcodegen >/dev/null; then
  echo "== ios build and test"; (cd ios && xcodegen generate && xcodebuild test -scheme MonLume -destination "${IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}")
else
  echo "== ios build and test: SKIPPED (xcodebuild or xcodegen not found)"
fi
