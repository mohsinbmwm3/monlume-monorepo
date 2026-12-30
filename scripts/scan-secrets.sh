#!/usr/bin/env bash
# Heuristic secret and card-number scan over the whole repository (reuses the backend scanner). Not a substitute for a real scanner.
set -euo pipefail
cd "$(dirname "$0")/.."
node scripts/scan-secrets-root.mjs
