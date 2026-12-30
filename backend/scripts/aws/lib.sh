# shellcheck shell=bash
# Identity guard and AWS error classification. Every script calls require_identity before any other AWS operation.
# Prints only the (non-secret) account id and ARN. Never prints credentials.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=env.sh
source "$here/env.sh"

[ -f "$AWS_CONFIG_FILE" ] || { echo "ABORT: $AWS_CONFIG_FILE not found (expected the isolated MonLume config)." >&2; exit 1; }

# classify_aws_error <stderr text> -> one of: ACCESS_DENIED | MISSING | AUTH | THROTTLED | OTHER
classify_aws_error() {
  local t="$1"
  case "$t" in
    *ExpiredToken*|*InvalidClientTokenId*|*"Unable to locate credentials"*|*"credentials"*"expired"*|*"Token has expired"*|*SignatureDoesNotMatch*|*"aws login"*|*"Error loading SSO Token"*) echo AUTH;;
    *AccessDenied*|*"not authorized to perform"*|*UnauthorizedOperation*|*"is not authorized"*|*"explicit deny"*) echo ACCESS_DENIED;;
    *"does not exist"*|*ResourceNotFoundException*|*NoSuchEntity*|*NoSuchBucket*|*"Stack with id"*|*ParameterNotFound*) echo MISSING;;
    *Throttl*|*"Rate exceeded"*|*TooManyRequests*) echo THROTTLED;;
    *) echo OTHER;;
  esac
}

# probe <label> <aws command...>: runs read-only, prints "label: OK|ACCESS_DENIED|MISSING|AUTH|THROTTLED|OTHER (detail)".
# Never prints the command output on success (it may contain data); only a one-line, redacted error summary on failure.
probe() {
  local label="$1"; shift
  local err rc=0
  err="$("$@" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then echo "$label: OK"; return 0; fi
  local cls; cls="$(classify_aws_error "$err")"
  local first; first="$(printf '%s' "$err" | head -n1 | sed -E 's/[0-9]{12}/<account>/g' | cut -c1-160)"
  echo "$label: $cls ($first)"
  return 1
}

# change_set_type: prints CREATE or UPDATE for the app stack; aborts in any state that cannot take a change set.
# A stack that only holds unexecuted change sets is REVIEW_IN_PROGRESS and still needs CREATE.
change_set_type() {
  local status errf cls
  errf="$(mktemp)"
  if ! status="$(aws cloudformation describe-stacks --stack-name "$MONLUME_STACK" --query 'Stacks[0].StackStatus' --output text 2>"$errf")"; then
    cls="$(classify_aws_error "$(cat "$errf")")"
    if [ "$cls" = "MISSING" ]; then rm -f "$errf"; echo CREATE; return 0; fi
    echo "ABORT: cannot determine stack state: $cls ($(head -n1 "$errf"))" >&2; rm -f "$errf"; return 1
  fi
  rm -f "$errf"
  case "$status" in
    REVIEW_IN_PROGRESS) echo CREATE;;
    CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE|IMPORT_COMPLETE) echo UPDATE;;
    *) echo "ABORT: stack $MONLUME_STACK is $status and cannot take a change set (see docs/DEPLOYMENT.md section 10)" >&2; return 1;;
  esac
}

# changes_digest <change set ARN>: the one definition of the approval digest, used at review and at execution.
changes_digest() {
  local changes
  changes="$(aws cloudformation describe-change-set --change-set-name "$1" --query 'Changes[].ResourceChange.[Action,LogicalResourceId,ResourceType,Replacement]' --output json)" || return 1
  [ -n "$changes" ] || return 1
  printf '%s' "$changes" | shasum -a 256 | awk '{print $1}'
}

require_identity() {
  local out account arn errf
  errf="$(mktemp)"
  if ! out="$(aws sts get-caller-identity --output text --query "[Account,Arn]" 2>"$errf")"; then
    echo "ABORT: could not establish identity: $(classify_aws_error "$(cat "$errf")"). Run: aws login --profile $AWS_PROFILE (with the isolated env), then retry." >&2
    rm -f "$errf"; exit 1
  fi
  rm -f "$errf"
  account="$(printf '%s' "$out" | awk '{print $1}')"; arn="$(printf '%s' "$out" | awk '{print $2}')"
  case "$arn" in *":root"*) echo "ABORT: root identity refused." >&2; exit 1;; esac
  if [ "$account" != "$MONLUME_EXPECTED_ACCOUNT" ]; then echo "ABORT: account $account is not the approved account." >&2; exit 1; fi
  if [ "$arn" != "$MONLUME_EXPECTED_USER_ARN" ]; then echo "ABORT: identity $arn is not the approved IAM user." >&2; exit 1; fi
  echo "identity ok: account $account, $arn, region $AWS_REGION"
}
