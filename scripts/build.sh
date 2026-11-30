#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/swift-env.sh"
swift build -c release --product MorphDictation --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
bin_dir="$(swift build -c release --show-bin-path --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security)"
bundle="$PWD/dist/Morph Dictation.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$bin_dir/MorphDictation" "$bundle/Contents/MacOS/MorphDictation"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
cp Resources/AppIcon.icns "$bundle/Contents/Resources/"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")"
identity="${MORPH_SIGN_IDENTITY:--}"
codesign --force --sign "$identity" --identifier "$bundle_id" --options runtime --entitlements Resources/MorphDictation.entitlements --timestamp=none "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
"$bundle/Contents/MacOS/MorphDictation" --check-bundle
printf 'Built: %s\n' "$bundle"
