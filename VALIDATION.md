# Build-session validation — 2026-11-30

**Permission, instance, and installation fixes**

The latest update was tested without installing, opening, or quitting the user's running app. `./scripts/test.sh` passes **38 tests**: 15 core, 15 macOS-adapter/lifecycle, and 8 bundle/installation tests. Shell syntax checks pass for the changed build/install/check scripts.

- Accessibility and Input Monitoring buttons now disable on their own grants, matching Microphone. Permission request methods also refresh and return immediately for an existing grant.
- New GUI processes acquire a per-user kernel file lock before starting services. Duplicate processes request the owner's primary window and exit; normal Launch Services reopen events show that window as well. Separate test subprocesses verify contention, simultaneous acquisition, normal release, and release after abnormal termination, using only temporary lock files.
- Relaunch uses a separately signed helper within the app bundle. The parent requests quit only after the helper acknowledges a registered process-exit monitor; the helper waits for the old PID's exit before opening the app. A test observes an isolated child process and verifies that the monitor cannot complete while it is alive, including the already-exited case. The live GUI relaunch/window behavior remains for manual verification.
- Installation builds in temporary staging, moves the bundle into place, removes the staging directory and both known stale `dist` bundles, and refuses unrelated identities or symlinks. Fixture tests exercise the actual placement script in temporary directories; they verify source removal, old-copy cleanup, and refusal before modifying an unrelated bundle. Missing-helper packaging is now covered by the headless bundle tests.
- No install or GUI launch-check was run for this update, as requested. The installed app and its processes were left untouched. Once ready, quit all old instances and run `./scripts/launch-check.sh` to install and check the new version. Then verify button states, opening an already-running app, and **Relaunch if needed** interactively.

The sections below retain the earlier build and launch-crash investigation results; they describe earlier revisions.

The original build installed `~/Applications/Morph Dictation.app` without opening its GUI. The subsequent launch-crash fix rebuilt and reinstalled that app and attempted the normal GUI launch check described below. No Microphone, Accessibility, Input Monitoring, or login-item permission was requested. No real microphone was opened and no keys were posted to another app.

**Launch-crash fix and installed-app check**

The reported `MorphDictation-2026-11-30-125311.ips` failure was the force unwrap in the default argument of `SettingsStore.init(defaults:)`. It constructed `UserDefaults(suiteName: "com.morph.dictation")`, but Foundation explicitly forbids passing the current application's bundle identifier as the suite name. That returns nil in the actual app; injected test suites and the CLI's different identity missed it. The fix uses `UserDefaults.standard` for the same app preferences domain, with no fallback or migration.

The startup audit centralized the stable app/Keychain identity, removed forced stream-continuation/URL unwraps and unchecked Application Support indexing, and validated bundle metadata/resources before constructing app services. The icon is required during packaging. No `Bundle.module` lookups, separate SwiftPM resource bundles, or app-owned `fatalError` calls remain. Relaunch uses the validated app path and reports Launch Services errors. Event-tap startup preflights existing grants so the check cannot implicitly request Input Monitoring.

- `./scripts/test.sh`: **31 tests pass** (15 core, 11 macOS adapters, 5 new bundle subprocess tests).
- Release build, `codesign --verify --strict`, Info.plist validation, and the installed executable's `--check-bundle`: **pass**. The latter executes the production settings initializer inside the actual app domain and resolves the packaged icon.
- `./scripts/launch-check.sh`: **attempted, GUI verification blocked**. Build, install, and installed-bundle checks succeeded. Launch Services refused to open the app from this sandbox with `NSCocoaErrorDomain 259` ("could not be launched because it is corrupt"), underlying `NSOSStatusErrorDomain -10827` (`kLSNoExecutableErr`). The executable exists, has execute permission, runs its headless check, and has a valid signature. System log diagnosis is also denied with `log: Cannot run while sandboxed`. The ten-second GUI survival/quit check therefore remains **unverified**, not passed.
- No new Morph Dictation crash report appeared. The only reports present were the user's original 12:53:02 and 12:53:11 crashes. `NSRunningApplication` confirms no Morph Dictation instance is running after the attempt.
- The fixed release remains installed at `~/Applications/Morph Dictation.app`, ad-hoc signed as before.

Run the GUI check from an ordinary Terminal session:

```bash
cd /Users/skeptrune/morph-dictation/repository
./scripts/launch-check.sh
```

It installs, opens the installed app without test flags, checks process survival and crash reports for 10 seconds, requests a normal quit, and checks for delayed reports. It refuses to replace or quit an existing instance. Leave the explanation window alone; permission buttons are not needed for this check. Success ends with `PASS: installed app launched, survived, and quit; no new crash reports.` If Launch Services still refuses outside the sandbox, preserve the printed domains/codes for further diagnosis.

**Automated checks**

`./scripts/test.sh` runs `swift test`. All **31 tests** pass. The original 26 cover state/event transitions, hotkey modes and modifier sides, 16 kHz PCM conversion and exact 100 ms chunking, conversion continuity through a format change, final partial buffers, session JSON, pre-ack buffering, no empty commit, cancellation, commit pairing, out-of-order completion, one-retry replay, offline buffering, retry isolation during another recording, clipboard formats/restoration/races/fallback, settings round trips, history bounds/off switch, and log redaction/rotation. The five added tests execute the production GUI executable headlessly in temporary app bundles: valid default settings initialization, wrong bundle identifier, missing icon, missing microphone description, and unbundled execution. Hardware, event taps, permission requests, and real clipboard/key posting are replaced by file inputs or interfaces in tests.

**Real Morph API smoke tests**

These results are from the original build session; the real API smoke was not repeated for the launch-crash fix. Both tests used `URLSessionWebSocketTask`, `morph-transcribe`, 16 kHz PCM, `turn_detection: null`, clean style, and the production converter/chunker/client. Audio streamed at real-time pace. A warm acknowledged session preceded the simulated hotkey.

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
- The original build did not attempt a GUI launch; the later attempt was refused by Launch Services as detailed above. A headless credential-bootstrap mode ran during the original build before `NSApplication` construction.
- **Keychain provisioning was refused** with OSStatus `-25308`, “User interaction is not allowed.” The headless path explicitly disables interaction, so it did not prompt. No plaintext fallback was used. Enter the key in Settings and click Save key on first launch; that explicit button permits Keychain authorization.
- Source and packaged executables were checked for long API-key literals. No credential is embedded in the repository or bundle.
- Launch at login remains unregistered.

**Source repository**

The workspace root's `.git` path was read-only in this session. The complete source is therefore delivered as a normal Git repository at:

```
/Users/skeptrune/morph-dictation/repository
```

It contains the source commits and build/run/test/launch-check scripts. The files at the workspace root were the original build staging copy; subsequent fixes are in this repository only. No remote was created or contacted for publication.

**Remaining manual verification**

The full 13-item checklist is in README.md. Every real-device/UI item remains for the user: first dictation and visible insertion latency, physical taps/Esc, real clipboard restoration, rapid overlapping dictations in an editor, Wi-Fi toggling, a 60-second microphone dictation, second-language speech, vocabulary accuracy, interactive Keychain storage and relaunch, full-screen/Spaces, Accessibility re-grant after ad-hoc rebuilds, and AirPods/default-device switching.

The menu's latency ends at Cmd+V dispatch. macOS does not provide a universal API that confirms arbitrary applications accepted a paste or rendered the text. The app retains Copy last transcript, optional History, and failed-paste Recovery for this limitation. Visual layout and macOS 13 runtime compatibility have been compiled for but not observed on a running GUI.
