#!/bin/bash
# Explicitly destructive: this removes the app and all its local user data.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "$#" -ne 0 ]; then echo 'Usage: uninstall.sh' >&2; exit 1; fi
bundle="$HOME/Applications/Morph Dictation.app"
if [ -L "$bundle" ]; then echo "Refusing a symlinked app: $bundle" >&2; exit 1; fi
if [ -e "$bundle" ]; then
  identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist" 2>/dev/null || true)"
  if [ "$identifier" != com.morph.dictation ]; then
    echo "A different or invalid app was not changed: $bundle" >&2; exit 1
  fi
fi

# Normal quit only. Abort before deleting anything if it does not finish.
./scripts/app-control.sh --quit
result=0
cleanup_step() {
  if ! "$@"; then
    echo "Uninstall step failed: $1. See the error above; rerun after fixing it." >&2
    result=1
  fi
}
cleanup_step rm -rf "$bundle"
preferences="$HOME/Library/Preferences/com.morph.dictation.plist"
if /usr/bin/defaults read com.morph.dictation >/dev/null 2>&1; then
  cleanup_step /usr/bin/defaults delete com.morph.dictation
elif [ -e "$preferences" ]; then
  echo 'Could not read the Morph Dictation preferences domain; preferences were not removed.' >&2
  result=1
fi
cleanup_step rm -rf "$HOME/Library/Application Support/Morph Dictation" "$HOME/Library/Logs/Morph Dictation"
if /usr/bin/security delete-generic-password -s com.morph.dictation -a morph-api-key; then
  :
else
  keychain_status=$?
  # errSecItemNotFound is -25300 (44 as an exit status): already uninstalled.
  if [ "$keychain_status" -ne 44 ]; then
    echo "Could not remove the API key (exit $keychain_status)." >&2
    result=1
  fi
fi
cleanup_step /usr/bin/tccutil reset All com.morph.dictation
if [ "$result" -eq 0 ]; then
  echo 'Morph Dictation uninstalled. Settings, history, file logs, API key, and privacy grants removed.'
else
  echo 'Uninstall was incomplete. Review the errors above.' >&2
fi
exit "$result"
