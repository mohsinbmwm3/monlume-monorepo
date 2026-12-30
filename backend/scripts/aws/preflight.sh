#!/usr/bin/env bash
# Read-only preflight. Creates nothing. Distinguishes: OK, ACCESS_DENIED (permission missing), MISSING (resource absent),
# AUTH (not logged in or expired), THROTTLED, OTHER (unexpected; message shown).
source "$(dirname "$0")/lib.sh"
fail=0
echo "== tooling =="
command -v aws >/dev/null && aws --version 2>&1 | head -1 || { echo "aws cli: MISSING"; fail=1; }
if command -v sam >/dev/null; then echo "sam: $(sam --version)"; else echo "sam: MISSING (install with your approval, user scope: pipx install aws-sam-cli)"; fail=1; fi
node_v="$(node -p 'process.versions.node' 2>/dev/null || echo none)"
case "$node_v" in 24.*) echo "node: $node_v";; *) echo "node: $node_v (24.x REQUIRED for verification and build)"; fail=1;; esac
echo "== identity =="
require_identity
echo "== permissions and resources =="
probe "lambda account settings (decides ReservedConcurrency)" aws lambda get-account-settings || true
aws lambda get-account-settings --query '{Total:AccountLimit.ConcurrentExecutions,Unreserved:AccountLimit.UnreservedConcurrentExecutions}' --output text 2>/dev/null | awk '{print "  concurrency total="$1" unreserved="$2"; reserve only if unreserved minus 6 >= 100 (else ReservedConcurrency=0)"}' || true
probe "bootstrap stack readable"      aws cloudformation describe-stacks --stack-name "$MONLUME_BOOTSTRAP_STACK" || true
probe "app stack readable"            aws cloudformation describe-stacks --stack-name "$MONLUME_STACK" || true
probe "artifact bucket versioning"    aws s3api get-bucket-versioning --bucket "monlume-dev-artifacts-${MONLUME_EXPECTED_ACCOUNT}-${AWS_REGION}" || true
probe "cursor key metadata"           aws ssm describe-parameters --parameter-filters "Key=Name,Option=Equals,Values=/monlume/dev/cursor-signing-key" || true
echo "Meaning: MISSING for the stacks and bucket is expected before bootstrap; ACCESS_DENIED means the policy in infra/bootstrap.yaml is not applied yet or too narrow; AUTH means log in again; OTHER needs investigation."
[ "$fail" -eq 0 ] || { echo "preflight: tooling problems above must be fixed" >&2; exit 1; }
