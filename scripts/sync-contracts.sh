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
[ "${1:-}" = "--check" ] && [ $rc -eq 0 ] && echo "contracts and backend fixtures match" || true

# API example responses: the backend is authoritative (generated from real handler output); contracts/ keeps copies for the clients.
ex_src="$root/backend/docs/examples"; ex_dst="$root/contracts/api-examples"
for f in me overview charges-audit cost-of-credit error.unauthenticated error.sync-not-enabled error.not-implemented; do
  if [ "${1:-}" = "--check" ]; then
    cmp -s "$ex_src/$f.response.json" "$ex_dst/$f.response.json" || { echo "DRIFT: $f.response.json differs between backend/docs/examples and contracts/api-examples"; rc=1; }
  else
    cp "$ex_src/$f.response.json" "$ex_dst/$f.response.json"; echo "synced $f.response.json"
  fi
done
[ "${1:-}" = "--check" ] && [ $rc -eq 0 ] && echo "api examples match"
exit $rc
