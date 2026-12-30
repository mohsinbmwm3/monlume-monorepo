# shellcheck shell=bash
# Identity guard. Every script calls require_identity before any other AWS operation.
# Prints only the (non-secret) account id and ARN. Never prints credentials.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=env.sh
source "$here/env.sh"

[ -f "$AWS_CONFIG_FILE" ] || { echo "ABORT: $AWS_CONFIG_FILE not found (expected the isolated MonLume config)." >&2; exit 1; }

require_identity() {
  local out account arn
  if ! out="$(aws sts get-caller-identity --output text --query '[Account,Arn]' 2>/dev/null)"; then
    echo "ABORT: not authenticated for profile $AWS_PROFILE. Run: aws login --profile $AWS_PROFILE (with the isolated env), then retry." >&2; exit 1
  fi
  account="$(printf '%s' "$out" | awk '{print $1}')"; arn="$(printf '%s' "$out" | awk '{print $2}')"
  case "$arn" in *":root"*) echo "ABORT: root identity refused." >&2; exit 1;; esac
  if [ "$account" != "$MONLUME_EXPECTED_ACCOUNT" ]; then echo "ABORT: account $account is not the approved account." >&2; exit 1; fi
  if [ "$arn" != "$MONLUME_EXPECTED_USER_ARN" ]; then echo "ABORT: identity $arn is not the approved IAM user." >&2; exit 1; fi
  echo "identity ok: account $account, $arn, region $AWS_REGION"
}
