#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:?Usage: generate-fixture.sh /path/to/speech.wav}"
say --file-format=WAVE --data-format=LEI16@16000 -o "$output" "Testing one two three. This is a dictation test."
if ! python3 - "$output" <<'PY'
import sys, wave
with wave.open(sys.argv[1]) as audio:
    sys.exit(0 if audio.getnframes() > 0 else 1)
PY
then
  if [ -x .build/flite-2.2/bin/flite ]; then
    echo 'System speech synthesis was empty; using the existing local Flite fixture generator.' >&2
    .build/flite-2.2/bin/flite -voice slt -t "Testing one two three. This is a dictation test." -o "$output"
  else
    echo 'System speech synthesis produced no audio. Supply a speech WAV explicitly; see docs/reference.md.' >&2
    exit 1
  fi
fi
