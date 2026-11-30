# Build-session validation — 2026-11-30

The app was built and installed to `~/Applications/Morph Dictation.app` without opening its GUI. No Microphone, Accessibility, Input Monitoring, or login-item permission was requested. No real microphone was opened and no keys were posted to another app.

**Automated checks**

`./scripts/test.sh` runs `swift test`. All **26 tests** pass: 15 core tests and 11 macOS-adapter tests. They cover state/event transitions, hotkey modes and modifier sides, 16 kHz PCM conversion and exact 100 ms chunking, conversion continuity through a format change, final partial buffers, session JSON, pre-ack buffering, no empty commit, cancellation, commit pairing, out-of-order completion, one-retry replay, offline buffering, retry isolation during another recording, clipboard formats/restoration/races/fallback, settings round trips, history bounds/off switch, and log redaction/rotation. Hardware, event taps, permission requests, and real clipboard/key posting are replaced by file inputs or interfaces in tests.

**Real Morph API smoke tests**

Both tests used `URLSessionWebSocketTask`, `morph-transcribe`, 16 kHz PCM, `turn_detection: null`, clean style, and the production converter/chunker/client. Audio streamed at real-time pace. A warm acknowledged session preceded the simulated hotkey.

| Fixture | Audio duration | First chunk after simulated down | Release → commit | Commit → completed |
|---|---:|---:|---:|---:|
| “Testing one two three. This is a dictation test.” | 3.275 s | 107.9 ms | 1.1 ms | 158.1 ms |
| Continuous synthetic speech | 60.000 s | 111.4 ms | 0.1 ms | 475.6 ms |

The short final transcript was **“Testing one, two, three. This is a dictation test.”** The long test returned one joined final transcript containing the repeated test sentences. These are individual measurements, not a median benchmark.

The original cold-connection smoke, run before microphone implementation, also passed: 186.9 ms commit → completed and 2.2 ms release → commit. Its 644.1 ms first-chunk figure included the initial connection handshake. The normal app opens its socket at launch; the later smoke tests explicitly model that warm connection.

The short test reported 41 input tokens and 16 output tokens; the long test reported 750 input tokens and 191 output tokens. Usage was read from the server's documented final event.

A deliberately invalid credential was separately checked against the real endpoint. It stopped retries and surfaced the exact server message **“Invalid or disabled API key”**, type `authentication_error`, code `invalid_api_key`. That test did not commit audio.

macOS `say` could not generate audio in the restricted session. The exact sentence was generated with a local, development-only build of Flite 2.2; the long speech was trimmed to exactly 60 seconds with the already-installed ffmpeg. Neither tool is a runtime dependency or part of the app bundle. Synthetic WAVs were temporary and removed after verification.

**Packaging and security**

- Release executable targets macOS 13.0, built on arm64 macOS 27.0.1 using the installed Swift 6.4 Command Line Tools.
- Real `.app` bundle has the stable identifier `com.morph.dictation`, `LSUIElement`, microphone usage description, audio-input entitlement, and bundled icon.
- Ad-hoc signing was necessary because no valid signing identity was installed. `codesign --verify --strict` passes for the installed app.
- The GUI was never launched. A headless credential-bootstrap mode ran before `NSApplication` construction.
- **Keychain provisioning was refused** with OSStatus `-25308`, “User interaction is not allowed.” The headless path explicitly disables interaction, so it did not prompt. No plaintext fallback was used. Enter the key in Settings and click Save key on first launch; that explicit button permits Keychain authorization.
- Source and packaged executables were checked for long API-key literals. No credential is embedded in the repository or bundle.
- Launch at login remains unregistered.

**Source repository**

The workspace root's `.git` path was read-only in this session. The complete source is therefore delivered as a normal Git repository at:

```
/Users/skeptrune/morph-dictation/repository
```

It contains an initial local commit and the build/run/test scripts. The files at the workspace root were the build staging copy; the repository has the same source and resources. No remote was created or contacted for publication.

**Remaining manual verification**

The full 13-item checklist is in README.md. Every real-device/UI item remains for the user: first dictation and visible insertion latency, physical taps/Esc, real clipboard restoration, rapid overlapping dictations in an editor, Wi-Fi toggling, a 60-second microphone dictation, second-language speech, vocabulary accuracy, interactive Keychain storage and relaunch, full-screen/Spaces, Accessibility re-grant after ad-hoc rebuilds, and AirPods/default-device switching.

The menu's latency ends at Cmd+V dispatch. macOS does not provide a universal API that confirms arbitrary applications accepted a paste or rendered the text. The app retains Copy last transcript, optional History, and failed-paste Recovery for this limitation. Visual layout and macOS 13 runtime compatibility have been compiled for but not observed on a running GUI.
