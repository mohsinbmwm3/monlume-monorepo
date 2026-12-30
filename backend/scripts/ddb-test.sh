#!/usr/bin/env bash
# Runs the full test suite against a DynamoDB-compatible endpoint.
# Usage: MONLUME_TEST_DYNAMODB_ENDPOINT=http://127.0.0.1:8000 bash scripts/ddb-test.sh
# Start real DynamoDB Local first with: docker compose up -d dynamodb-local
set -euo pipefail
: "${MONLUME_TEST_DYNAMODB_ENDPOINT:=http://127.0.0.1:8000}"
export MONLUME_TEST_DYNAMODB_ENDPOINT
export AWS_ACCESS_KEY_ID=local AWS_SECRET_ACCESS_KEY=local AWS_REGION=ap-south-1
npx vitest run "$@"
