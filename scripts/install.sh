#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
bundle="$PWD/dist/Morph Dictation.app"
destination="$HOME/Applications/Morph Dictation.app"
if pgrep -x MorphDictation >/dev/null; then
  echo 'Quit Morph Dictation from its menu before replacing the installed app.' >&2
  exit 1
fi
if [ -e "$destination" ]; then
  existing_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist" 2>/dev/null || true)"
  if [ "$existing_id" != com.morph.dictation ]; then
    echo 'The destination contains a different app; it was not changed.' >&2
    exit 1
  fi
fi
mkdir -p "$HOME/Applications"
ditto "$bundle" "$destination"
codesign --verify --strict --verbose=2 "$destination"
printf 'Installed, not opened: %s\n' "$destination"
