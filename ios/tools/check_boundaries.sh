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

# Networking rules
if grep -rn "x-local-identity" . --include='*.swift' | grep -v '^./Core/Networking/Debug/'; then echo "VIOLATION (x-local-identity must exist only under Core/Networking/Debug)"; fail=1; fi
for f in Core/Networking/Debug/*.swift; do [ "$(head -n1 "$f")" = "#if DEBUG" ] || { echo "VIOLATION ($f must be wrapped in #if DEBUG)"; fail=1; }; done
if grep -rn "NSAllowsArbitraryLoads" .. --include='*.plist' --include='*.yml' --include='*.swift'; then echo "VIOLATION (App Transport Security must not be disabled)"; fail=1; fi
check Core/Networking '^import (SwiftUI|UIKit|CryptoKit)' "Networking must not depend on UI or crypto frameworks"
check Domain 'LocalIdentityAuthentication|APIClient' "Domain must not know about networking"
[ $fail -eq 0 ] && echo "Boundaries OK" || exit 1
