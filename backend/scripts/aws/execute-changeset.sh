#!/usr/bin/env bash
# Executes ONE reviewed change set, identified by its exact ARN and changes digest. Never picks a change set by recency.
source "$(dirname "$0")/lib.sh"
cd "$(dirname "$0")/../.."
arn="${I_APPROVE_CHANGESET_ARN:?set I_APPROVE_CHANGESET_ARN to the exact reviewed ARN}"
want_digest="${I_APPROVE_DIGEST:?set I_APPROVE_DIGEST to the digest printed at review}"
require_identity
re="^arn:aws:cloudformation:${AWS_REGION}:${MONLUME_EXPECTED_ACCOUNT}:changeSet/monlume-dev-[A-Za-z0-9-]+/[0-9a-f-]{36}$"
[[ "$arn" =~ $re ]] || { echo "ABORT: not a monlume-dev change set ARN in the approved account and region." >&2; exit 1; }
name="${arn#*:changeSet/}"; name="${name%%/*}"
manifest=".deploy/review-${name}.json"
[ -f "$manifest" ] || { echo "ABORT: review manifest $manifest not found; this change set was not created by changeset.sh here." >&2; exit 1; }
node -e '
const m=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
if(m.changeSetArn!==process.argv[2]) { console.error("ABORT: manifest ARN differs"); process.exit(1); }
' "$manifest" "$arn"
[ "$(git rev-parse --short HEAD)" = "$(node -p "require('./$manifest').commit")" ] || { echo "ABORT: HEAD is not the reviewed commit." >&2; exit 1; }
[ -z "$(git status --porcelain -- .)" ] || { echo "ABORT: working tree changed since review." >&2; exit 1; }
read -r stack status exec_status < <(aws cloudformation describe-change-set --change-set-name "$arn" --query '[StackName,Status,ExecutionStatus]' --output text)
[ "$stack" = "$MONLUME_STACK" ] && [ "$status" = "CREATE_COMPLETE" ] && [ "$exec_status" = "AVAILABLE" ] || { echo "ABORT: change set is $stack/$status/$exec_status, not monlume-dev/CREATE_COMPLETE/AVAILABLE." >&2; exit 1; }
now_digest="$(aws cloudformation describe-change-set --change-set-name "$arn" --query 'Changes[].ResourceChange.[Action,LogicalResourceId,ResourceType,Replacement]' --output json | shasum -a 256 | awk '{print $1}')"
[ "$now_digest" = "$want_digest" ] && [ "$now_digest" = "$(node -p "require('./$manifest').changesDigest")" ] || { echo "ABORT: changes digest mismatch; what you approved is not what would run." >&2; exit 1; }
# Reviewed artifacts must still be the exact pinned versions.
node -e '
const {execFileSync}=require("child_process");
for (const a of require("./"+process.argv[1]).artifacts) {
  const v=JSON.parse(execFileSync("aws",["s3api","head-object","--bucket",a.bucket,"--key",a.key,"--version-id",a.version,"--output","json"],{encoding:"utf8"})).VersionId;
  if (v!==a.version) { console.error("ABORT: artifact version mismatch for "+a.function); process.exit(1); }
}' "$manifest"
aws cloudformation execute-change-set --change-set-name "$arn"
if aws cloudformation wait stack-create-complete --stack-name "$MONLUME_STACK" 2>/dev/null || aws cloudformation wait stack-update-complete --stack-name "$MONLUME_STACK" 2>/dev/null; then
  aws cloudformation describe-stacks --stack-name "$MONLUME_STACK" --query 'Stacks[0].Outputs[].[OutputKey,OutputValue]' --output table
else
  echo "Deployment did not complete. Failure events (kept for diagnosis; nothing was weakened or retried):" >&2
  aws cloudformation describe-stack-events --stack-name "$MONLUME_STACK" --query "StackEvents[?contains(ResourceStatus,'FAILED')].[Timestamp,LogicalResourceId,ResourceStatusReason]" --output table >&2
  exit 1
fi
