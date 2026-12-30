#!/usr/bin/env bash
# Verifies, builds, packages (version-pinned artifacts) and CREATES (never executes) a change set for monlume-dev.
# Usage (from backend/):  AWS_ALERT_EMAIL=you@example.com MONLUME_BUDGET_USD=10 bash scripts/aws/changeset.sh
source "$(dirname "$0")/lib.sh"
cd "$(dirname "$0")/../.."
: "${AWS_ALERT_EMAIL:?set AWS_ALERT_EMAIL (receives alarm and budget mail)}"
: "${MONLUME_BUDGET_USD:?set MONLUME_BUDGET_USD (monthly alert threshold in USD, confirmed by the owner)}"
RESERVED="${MONLUME_RESERVED_CONCURRENCY:-0}"

require_identity
bash scripts/aws/verify-before-changeset.sh          # Node 24, clean tree, ci, check, build, audit, sam validate: aborts on any failure

out() { aws cloudformation describe-stacks --stack-name "$MONLUME_BOOTSTRAP_STACK" --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
bucket="$(out ArtifactBucketName)"; role="$(out CloudFormationExecutionRoleArn)"; boundary="$(out LambdaRoleBoundaryArn)"
for v in "$bucket" "$role" "$boundary"; do [ -n "$v" ] && [ "$v" != "None" ] || { echo "ABORT: bootstrap outputs missing (is $MONLUME_BOOTSTRAP_STACK created and readable? run preflight.sh)" >&2; exit 1; }; done
[ "$(aws s3api get-bucket-versioning --bucket "$bucket" --query Status --output text)" = "Enabled" ] || { echo "ABORT: artifact bucket versioning is not Enabled" >&2; exit 1; }

export PATH="$PWD/node_modules/.bin:$PATH"
mkdir -p .deploy
commit="$(git rev-parse --short HEAD)"
sam build --template-file template.yaml
sam package --template-file .aws-sam/build/template.yaml --s3-bucket "$bucket" --s3-prefix "monlume-dev/$commit" --region "$AWS_REGION" --use-json --output-template-file .deploy/packaged.json
node scripts/aws/pin-artifacts.mjs .deploy/packaged.json .deploy/pinned.json .deploy/artifacts.json
size="$(wc -c < .deploy/pinned.json)"
[ "$size" -le 51200 ] || { echo "ABORT: pinned template is $size bytes (limit 51200 for --template-body)" >&2; exit 1; }

errf="$(mktemp)"
if aws cloudformation describe-stacks --stack-name "$MONLUME_STACK" >/dev/null 2>"$errf"; then type=UPDATE
elif [ "$(classify_aws_error "$(cat "$errf")")" = "MISSING" ]; then type=CREATE
else echo "ABORT: cannot determine stack state: $(head -n1 "$errf")" >&2; rm -f "$errf"; exit 1; fi
rm -f "$errf"

cs="monlume-dev-${commit}-$(date -u +%Y%m%dt%H%M%S)"
aws cloudformation create-change-set --stack-name "$MONLUME_STACK" --change-set-name "$cs" --change-set-type "$type" \
  --template-body "file://.deploy/pinned.json" --role-arn "$role" \
  --capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND \
  --parameters "ParameterKey=Stage,ParameterValue=dev" "ParameterKey=CallbackUrls,ParameterValue=monlume://auth/callback" \
    "ParameterKey=LogoutUrls,ParameterValue=monlume://auth/logout" "ParameterKey=AlertEmail,ParameterValue=$AWS_ALERT_EMAIL" \
    "ParameterKey=MonthlyBudget,ParameterValue=$MONLUME_BUDGET_USD" "ParameterKey=BudgetCurrency,ParameterValue=USD" \
    "ParameterKey=ReservedConcurrency,ParameterValue=$RESERVED" "ParameterKey=RoleBoundaryArn,ParameterValue=$boundary" \
  --tags Key=app,Value=monlume Key=stage,Value=dev >/dev/null
aws cloudformation wait change-set-create-complete --stack-name "$MONLUME_STACK" --change-set-name "$cs"

arn="$(aws cloudformation describe-change-set --stack-name "$MONLUME_STACK" --change-set-name "$cs" --query ChangeSetId --output text)"
changes="$(aws cloudformation describe-change-set --change-set-name "$arn" --query 'Changes[].ResourceChange.[Action,LogicalResourceId,ResourceType,Replacement]' --output json)"
digest="$(printf '%s' "$changes" | shasum -a 256 | awk '{print $1}')"
tsha="$(shasum -a 256 .deploy/pinned.json | awk '{print $1}')"
node -e '
const [arn,name,digest,tsha,commit]=process.argv.slice(1);
const a=JSON.parse(require("fs").readFileSync(".deploy/artifacts.json","utf8"));
require("fs").writeFileSync(`.deploy/review-${name}.json`,JSON.stringify({changeSetArn:arn,changeSetName:name,changesDigest:digest,templateSha256:tsha,commit,artifacts:a,createdAt:new Date().toISOString()},null,2));
' "$arn" "$cs" "$digest" "$tsha" "$commit"
echo "== change set =="; echo "name:   $cs"; echo "arn:    $arn"; echo "digest: $digest"; echo "type:   $type   commit: $commit"
aws cloudformation describe-change-set --change-set-name "$arn" --query 'Changes[].ResourceChange.{Action:Action,LogicalId:LogicalResourceId,Type:ResourceType,Replacement:Replacement}' --output table
cat <<MSG
Review the table. Nothing has been executed. Approval (either path executes THIS ARN only):
  Owner path (preferred): in the console, CloudFormation, stack monlume-dev, Change sets, open "$cs", confirm the ARN above, Execute.
  Script path (needs AllowExecuteChangeSet=true and ApprovedChangeSetName=$cs on the bootstrap stack):
    I_APPROVE_CHANGESET_ARN=$arn I_APPROVE_DIGEST=$digest bash scripts/aws/execute-changeset.sh
MSG
