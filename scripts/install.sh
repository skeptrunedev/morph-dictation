#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/app-control.sh --assert-stopped
destination="$HOME/Applications/Morph Dictation.app"
mkdir -p "$HOME/Applications"
staging="$(mktemp -d "$HOME/Applications/.morph-dictation-install.XXXXXX")"
cleanup() {
  if [ -e "$staging/previous-install.bundle" ]; then
    echo "Install rollback needs attention; the previous app is preserved at $staging/previous-install.bundle" >&2
  else
    rm -rf "$staging"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
bundle="$staging/Morph Dictation.app"
./scripts/build.sh "$bundle"
./scripts/app-control.sh --assert-stopped
./scripts/place-bundle.sh "$bundle" "$destination" \
  "$PWD/dist/Morph Dictation.app" "$HOME/morph-dictation/dist/Morph Dictation.app"
codesign --verify --strict --verbose=2 "$destination"
printf 'Installed, not opened: %s\n' "$destination"
