# Morph Dictation for Android

Tap the mic on FUTO Keyboard, talk, then tap **Done**. Morph Dictation puts the text at your cursor and brings your keyboard back. Tap **Cancel** to discard it.

[Moonshine Medium](https://github.com/moonshine-ai/moonshine) shows a live English preview on your phone. With a working connection and an API key, [Morph](https://docs.morphllm.com/api-reference/endpoint/realtime-transcription) receives audio as you speak and supplies the final text. If the connection drops or the reply takes too long, the phone finishes the same recording.

## Set up

1. Install the app on an ARM64 phone running Android 12 or newer.
2. Open **Morph Dictation**, allow microphone access and download English while online. The model takes about 269 MB.
3. To use the cloud, save a [Morph API key](https://www.morphllm.com/dashboard/api-keys). To keep all audio on your phone, turn on **On device only**.
4. Under **Manage keyboards**, keep your regular typing keyboard and enable **Morph Dictation**. FUTO Keyboard 0.1.30 uses Android’s first voice keyboard, so disable other voice keyboards, including the standalone **FUTO Voice Input**.
5. Open **FUTO voice settings** and turn on **Disable built-in voice input**. Tap the mic in the practice field to try it.

Opening the practice field with your typing keyboard teaches Morph its height. Repeat this after changing keyboard size or rotating the phone. The voice panel leaves space below **Cancel** and **Done** for Android’s keyboard controls.

Add names and technical terms under **Vocabulary** to help both models spell them. Tap **Done** within five minutes. At five minutes the recording finishes automatically.

For a filename such as `.env` or `README.md`, save the literal name in Vocabulary and say “dot env” or “read me dot M D”. If you dictate a saved filename by itself, the keyboard leaves off the sentence period.

## Privacy

The app stores the API key encrypted with Android Keystore and keeps recordings in memory. It sends audio and your vocabulary to Morph when cloud transcription is active. Canceling a turn discards the result. Audio already streamed to Morph cannot be recalled.

Password fields disable dictation. Fields that request no personalized learning use the phone model. The app reads one character on each side of the cursor locally for spacing. It keeps no transcript history.

## Build and check

Use JDK 17, Android SDK 36 and the included Gradle wrapper. Run these commands from this directory.

```sh
./gradlew test lint assembleDebug
adb install -r build/outputs/apk/debug/MorphDictation-debug.apk
```

For a signed release, create a private signing key once and keep it for updates.

```sh
umask 077
signing="$HOME/.config/morph-dictation"
mkdir -p "$signing"
if [ ! -e "$signing/signing.p12" ] && [ ! -e "$signing/password" ]; then
    openssl rand -hex 32 > "$signing/password"
    keytool -genkeypair -alias dictation -keystore "$signing/signing.p12" \
        -storepass:file "$signing/password" -validity 10000 -keyalg RSA \
        -keysize 3072 -dname "CN=Morph Dictation"
fi
./gradlew assembleRelease
adb install -r build/outputs/apk/release/MorphDictation-release.apk
```

Create the signing key before your first install if you want the debug and release builds to update each other.

## Test on a phone

Run `./smoke.sh` with a debug or release build installed. The script uses the same build type and signing key as the app. It downloads a public English speech sample and the offline model if missing. It tests local transcription. With a key saved and cloud enabled it also tests Morph, then cuts the app’s connection during a turn to check recovery. Each result goes through the Done button into an isolated Android text field. The test checks that the words appear once. It never opens the microphone.

To add vocabulary from a computer, keep the file outside the repository. Separate entries with commas or new lines. The first command below merges them with the phone’s saved terms before testing. Both models support the same list of up to 100 terms and 2,000 characters including separators.

```sh
./smoke.sh --add-vocabulary "$HOME/vocabulary.txt"
./smoke.sh --vocabulary-sample "$HOME/example.wav"
```

The second command tests a short clip containing words from the saved list. It reports which entries matched with exact spelling and capitalization by position, starting at zero. Each transcription must match at least one entry. Use synthetic or public audio because the clip goes into the test APK and, when enabled, to Morph. Add `--show-sample` to include the clip’s transcript in the test log when debugging a missed spelling. The vocabulary file stays out of both APKs. The import sends its contents as an encoded debugging argument, so keep secrets out of it.

For a manual check, tap the practice field, tap the FUTO mic, speak and tap **Done**. Check that the words appear once and FUTO returns. Repeat with **On device only** enabled. Test **Cancel** and Android Back separately. Neither should insert text or leave the microphone running.
