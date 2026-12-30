#!/usr/bin/env bash
set -euo pipefail
args=()
sample=
while (( $# )); do
    case "$1" in
        --show-sample)
            args+=(-e showSample 1)
            shift
            continue
            ;;
        --add-vocabulary)
            encoded=$(base64 < "$2" | tr -d '\n')
            test -n "$encoded"
            args+=(-e addVocabulary "$encoded")
            ;;
        --vocabulary-sample)
            sample=$(realpath "$2")
            args+=(-e vocabularySample 1)
            ;;
        *) echo "Usage: $0 [--add-vocabulary FILE] [--vocabulary-sample AUDIO [--show-sample]]" >&2; exit 2 ;;
    esac
    shift 2
done
cd "$(dirname "$0")"
app=com.skeptrune.dictation
variant=release
if adb shell dumpsys package "$app" | grep 'flags=.*DEBUGGABLE' >/dev/null; then
    variant=debug
fi
mkdir -p build/speechFixture

if [[ -z "$sample" ]]; then
    sample=build/two_cities_16k.wav
    curl --fail --silent --show-error --location \
        https://raw.githubusercontent.com/moonshine-ai/moonshine/v0.1.6/test-assets/two_cities_16k.wav \
        -o "$sample"
    echo "14a5a09479cab470db7de4fd16c0e18a8a88c03cc6d92a09a658e857ee1f73a5  $sample" | sha256sum -c -
    duration=(-t 6.5)
else
    duration=(-af apad=pad_dur=0.5)
fi
ffmpeg -loglevel error -y -i "$sample" "${duration[@]}" -ac 1 -ar 16000 -f s16le build/speechFixture/sample.pcm
./gradlew -PdeviceTestBuildType="$variant" assembleAndroidTest
adb install -r -t "build/outputs/apk/androidTest/$variant/MorphDictation-$variant-androidTest.apk"
if [[ $(adb shell settings get secure default_input_method) == "$app/"* ]]; then
    echo "Switch back to your typing keyboard before running the device check." >&2
    exit 1
fi
adb shell am instrument -w "${args[@]}" "$app.test/$app.DeviceCheck" | tee build/device-check.log
grep -q 'INSTRUMENTATION_RESULT: result=PASS' build/device-check.log
