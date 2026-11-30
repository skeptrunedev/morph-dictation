#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/swift-env.sh"
helper="$PWD/.build/launch-check-helper"
if [ ! -x "$helper" ] || [ scripts/LaunchCheck.swift -nt "$helper" ] || [ Sources/DictationCore/AppIdentity.swift -nt "$helper" ]; then
  mkdir -p .build
  xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/DictationCore/AppIdentity.swift scripts/LaunchCheck.swift -o "$helper"
fi
exec "$helper" "$@"
