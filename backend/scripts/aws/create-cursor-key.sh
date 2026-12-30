#!/usr/bin/env bash
# Creates /monlume/dev/cursor-signing-key (SecureString, random 32 bytes) via the Node SDK implementation.
# The key is generated and stored in memory only: not printed, not written to disk, not in argv or the environment.
source "$(dirname "$0")/lib.sh"
require_identity   # early CLI check; the Node script verifies the identity again with the credentials that perform the write
cd "$(dirname "$0")/../.."
exec node scripts/aws/create-cursor-key.mjs
