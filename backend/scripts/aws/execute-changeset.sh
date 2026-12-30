#!/usr/bin/env bash
# Executes a reviewed change set. Requires I_APPROVE_CHANGESET=<exact change set name>.
source "$(dirname "$0")/lib.sh"
require_identity
cs="${I_APPROVE_CHANGESET:?set I_APPROVE_CHANGESET to the exact reviewed change set name}"
aws cloudformation describe-change-set --stack-name "$MONLUME_STACK" --change-set-name "$cs" --query '[Status,ExecutionStatus]' --output text | grep -q "CREATE_COMPLETE.*AVAILABLE" \
  || { echo "ABORT: change set $cs is not available to execute." >&2; exit 1; }
aws cloudformation execute-change-set --stack-name "$MONLUME_STACK" --change-set-name "$cs"
if aws cloudformation wait stack-create-complete --stack-name "$MONLUME_STACK" 2>/dev/null || aws cloudformation wait stack-update-complete --stack-name "$MONLUME_STACK" 2>/dev/null; then
  aws cloudformation describe-stacks --stack-name "$MONLUME_STACK" --query 'Stacks[0].Outputs[].[OutputKey,OutputValue]' --output table
else
  echo "Deployment did not complete. Failure events (kept for diagnosis; nothing was weakened or retried):" >&2
  aws cloudformation describe-stack-events --stack-name "$MONLUME_STACK" --query "StackEvents[?contains(ResourceStatus,'FAILED')].[Timestamp,LogicalResourceId,ResourceStatusReason]" --output table >&2
  exit 1
fi
