#!/bin/bash
# Keep SwiftPM/compiler caches inside the workspace; no global installation required.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
# Some CLT installations retain 2024 private manifest interfaces beside the
# current public interfaces/dylib. Use a local copy of matching public interfaces.
manifest_api="$(xcode-select -p)/usr/lib/swift/pm/ManifestAPI"
if [ -f "$manifest_api/PackageDescription.swiftmodule/arm64-apple-macos.private.swiftinterface" ] &&
   ! grep -q swiftLanguageModes "$manifest_api/PackageDescription.swiftmodule/arm64-apple-macos.private.swiftinterface" &&
   grep -q swiftLanguageModes "$manifest_api/PackageDescription.swiftmodule/arm64-apple-macos.swiftinterface"; then
  export SWIFTPM_CUSTOM_LIBS_DIR="$PWD/.build/swiftpm-libs"
  if [ ! -d "$SWIFTPM_CUSTOM_LIBS_DIR/ManifestAPI" ]; then
    mkdir -p "$SWIFTPM_CUSTOM_LIBS_DIR"
    cp -R "$manifest_api" "$SWIFTPM_CUSTOM_LIBS_DIR/ManifestAPI"
    rm -f "$SWIFTPM_CUSTOM_LIBS_DIR"/ManifestAPI/*.swiftmodule/*.private.swiftinterface
  fi
fi
