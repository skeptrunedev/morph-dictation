# Morph Dictation

A native macOS menu bar dictation app. Hold **Right Option**, speak, and release to paste into the focused app. Double tap within 300 ms for hands-free dictation; tap again to stop. Esc cancels. An accidental press shorter than 200 ms is discarded.

Audio streams to `morph-transcribe` during capture: 16 kHz mono signed little-endian PCM, 3,200 bytes every 100 ms. The microphone stays closed while idle unless you explicitly enable **Keep microphone ready**. No audio is saved.

**Build, install, and run**

Requires macOS 13 or newer and the Command Line Tools. This package uses Swift tools 6.0 or newer in Swift 5 language mode. No full Xcode, package manager installation, or third-party app dependencies are needed. This machine has Swift 6.4 and macOS 27.0.1; running the resulting app on macOS 13 remains untested.

```bash
cd /Users/skeptrune/morph-dictation/repository
./scripts/run.sh
```

That command builds release executables, assembles and signs a real `.app`, installs it to `~/Applications/Morph Dictation.app`, and opens it. Quit all existing instances before installing; the installer refuses to replace a running app. To install **without opening**:

```bash
./scripts/install.sh
```

Installation builds in a temporary directory beside `~/Applications`, moves the signed bundle into its final location, and removes the staging directory. It also removes the identity-checked legacy build bundles at this repository's `dist/Morph Dictation.app` and `~/morph-dictation/dist/Morph Dictation.app`. `run.sh` and `launch-check.sh` use the same installer, so successful installation leaves only the installed copy among these locations. An unrelated app or symlink at a cleanup path causes an explicit refusal instead of deletion.

`./scripts/build.sh` alone still builds `dist/Morph Dictation.app` for development; do not open or grant permissions to that copy. You can supply an absolute output `.app` path. A subsequent install removes the default build output. The app has `LSUIElement = YES`, a microphone usage description, and the audio-input entitlement. It has no Dock icon. The small signed relaunch helper lives inside `Contents/Helpers`; it is not a second `.app`. App libraries are statically linked; Apple frameworks are the only runtime dependencies.

To verify the installed app's normal launch path:

```bash
./scripts/launch-check.sh
```

This builds and installs the release app, checks its bundle metadata and resources, opens the installed copy through Launch Services, observes it for 10 seconds, then requests a normal quit. It fails if the app exits early or a new Morph Dictation crash report appears in `~/Library/Logs/DiagnosticReports`, including during shutdown. Quit any existing instance first. The check does not click permission buttons, request grants, or force-kill an app. Its permission explanation window may appear. Run it from Terminal if the agent sandbox blocks Launch Services; a blocked launch is a failed check, not a pass.

For a check without opening the GUI:

```bash
"$HOME/Applications/Morph Dictation.app/Contents/MacOS/MorphDictation" --check-bundle
```

That command validates the bundle identifier, executable, relaunch helper, menu-bar flag, microphone usage description, and packaged icon, then loads settings using the production initializer in the app's own preferences domain. It opens no devices or sockets and does not access Keychain. Every build runs it automatically. `swift test` also runs the executable in temporary `.app` bundles to cover both valid packaging and explicit failures for incorrect identity, missing resources/helpers/usage descriptions, and unbundled execution.

The original launch crash came from `UserDefaults(suiteName: "com.morph.dictation")!`. Foundation explicitly rejects the current application's bundle identifier as a suite name, returning `nil` in the real app. Tests used injected suites, and the smoke executable had a different identity, so neither exercised that failure. Settings now use `UserDefaults.standard`, the correct API for the same `com.morph.dictation` preferences domain; no alternate domain or migration is used. Keychain's service identifier is shared explicitly by the app and CLI, independent of the CLI's bundle identity. Resources are packaged in `Contents/Resources`; there are no `Bundle.module` lookups or external SwiftPM resource bundles.

The scripts accommodate this machine's mixed Command Line Tools installation by copying the current public package-manifest interfaces into `.build/swiftpm-libs`, excluding stale private interfaces. No system toolchain files are modified. They also explicitly locate the bundled Swift Testing macros. The test runner's macOS 14 linkage warning concerns Apple's installed Testing framework, not the app's macOS 13 deployment target.

**First launch and permissions**

1. Open the installed app:
   ```bash
   open "$HOME/Applications/Morph Dictation.app"
   ```
2. Its explanation window appears. Click **Allow microphone**, then approve macOS's Microphone prompt.
3. Click **Open Accessibility**. In System Settings → Privacy & Security → Accessibility, enable **Morph Dictation**. If absent, use `+` and select the installed app in `~/Applications`.
4. The app polls and starts working as grants arrive. If it reports that the event tap could not start, click **Allow Input Monitoring**, enable the app there, and click **Try again**. Use **Relaunch if needed** only if macOS requires it.
5. Open the waveform menu → **Settings…**. Enter your Morph API key into the secure field and click **Save key**. Noninteractive provisioning was refused by macOS during this session, so the key has not been preloaded. If Keychain requests authorization, approve the explicit Save action. A saved key appears only as its last four characters. Click **Test connection** and expect **OK**.
6. Close Settings and the permission window. Open TextEdit, choose a blank document, and place the cursor in it. Hold **Right Option**, say “testing one two three,” and release. The pill should show listening, then transcribing, then disappear as text is pasted.
7. Open the menu to see **Last: … ms**. That figure is key release to paste-event dispatch, excluding the clipboard-restoration wait.

Permission requests are made only by buttons in the explanation window. Each permission button disables when its own grant is detected, including Accessibility and Input Monitoring. Building and tests never request Microphone, Accessibility, or Input Monitoring. Launch at login is off by default and changes only when you explicitly toggle it.

Only one GUI instance runs per user. Opening the app again reveals the running instance's Permissions window when grants are missing, or Settings when ready. A duplicate process exits before starting microphone, hotkey, or networking services. A kernel-held lock also handles simultaneous launches and is released automatically after a crash; do not delete `~/Library/Application Support/Morph Dictation/instance.lock` while the app is running.

**Relaunch if needed** first confirms any unsaved dictation, starts the bundled helper, and requests normal quit only after that helper acknowledges its process-exit monitor. The helper opens the replacement only after the old PID has actually exited, using normal Launch Services instance reuse. If shutdown is stuck, it waits rather than spawning another app. Finish quitting the old instance before manually reopening. Before installing this upgrade, quit any duplicate instances left by the previous version.

For Fn/Globe, first set System Settings → Keyboard → **Press globe key to → Do nothing**. Password fields enable Secure Input, so the menu reports **Hotkey paused: a password field is active**. Leave the password field to resume.

**Signing and rebuilds**

No valid signing identity was present during development, so the installed build is **ad-hoc signed**. Its bundle identifier is `com.morph.dictation`. After an ad-hoc rebuild, macOS can invalidate Accessibility and Keychain code-signature trust even though the path stays the same. Remove the old Accessibility entry and add the rebuilt app again. Check Input Monitoring too if the hotkey remains unavailable. If a Keychain access error appears after rebuilding, re-enter your API key in Settings and authorize its access. If that fails, manage the item’s Access Control in Keychain Access, or delete the `com.morph.dictation` / `morph-api-key` item there and save the key again.

**Stale-bundle Accessibility trap:** two bundles can have the same name and identifier but different paths and code hashes. A grant attached to `~/morph-dictation/dist/Morph Dictation.app` or `repository/dist/Morph Dictation.app` does not grant access to the installed copy. The installer now removes both known stale outputs. If Accessibility still appears allowed in System Settings while the app reports it missing, remove the old entry and explicitly add `~/Applications/Morph Dictation.app` using `+`. Remove any other development copies you created manually before granting access. Always grant the installed path after installation has finished.

For stable signing when you have an Apple Development certificate:

```bash
security find-identity -v -p codesigning
MORPH_SIGN_IDENTITY='Apple Development: Your Name (TEAMID)' ./scripts/run.sh
```

Always run the installed copy from `~/Applications/Morph Dictation.app`. Do not run the executable from `.build` for real dictation: that can associate privacy grants with the wrong process/path. This local build is not notarized for distribution to other Macs.

**Smoke test and automated tests**

```bash
./scripts/test.sh
./scripts/smoke.sh
```

The first command executes **`swift test`** with local caches and the installed Swift Testing macro path. To run it explicitly:

```bash
bash -c 'source scripts/swift-env.sh; swift test --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing"'
```

The smoke script generates this synthetic fixture and removes it after the test:

```bash
say --file-format=WAVE --data-format=LEI16@16000 -o /tmp/dictation-test.wav \
  "Testing one two three. This is a dictation test."
./scripts/smoke.sh /tmp/dictation-test.wav
```

It uses the app's actual `PCMConverter`, `PCMChunker`, and `RealtimeClient`, sends chunks at capture speed, prints the final transcript, usage, and measured timings, and fails on an empty transcript. It waits for a warm, acknowledged session before starting the simulated hotkey. The real server is not mocked. Microphone capture additionally uses the same converter and chunker through `CaptureProcessor`.

An ad-hoc CLI executable may not have access to the app's Keychain item. In that case, securely supply the key through stdin, never as an argument or file:

```bash
bash -c 'read -r -s -p "Morph API key: " morph_api_key; printf "\n" >&2; printf "%s" "$morph_api_key" | ./scripts/smoke.sh /tmp/dictation-test.wav --key-stdin; unset morph_api_key'
```

The key is not echoed or saved in shell history. Never use `set -x` with credential setup. The app supports a headless `--store-key-stdin` bootstrap and a `--check-key` check; these return before constructing `NSApplication`, opening a microphone, or creating an event tap. Headless Keychain interaction is configured to fail instead of opening an authentication prompt. Only the Settings **Save key** button permits interactive Keychain authorization.

During this restricted build session, macOS `say` returned a zero-length WAV because its speech service could not obtain a sandbox extension. The real smoke test instead used **Flite 2.2**, built locally under `.build` solely to generate the exact sentence. Flite is not bundled with the app. `scripts/generate-fixture.sh` supports that local fallback when it exists. Real microphone audio is never written to disk; synthetic test fixtures are the explicit exception.

**Architecture and state**

- `DictationCore`: one explicit dictation-state enum, hotkey gesture reducer, settings-to-protocol JSON, chunking, latency, commit ledger, ordered results, and persistent realtime client.
- `DictationMac`: AVAudioEngine/AVAudioConverter, Core Audio device selection, listen-only CGEventTap, full clipboard snapshots and serialized paste transactions, permission entry points, Keychain, UserDefaults, history, and rotating logs.
- `MorphDictation`: AppKit menu/NSPanel, SwiftUI settings and onboarding, and orchestration.
- `DictationSmoke`: real WAV-driven API exercise, sharing the production audio and networking code.

Every dictation owns a `DictationState`: Idle → Recording → Transcribing → Inserting → Idle. Short releases/Esc return Recording → Idle with `clear`; errors have explicit transitions. The coordinator can hold multiple such records while only one microphone capture is active. Tests enumerate all state/event pairs, including rejected transitions.

The transport waits for `session.created` and `session.updated`, streams while recording, and commits only after the final partial chunk. First unmatched commits are paired with server `item_id`s. Completed results are delivered in commit order even when completion events arrive out of order. Audio-buffer ownership prevents a replay from mixing with a newer recording.

The socket remains open while idle, pings every 20 seconds, and reconnects if a pong has not arrived within 10 seconds. Backoff starts at 0.5 seconds, doubles, caps at 10 seconds, and includes jitter. Network changes and wake trigger immediate reconnects. Dictations retain PCM in memory until completion or terminal failure; transmitted unfinished audio is replayed at most once. Retryable per-dictation errors wait one second and retry once. Authentication and billing errors stop retries. Recording automatically stops and commits at 59 minutes.

Normal networking uses `URLSessionWebSocketTask` at exactly the Morph realtime endpoint. Because Apple's WebSocket API hides failed upgrade response bodies, a refused upgrade is repeated as an HTTP Upgrade diagnostic against **the same realtime endpoint** to recover Morph's exact JSON error. It sends no audio, does not bill a dictation, follows no redirects, and contacts no other service. There are no analytics, crash reporters, telemetry, or update checks.

**Storage and privacy**

| Data | Location / behavior |
|---|---|
| API key | macOS Keychain generic password; service `com.morph.dictation`, account `morph-api-key`; never a settings field or log value |
| Settings | `UserDefaults.standard` in the app domain `com.morph.dictation`, key `settings.v1`; normally `~/Library/Preferences/com.morph.dictation.plist` |
| History | `~/Library/Application Support/Morph Dictation/history.json`, at most 50 transcripts with timestamps, owner-only permissions |
| File logs | `~/Library/Logs/Morph Dictation/dictation.log`, rotated at 5 MiB to `dictation.1.log` |
| Unified logs | subsystem `com.morph.dictation`, category `dictation` |
| Audio | Memory only; freed after completion, cancellation, or terminal failure |
| Last transcript / failed paste recovery | Memory only until quit; available from the menu/settings even when History is off |

Disabling History clears its saved file. **Clear history** removes saved entries. The separate debug transcript switch is off by default; enabling it allows text into logs. Turning it off stops future transcript logging; previously written logs remain until rotated or manually deleted. Logs otherwise contain timings, event names, IDs, usage, and error codes. Credential-like values are redacted.

Clipboard insertion snapshots every item and advertised type, writes the trimmed transcript plus an optional space, posts Cmd+V, waits 250 ms, and restores the old clipboard only if no one changed it. Paste transactions are serialized to prevent overlapping restoration races. If posting fails, the transcript stays on the clipboard, a notification pill and menu message appear, and a recovery entry is retained. If clipboard writing itself fails, use **Recover a transcript…** to select/copy its text manually. A **Copy last transcript** command remains available as an additional recovery path.

macOS offers no universal acknowledgement that another app accepted Cmd+V. The measured insertion timestamp is event dispatch, not independently observed pixels. An app can silently reject a posted paste; use Copy last transcript or History in that case. Full-screen, multiple Spaces, real devices, and actual visible latency require the manual acceptance checks below.

**Troubleshooting**

The menu retains the latest message until the next recording. Error/notice pills disappear after three seconds; later dictations remain usable. External server and OS messages can vary, so the table covers their error families as well as every app-defined error code.

| Message / code | What to do |
|---|---|
| `invalid_app_bundle` / Invalid app bundle | Run `scripts/install.sh` to restore the required identity, metadata, executable, and icon. Run the installed `.app`, not the bare SwiftPM executable. `--check-bundle` prints the exact failed requirement and exits 78. |
| `invalid_endpoint` | The built-in realtime URL or its diagnostic form is invalid. Rebuild from the source; this is an implementation error, not a credential problem. |
| Relaunch failed / `relaunch_failed` | If the helper cannot start or register its exit monitor, the app stays open. Quit through the menu and open the installed copy manually. A failure to reopen after exit is logged under subsystem `com.morph.dictation`, category `relaunch`; check the installed bundle with `--check-bundle`. |
| Could not acquire the single-instance lock | Check permissions on `~/Library/Application Support/Morph Dictation`. Do not remove the lock while another instance runs; the OS releases it automatically on exit. |
| Add/enter your Morph API key; `missing_api_key` | Save a key from https://www.morphllm.com/dashboard/api-keys in Settings, then Test connection. |
| `authentication_error`, `invalid_api_key`, HTTP 401 | Replace the invalid/disabled key. Retries stop until a key is saved. |
| `quota_exceeded_error`, HTTP 402 | Check billing at https://www.morphllm.com/dashboard, then save/test your valid key to reconnect. |
| `rate_limit_error`, HTTP 429 | Wait for backoff. A failed dictation gets one retry; avoid many simultaneous clients. |
| Disconnected, waiting for connection, send/keepalive/configuration timeout | Restore network access to `api.morphllm.com:443`; audio waits in memory. Reconnect from the menu. Keep the app open. |
| `retry_exhausted` | A second connection loss exhausted that dictation's replay. No final text exists to recover; repeat the dictation after restoring a stable connection. |
| `server_error` | The dictation retries once after one second. If it fails again, the exact message is shown; try again later. |
| `invalid_server_event`, unknown server error | Check network/proxy interference, retry, and inspect metadata logs. Other pending dictations remain independent. |
| Error with a `param`, including `session.audio.input.transcription.keyterms` | Correct the named setting; save and test again. The app displays Morph's message and field. |
| `input_audio_buffer_commit_empty` | Unexpected: the client never intentionally commits an empty buffer. Retry and preserve event/timing logs for diagnosis. |
| `audio_too_long` / stopped at 59 minutes | Start a new dictation. The app stops at 59 minutes to stay below the server's 60-minute limit. |
| No speech / `empty_transcript` | Nothing was inserted. Speak closer to the selected microphone; check its input level. For the smoke test, verify the WAV contains speech. |
| `invalid_language` | Select Auto-detect or a supported language from the Settings list. |
| `too_many_keyterms` / `keyterms_too_long` | Use at most 100 terms and fewer than 2,000 combined characters. Angle brackets/control characters are removed. |
| Permissions required / `microphone_permission_required` | Open Permissions and grant Microphone and Accessibility to the installed app. |
| Hotkey could not start | Check Accessibility, then allow Input Monitoring if offered. Try again; relaunch only if required by macOS. |
| Hotkey paused: a password field is active | Leave the password field. Secure Input suppresses event taps; an active capture is canceled to avoid getting stuck. |
| Dictation paused | Choose Resume dictation. |
| `microphone_unavailable`, `audio_device_unavailable`, `audio_format_unavailable` | Connect a microphone and select System Default. Check macOS Sound → Input. |
| `audio_device_selection_failed` | Select System Default, reconnect the device, and retry. A missing selected device falls back to the current default. |
| `microphone_capture_failed`, `audio_conversion_failed`, `audio_allocation_failed` | Retry with the built-in microphone. Close apps monopolizing the device; reconnect hardware if needed. The underlying OS error is shown. |
| `slow_microphone_start` | Bluetooth startup exceeded 150 ms. Optionally enable Keep microphone ready; this leaves the orange indicator on. |
| Copied. Press Cmd+V to paste. | Paste manually in the intended field. Check Accessibility if this recurs. History/recovery retain the transcript. |
| `clipboard_snapshot_failed`, `clipboard_changed_during_snapshot` | A clipboard owner supplied unavailable data or changed it during the snapshot. The transcript is copied for manual pasting; the app does not guess a partial restoration. |
| `clipboard_restore_failed` | Text may already be pasted. The app tries to leave the transcript on the clipboard and retains a recovery entry. A clipboard manager may be interfering. |
| `clipboard_write_failed` / clipboard unavailable | Use Recover a transcript in Settings, select the text, and copy it manually. Check clipboard-management utilities. |
| `keychain_error` | Unlock your login Keychain. After ad-hoc rebuilds, update the item's Access Control in Keychain Access or re-enter the key. Background/headless Keychain prompts are suppressed, so an OS status code is displayed instead. The explicit Save key button permits interaction. |
| `settings_read_failed` | Defaults are active. Open Settings and Save settings to replace the damaged value. |
| `history_read_failed` | Use Clear history to remove the malformed history file. |
| `history_write_failed`, `history_clear_failed` | Check disk space and permissions on the Application Support directory. The message includes the OS reason. |
| Debug log could not be written | Check disk space and permissions on the Logs directory. Unified logging remains available. |
| `login_item_failed` | Run the installed `.app`, then check System Settings → General → Login Items. Enable it only if wanted. |
| Test connection timed out/closed/failed | Check the key, network, and proxy/firewall. The test uses a fresh socket and has a 15-second deadline. |
| `usage`, `invalid_key_input`, `wav_read_failed`, `empty_wav`, `missing_transcript`, smoke timeout | Use a real speech WAV and the documented CLI syntax. Do not pass the key in argv. Inspect `afinfo` output; a zero-second WAV is a synthesis failure, not an API failure. |
| Destination contains a different app | The installer refused to overwrite an unrelated bundle. Choose another destination manually. |
| Quit Morph Dictation before replacing it | Quit through the menu, then rerun the build/install command. |
| A different or invalid app was not changed / refusing a symlinked bundle | Inspect the path printed by the installer. It will not overwrite or delete unrelated bundles or symlinks, including at legacy cleanup paths. |
| Install rollback needs attention | The installer prints the preserved previous-app path. Restore it manually before retrying; it is retained rather than deleted if rollback fails. |

**Acceptance checklist**

Automated verification is separate from a real-device pass. The original build session did not open the GUI. The subsequent launch-crash fix adds a check of the installed app's normal startup; see `VALIDATION.md` for its result. The launch check does not grant permissions or exercise real dictation, so the hardware and insertion checks below remain manual.

| # | Check | Automated evidence | Still to do on this Mac |
|---|---|---|---|
| 1 | Hold, speak, release; visible within about 0.5 s | Real API speech-file smoke and stage timings; resampler/chunker tests | First TextEdit dictation and visible latency |
| 2 | Quick tap inserts nothing, no error | Gesture boundary/cancellation and clear/no-empty-commit tests | Physical Right Option tap |
| 3 | Esc cancels | Gesture/state/clear tests | Esc during real capture |
| 4 | Previous clipboard returns | All-item/type restoration and clipboard-change race tests | Copy a word, dictate, then manually paste |
| 5 | Two quick dictations appear in order | Real client with synthetic out-of-order completions and serialized paste tests | Two physical dictations in one editor |
| 6 | Wi-Fi off → record → Wi-Fi on | Offline buffering, replay, and retry-limit tests | Actual Wi-Fi toggle and reconnect |
| 7 | 60 seconds produces one transcript | Real 60-second speech-file smoke returned one joined transcript; 59-minute stop implemented | Continuous real microphone speech for 60 s |
| 8 | Auto-detect another language | Auto omits `language`; supported-code serialization tested | Dictate a second language |
| 9 | Vocabulary spelling | Keyterm sanitation, count, length, and session JSON tested | Try a made-up spoken name and inspect output |
| 10 | Relaunch retains key/settings | Settings/history round trips; Keychain implementation compiled, but unattended provisioning was denied | Save the key interactively, then quit/relaunch and confirm settings and masked key |
| 11 | Full-screen and another Space | Nonactivating panel and all-Spaces/full-screen flags implemented | Both real window configurations |
| 12 | Accessibility survives rebuild or re-grant documented | Stable identifier/path and verified code signature; ad-hoc re-grant procedure above | Rebuild/re-grant manually; stable certificate optional |
| 13 | Connect AirPods/new default microphone | Device-change capture test preserves PCM; Core Audio observers implemented | Connect actual hardware and verify next dictation |

See `VALIDATION.md` for the measured build-session results and any remaining limitations.
