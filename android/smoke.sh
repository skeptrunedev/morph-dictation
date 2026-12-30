#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
app=com.skeptrune.dictation
adb shell run-as "$app" mkdir -p no_backup
./gradlew assembleDebugAndroidTest
adb install -r -t build/outputs/apk/androidTest/debug/MorphDictation-debug-androidTest.apk

sample=build/two_cities_16k.wav
curl --fail --silent --show-error --location \
    https://raw.githubusercontent.com/moonshine-ai/moonshine/v0.1.6/test-assets/two_cities_16k.wav \
    -o "$sample"
echo "14a5a09479cab470db7de4fd16c0e18a8a88c03cc6d92a09a658e857ee1f73a5  $sample" | sha256sum -c -
ffmpeg -loglevel error -i "$sample" -t 6.5 -ac 1 -ar 16000 -f s16le - |
    adb shell -T "run-as $app sh -c 'cat > no_backup/sample.pcm'"
adb shell am instrument -w "$app.test/$app.DeviceCheck" | tee build/device-check.log
grep -q 'INSTRUMENTATION_RESULT: result=PASS' build/device-check.log
