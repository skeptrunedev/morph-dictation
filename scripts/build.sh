#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/swift-env.sh"
if [ "$#" -gt 1 ]; then echo 'Usage: build.sh [absolute-output-bundle-path]' >&2; exit 1; fi
bundle="${1:-$PWD/dist/Morph Dictation.app}"
case "$bundle" in /*.app) ;; *) echo 'Output must be an absolute .app path.' >&2; exit 1 ;; esac
swift build -c release --product MorphDictation --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
swift build -c release --product MorphDictationRelaunch --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
bin_dir="$(swift build -c release --show-bin-path --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security)"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$bundle/Contents/Helpers"
cp "$bin_dir/MorphDictation" "$bundle/Contents/MacOS/MorphDictation"
cp "$bin_dir/MorphDictationRelaunch" "$bundle/Contents/Helpers/MorphDictationRelaunch"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
cp Resources/AppIcon.icns "$bundle/Contents/Resources/"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")"
identity="${MORPH_SIGN_IDENTITY:--}"
codesign --force --sign "$identity" --identifier "$bundle_id.relaunch" --options runtime --timestamp=none "$bundle/Contents/Helpers/MorphDictationRelaunch"
codesign --force --sign "$identity" --identifier "$bundle_id" --options runtime --entitlements Resources/MorphDictation.entitlements --timestamp=none "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
"$bundle/Contents/MacOS/MorphDictation" --check-bundle
printf 'Built: %s\n' "$bundle"
