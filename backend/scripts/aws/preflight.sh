#!/usr/bin/env bash
# Read-only preflight. Safe to run before approval: identity, tooling, account limits. Creates nothing.
source "$(dirname "$0")/lib.sh"
echo "== tooling =="
command -v aws >/dev/null || { echo "MISSING: aws cli"; exit 1; }; aws --version 2>&1 | head -1
if command -v sam >/dev/null; then sam --version; else echo "MISSING: aws-sam-cli (needs your approval to install; see docs/DEPLOYMENT.md section 3)"; fi
node_major="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo none)"
echo "node major: $node_major (24 required for the verification suite)"
echo "== identity =="
require_identity
echo "== Lambda account settings (decides ReservedConcurrency) =="
aws lambda get-account-settings --query '{ConcurrentExecutions:AccountLimit.ConcurrentExecutions,Unreserved:AccountLimit.UnreservedConcurrentExecutions}' --output table || echo "(lambda:GetAccountSettings not yet permitted: bootstrap first)"
echo "Rule: reserved concurrency needs Unreserved minus the reservation to stay >= 100. If Unreserved < 106, deploy with ReservedConcurrency=0."
echo "== existing stacks (names only) =="
aws cloudformation describe-stacks --stack-name "$MONLUME_BOOTSTRAP_STACK" --query 'Stacks[0].StackStatus' --output text 2>/dev/null || echo "bootstrap stack: not found"
aws cloudformation describe-stacks --stack-name "$MONLUME_STACK" --query 'Stacks[0].StackStatus' --output text 2>/dev/null || echo "app stack: not found"
