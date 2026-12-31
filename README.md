# Morph Dictation

[Android setup](android/README.md) covers FUTO Keyboard, local English dictation with Moonshine and cloud transcription with Codex through the CLI proxy.

## macOS

Hold-to-talk dictation for macOS. Hold Right Option and talk, and your words type into whatever input has focus as you say them. Let go and the final transcript from Morph's `morph-transcribe` replaces them in place, about 200 ms later.

Codex built this app from the build spec in [Speech to Text on Morph](https://www.morphllm.com/blog/speech-to-text). The same spec builds Windows and Linux versions: copy it from the post or from the [dictation app guide](https://docs.morphllm.com/guides/dictation-app) and paste it into Claude Code, Codex or Cursor.

## Requirements

- macOS 13 or newer (developed on macOS 27)
- Xcode Command Line Tools with Swift 6.0 or newer (`xcode-select --install`)
- A Morph API key from [morphllm.com/dashboard/api-keys](https://www.morphllm.com/dashboard/api-keys)

## Install

```bash
git clone https://github.com/skeptrunedev/morph-dictation.git
cd morph-dictation
./scripts/run.sh
```

`run.sh` builds a release `.app`, signs it ad hoc, installs it to `~/Applications/Morph Dictation.app` and opens it. There is no Xcode project and no third-party dependency.

## Setup

1. Paste your Morph API key into the setup window and click **Save**. The key goes into the macOS Keychain.
2. Click **Allow microphone**, then **Open Accessibility** and switch Morph Dictation on. Accessibility lets the app see the hotkey and type into other apps.
3. When the window says **Press and hold Right Option to dictate**, click the test box and try it.

Each rebuild changes the ad-hoc signature, so macOS can ask for Accessibility again (the app resets its own stale entry and asks) and for Keychain access once.

## Using it

- Hold Right Option, talk, let go. Fn/Globe works too once System Settings → Keyboard → **Press globe key to** is set to **Do nothing**.
- Double tap for hands-free and tap again to stop. Esc cancels.
- Inputs that don't expose their text to Accessibility, like some terminals and web editors, get the final text pasted when you let go. Your clipboard comes back after 1 second.
- Settings covers the hotkey, language, clean or verbatim style, vocabulary, microphone, history and launch at login.

## Cost

| Model | Job | Price |
|---|---|---|
| `morph-transcribe-live` | types your words as you talk | $0.198 per audio hour |
| `morph-transcribe` | final text when you let go | $0.18 per audio hour |

That's about $0.38 per hour of talking, or $0.18 with **Type as I talk** off in Settings. Nothing is billed between dictations.

## Privacy

Audio stays in memory and only goes to `api.morphllm.com`. The API key lives in the Keychain. There are no analytics, crash reporters or update checks. History keeps your last 50 transcripts on disk and can be turned off in Settings.

## Development

```bash
./scripts/build.sh         # build dist/Morph Dictation.app without installing it
./scripts/smoke.sh         # real-API test of both sockets with a synthetic WAV
./scripts/launch-check.sh  # install, launch for 10 s, quit, check for crash reports
./scripts/uninstall.sh     # remove the app, its data, its Keychain item and its privacy grants
```

The smoke test reads the key from the app's Keychain item. If an ad-hoc build can't read it, pipe the key in with `--key-stdin`. Never pass it as an argument.

| Path | What's in it |
|---|---|
| `Sources/DictationCore` | realtime clients for both models, the dictation state machine, settings, the live-text swap |
| `Sources/DictationMac` | audio capture, hotkey monitors, typing and paste, permissions, Keychain |
| `Sources/MorphDictation` | the menu bar app, setup window and settings |
| `Sources/DictationSmoke` | a CLI that drives the real API from a WAV file |

[docs/reference.md](docs/reference.md) explains how all of it works, lists every error message and has the manual test checklist.

## License

[MIT](LICENSE)
