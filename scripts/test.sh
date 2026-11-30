#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/swift-env.sh"
swift test --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" "$@"
