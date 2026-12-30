#!/usr/bin/env bash
# Architecture boundary check. Domain stays pure; Data never touches UI or crypto primitives directly.
# Usage: tools/check_boundaries.sh   (exit 1 on violation)
set -u
cd "$(dirname "$0")/../MonLume"
fail=0
check() { # dir, regex, why
  local hits; hits=$(grep -rnE "$2" "$1" --include='*.swift' 2>/dev/null | grep -v '^\s*//' || true)
  if [ -n "$hits" ]; then echo "VIOLATION ($3):"; echo "$hits"; fail=1; fi
}
check Domain '^import (SwiftUI|SwiftData|CryptoKit|Security|LocalAuthentication|UIKit|Charts)' "Domain must not import UI, persistence or security frameworks"
check Domain 'URLSession' "Domain must not do networking"
check Data   '^import (SwiftUI|UIKit|Charts|LocalAuthentication)' "Data must not import UI or authentication frameworks"
check Data   '^import CryptoKit' "Data must use Core/Security abstractions, not CryptoKit"
check Core/Security '^import SwiftUI' "Security must not depend on UI"
check . 'UserDefaults|(^|[^A-Za-z])print\(' "No UserDefaults or print in app code (use os.Logger with private values)"
[ $fail -eq 0 ] && echo "Boundaries OK" || exit 1
