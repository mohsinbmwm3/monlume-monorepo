#!/usr/bin/env bash
# Copies canonical fixtures from contracts/ into the backend test fixtures, or with --check verifies they match.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/contracts/fixtures"; dst="$root/backend/tests/fixtures/ios"
rc=0
for f in golden-statements.json golden-expected.json; do
  if [ "${1:-}" = "--check" ]; then
    cmp -s "$src/$f" "$dst/$f" || { echo "DRIFT: $f differs between contracts/fixtures and backend/tests/fixtures/ios"; rc=1; }
  else
    cp "$src/$f" "$dst/$f"; echo "synced $f"
  fi
done
[ "${1:-}" = "--check" ] && [ $rc -eq 0 ] && echo "contracts and backend fixtures match"
exit $rc
