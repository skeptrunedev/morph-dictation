#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
app=com.skeptrune.dictation
variant=release
if adb shell dumpsys package "$app" | grep 'flags=.*DEBUGGABLE' >/dev/null; then
    variant=debug
fi
mkdir -p build/speechFixture

sample=build/two_cities_16k.wav
curl --fail --silent --show-error --location \
    https://raw.githubusercontent.com/moonshine-ai/moonshine/v0.1.6/test-assets/two_cities_16k.wav \
    -o "$sample"
echo "14a5a09479cab470db7de4fd16c0e18a8a88c03cc6d92a09a658e857ee1f73a5  $sample" | sha256sum -c -
ffmpeg -loglevel error -y -i "$sample" -t 6.5 -ac 1 -ar 16000 -f s16le build/speechFixture/sample.pcm
./gradlew -PdeviceTestBuildType="$variant" assembleAndroidTest
adb install -r -t "build/outputs/apk/androidTest/$variant/MorphDictation-$variant-androidTest.apk"
adb shell am instrument -w "$app.test/$app.DeviceCheck" | tee build/device-check.log
grep -q 'INSTRUMENTATION_RESULT: result=PASS' build/device-check.log
