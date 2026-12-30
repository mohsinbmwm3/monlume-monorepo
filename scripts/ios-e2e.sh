#!/bin/sh
# Starts a loopback-only mock backend with test controls (throwaway synthetic accounts, on-demand purge) for the iOS LiveSyncTests.
# Usage: scripts/ios-e2e.sh   then run the MonLume tests in Xcode. Override the port with MONLUME_LOCAL_PORT and MONLUME_E2E_URL.
cd "$(dirname "$0")/../backend" || exit 1
MONLUME_LOCAL_TEST_CONTROLS=1 MONLUME_LOCAL_PORT="${MONLUME_LOCAL_PORT:-8788}" exec npm run local
