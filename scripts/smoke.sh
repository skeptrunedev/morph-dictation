#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/swift-env.sh"
swift build --product dictation-smoke --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
if [ "$#" -gt 0 ] && [[ "$1" != --* ]]; then
  wav="$1"; shift
else
  wav="$(mktemp /tmp/morph-dictation-test.XXXXXX).wav"
  trap 'rm -f "$wav" "${wav%.wav}"' EXIT
  ./scripts/generate-fixture.sh "$wav"
fi
exec_path="$(swift build --show-bin-path --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security)/dictation-smoke"
"$exec_path" "$wav" "$@"
