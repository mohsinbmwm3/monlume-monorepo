#!/usr/bin/env bash
# Creates /monlume/dev/cursor-signing-key as a SecureString (default aws/ssm key) with a random 32 byte key.
# The value exists only in a shell variable and a pipe: it is never printed, logged, written to disk or put in argv.
source "$(dirname "$0")/lib.sh"
require_identity
name="/monlume/${MONLUME_STAGE}/cursor-signing-key"
if aws ssm describe-parameters --parameter-filters "Key=Name,Option=Equals,Values=$name" --query 'Parameters[0].Name' --output text | grep -q "$name"; then
  echo "exists already: $name (not overwritten; rotation is a separate, deliberate step)"; exit 0
fi
set +x
key="$(openssl rand -base64 32)"
printf '{"Name":"%s","Type":"SecureString","Value":"%s","Overwrite":false,"Description":"MonLume dev cursor signing key"}' "$name" "$key" \
  | aws ssm put-parameter --cli-input-json file:///dev/stdin --output text --query Version >/dev/null
unset key
echo "created: $name (SecureString, value not displayed)"
