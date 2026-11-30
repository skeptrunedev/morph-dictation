#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/install.sh
installed="$HOME/Applications/Morph Dictation.app"
# Exercise the real bundle/default initializer without UI before the GUI check.
"$installed/Contents/MacOS/MorphDictation" --check-bundle
# Uses Launch Services and NSRunningApplication, not AppleScript/System Events.
./scripts/app-control.sh --check "$installed"
