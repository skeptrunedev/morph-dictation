#!/bin/bash
set -euo pipefail
"$(dirname "$0")/install.sh"
open "$HOME/Applications/Morph Dictation.app"
