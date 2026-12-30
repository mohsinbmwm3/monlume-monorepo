# shellcheck shell=bash
# Isolated MonLume AWS environment. Source this file; never run AWS commands without it.
# It points the CLI at ~/.aws-monlume only and never reads ~/.aws.
export MONLUME_EXPECTED_ACCOUNT="845346050401"
export MONLUME_EXPECTED_USER_ARN="arn:aws:iam::845346050401:user/monlume-developer"
export MONLUME_STACK="monlume-dev"
export MONLUME_BOOTSTRAP_STACK="monlume-dev-bootstrap"
export MONLUME_STAGE="dev"

# Refuse ambient credentials: no fallback to anything but the isolated profile.
for v in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_WEB_IDENTITY_TOKEN_FILE AWS_ROLE_ARN AWS_CONTAINER_CREDENTIALS_RELATIVE_URI AWS_CONTAINER_CREDENTIALS_FULL_URI; do
  if [ -n "${!v:-}" ]; then echo "ABORT: $v is set in this shell. Open a clean shell; MonLume uses only the isolated profile." >&2; return 1 2>/dev/null || exit 1; fi
done
export AWS_CONFIG_FILE="$HOME/.aws-monlume/config"
export AWS_SHARED_CREDENTIALS_FILE="$HOME/.aws-monlume/credentials"
# Login cache location is an ASSUMPTION: set it to the path you used with `aws login` if it differs.
export AWS_LOGIN_CACHE_DIRECTORY="${AWS_LOGIN_CACHE_DIRECTORY:-$HOME/.aws-monlume/login/cache}"
export AWS_PROFILE="monlume-dev"
export AWS_DEFAULT_REGION="us-east-1"
export AWS_REGION="us-east-1"
export AWS_EC2_METADATA_DISABLED="true"
export AWS_PAGER=""
unset AWS_DEFAULT_PROFILE
