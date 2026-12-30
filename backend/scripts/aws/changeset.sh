#!/usr/bin/env bash
# Builds and creates (does NOT execute) a CloudFormation change set for monlume-dev, then prints the resource changes.
# Usage: AWS_ALERT_EMAIL=you@example.com bash scripts/aws/changeset.sh   (from backend/)
source "$(dirname "$0")/lib.sh"
require_identity
cd "$(dirname "$0")/../.."
: "${AWS_ALERT_EMAIL:?set AWS_ALERT_EMAIL (receives alarm and budget mail)}"
: "${MONLUME_BUDGET_USD:?set MONLUME_BUDGET_USD (monthly alert threshold in USD, confirmed by the owner)}"
RESERVED="${MONLUME_RESERVED_CONCURRENCY:-0}"
bucket="$(aws cloudformation describe-stacks --stack-name "$MONLUME_BOOTSTRAP_STACK" --query "Stacks[0].Outputs[?OutputKey=='ArtifactBucketName'].OutputValue" --output text)"
role="$(aws cloudformation describe-stacks --stack-name "$MONLUME_BOOTSTRAP_STACK" --query "Stacks[0].Outputs[?OutputKey=='CloudFormationExecutionRoleArn'].OutputValue" --output text)"
boundary="$(aws cloudformation describe-stacks --stack-name "$MONLUME_BOOTSTRAP_STACK" --query "Stacks[0].Outputs[?OutputKey=='LambdaRoleBoundaryArn'].OutputValue" --output text)"
export PATH="$PWD/node_modules/.bin:$PATH"
sam build --template-file template.yaml
cs="monlume-dev-$(date -u +%Y%m%dt%H%M%S)"
sam deploy --stack-name "$MONLUME_STACK" --region "$AWS_REGION" --s3-bucket "$bucket" --s3-prefix monlume-dev --role-arn "$role" \
  --capabilities CAPABILITY_IAM --no-execute-changeset --no-confirm-changeset --no-fail-on-empty-changeset \
  --parameter-overrides "Stage=dev CallbackUrls=monlume://auth/callback LogoutUrls=monlume://auth/logout AlertEmail=$AWS_ALERT_EMAIL MonthlyBudget=$MONLUME_BUDGET_USD BudgetCurrency=USD ReservedConcurrency=$RESERVED RoleBoundaryArn=$boundary" \
  --tags "app=monlume" "stage=dev"
latest="$(aws cloudformation list-change-sets --stack-name "$MONLUME_STACK" --query 'reverse(sort_by(Summaries,&CreationTime))[0].ChangeSetName' --output text)"
echo "== change set: $latest =="
aws cloudformation describe-change-set --stack-name "$MONLUME_STACK" --change-set-name "$latest" \
  --query 'Changes[].ResourceChange.{Action:Action,Type:ResourceType,LogicalId:LogicalResourceId,Replacement:Replacement}' --output table
echo "Review the table, then execute with: I_APPROVE_CHANGESET=$latest bash scripts/aws/execute-changeset.sh"
