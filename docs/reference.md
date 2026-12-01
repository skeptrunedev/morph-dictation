# Morph Dictation reference

How the app works, in full: build and signing details, the realtime protocol, live typing, storage, every error message, and the manual acceptance checklist. Start with the [README](../README.md).

A native macOS menu bar dictation app. Hold **Right Option**, speak, and see words typed into the focused input. Release to replace the provisional words with the final transcript. Double tap within 300 ms for hands-free dictation; tap again to stop. Esc cancels. An accidental press shorter than 200 ms is discarded.

Audio streams to `morph-transcribe` during capture: 16 kHz mono signed little-endian PCM, 3,200 bytes every 100 ms. The microphone input is stopped, uninitialized, and released after each dictation. **Keep microphone ready** is an explicit opt-in exception: it reopens the input while idle and keeps AirPods in headset mode, reducing playback quality. No audio is saved, and voice processing is never enabled. **Type as I talk** is on by default: a separate `morph-transcribe-live` session types provisional words while you speak, then `morph-transcribe` supplies the final replacement. Turning it off uses the original end-of-dictation paste.

**Build, install, and run**

Requires macOS 13 or newer and the Command Line Tools. This package uses Swift tools 6.0 or newer in Swift 5 language mode. No full Xcode, package manager installation, or third-party app dependencies are needed. It was developed on macOS 27 with Swift 6.4; macOS 13 is untested.

```bash
cd morph-dictation
./scripts/run.sh
```

That command builds release executables, assembles and signs a real `.app`, installs it to `~/Applications/Morph Dictation.app`, and opens it. Quit all existing instances before installing; the installer refuses to replace a running app. To install **without opening**:

```bash
./scripts/install.sh
```

Installation builds in a temporary directory beside `~/Applications`, moves the signed bundle into its final location, and removes the staging directory. It also removes the identity-checked development bundle at this checkout's `dist/Morph Dictation.app`. `run.sh` and `launch-check.sh` use the same installer, so successful installation leaves only the installed copy among these locations. An unrelated app or symlink at a cleanup path causes an explicit refusal instead of deletion.

`./scripts/build.sh` alone still builds `dist/Morph Dictation.app` for development; do not open or grant permissions to that copy. You can supply an absolute output `.app` path. A subsequent install removes the default build output. The app has `LSUIElement = YES`, a microphone usage description, and the audio-input entitlement. It has no Dock icon. App libraries are statically linked; Apple frameworks are the only runtime dependencies.

To verify the installed app's normal launch path:

```bash
./scripts/launch-check.sh
```

This builds and installs the release app, checks its bundle metadata and resources, opens the installed copy through Launch Services, observes it for 10 seconds, then requests a normal quit. It fails if the app exits early or a new Morph Dictation crash report appears in `~/Library/Logs/DiagnosticReports`, including during shutdown. Quit any existing instance first. The check does not click permission buttons, grant access, or force-kill an app. Its setup window may appear. If this build differs from the last recorded GUI launch and Accessibility is untrusted, startup resets this app’s Accessibility entry and requests access again; the check never grants it. Run it from Terminal if the agent sandbox blocks Launch Services; a blocked launch is a failed check, not a pass.

For a check without opening the GUI:

```bash
"$HOME/Applications/Morph Dictation.app/Contents/MacOS/MorphDictation" --check-bundle
```

That command validates the bundle identifier, signed code directory hash, executable, menu-bar flag, microphone usage description, and packaged icon, then loads settings using the production initializer in the app's own preferences domain. It opens no devices or sockets and does not access Keychain. The bundle build script runs it automatically.

The original launch crash came from `UserDefaults(suiteName: "com.morph.dictation")!`. Foundation explicitly rejects the current application's bundle identifier as a suite name, returning `nil` in the real app. The smoke executable had a different identity and did not exercise that failure. Settings now use `UserDefaults.standard`, the correct API for the same `com.morph.dictation` preferences domain; no alternate domain or migration is used. Keychain's service identifier is shared explicitly by the app and CLI, independent of the CLI's bundle identity. Resources are packaged in `Contents/Resources`; there are no `Bundle.module` lookups or external SwiftPM resource bundles.

The scripts accommodate mixed Command Line Tools installations by copying the current public package-manifest interfaces into `.build/swiftpm-libs`, excluding stale private interfaces. No system toolchain files are modified.

**Setup and first dictation**

1. Open `~/Applications/Morph Dictation.app`. **Open Morph Dictation** in the waveform menu always opens the same setup window. Setup opens automatically on every launch until the first successful nonempty insertion; success is remembered in UserDefaults, separately from History.
2. At the top, paste your Morph API key into the secure field and click **Save**. The key goes to Keychain; only its last four characters are shown after saving. Save opens the production `morph-transcribe` socket and tests its session configuration. This key test does not open a live typing session. **OK — live connection verified** appears only after `session.updated`. **Test connection** repeats this check while idle.
3. Click **Allow microphone** to request microphone access. Click **Open Accessibility** to request Accessibility and open its settings. Each row shows its current state and disables its button when granted. The app polls `AXIsProcessTrusted()` every 0.5 seconds and starts the hotkey as soon as access is granted.
4. Accessibility covers the global hotkey monitor, live typing, and paste posting. A matching local monitor handles the setup window and Settings. No Input Monitoring permission is requested. If the monitors cannot start, choose **Try again** after checking Accessibility.
5. When the key, required permissions, hotkey, and connection are ready, the large instruction reads **Press and hold Right Option to dictate**, or names your configured hotkey. It also shows **Double tap for hands-free** when enabled. Hands-free-only mode instead instructs you to double tap. Until ready, the headline identifies the missing step or exact error.
6. Click in the multiline **Try a dictation** box. Hold your hotkey, say “testing one two three,” and release. Words appear directly at the caret as you talk; after release, the status shows **Transcribing → Inserted in … ms**, or the exact dictation error. There is no separate Listening/preview line. The box is a normal native editor: it receives the same tagged Unicode keyboard events and final correction as other supported inputs, or the existing final-paste fallback. Its contents stay in memory. Closing and reopening the window preserves them for that process; quitting clears them.
7. The connection line shows **Connected**, **Reconnecting**, or the exact connection error. The menu combines **Hold Right Option to dictate** (or the missing step/current activity) with **Last: … ms** on one line. This latency ends at the confirmed final live replacement, or at paste-event dispatch for fallback insertion; it excludes the clipboard-restoration wait.

The setup window activates normally so its editor can receive keyboard events or a fallback paste. The recording overlay remains a nonactivating, click-through panel that can never become key or main. Status changes do not move focus or write directly into the editor.

Loading or saving the key runs on a dedicated background queue. Setup shows **Waiting for Keychain access…** until macOS finishes the request; key controls disable during that wait. After an ad-hoc rebuild, macOS may ask whether this build can read the saved item. Approve or deny that prompt; the app's menu, setup window, and Quit remain responsive while it is pending. Quit does not wait for Keychain, and a late authorization result cannot restart a quitting app.

The Microphone button calls `AVCaptureDevice.requestAccess(for: .audio)`. The Accessibility button calls `AXIsProcessTrustedWithOptions` with the prompt option and opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`. Both buttons disable once granted. Launch at login is off by default and changes only when explicitly toggled.

Only one GUI instance runs per user. Opening the app again reveals its setup window; a duplicate process exits before starting capture, hotkey, or networking services. A kernel-held lock handles simultaneous launches and is released automatically on exit or crash. Do not delete `~/Library/Application Support/Morph Dictation/instance.lock` while the app runs.

Only Right Option and Fn/Globe are offered; Caps Lock is not supported. Right Option is key code 61; Left Option (58) is ignored. The monitor reads the Option flag on each Right Option flags-change event, ignores auto-repeat, and never consumes or modifies an event. For Fn/Globe, first set System Settings → Keyboard → **Press globe key to → Do nothing**. Password fields enable Secure Input, so setup and the menu ask you to **Click in the dictation box or leave the password field**. Leave the password field to resume.

**Signing and rebuilds**

No valid signing identity was present during development, so the installed build is **ad-hoc signed**. Its bundle identifier is `com.morph.dictation`. After an ad-hoc rebuild, macOS can invalidate Accessibility and Keychain code-signature trust even though the path stays the same. Each GUI launch saves the signed executable’s code directory hash in `accessibility.lastLaunchBuildIdentifier`. If it differs from the previous launch and `AXIsProcessTrusted()` is false, the app runs `/usr/bin/tccutil reset Accessibility com.morph.dictation`, requests access again, and opens Accessibility settings. This resets only this app’s Accessibility grant; you still approve access yourself. A reset or signature-reading failure is shown explicitly. The first launch of a version with this feature establishes the baseline because older versions never saved a build identifier; if that first launch already has stale access, remove the old entry and add the installed app manually. Headless bundle/key checks never reset or request Accessibility. The bundle check does not access Keychain; headless key checks request noninteractive access, subject to the Keychain limitation below. If a Keychain access error appears after rebuilding, re-enter your API key in Settings and authorize its access. If that fails, manage the item’s Access Control in Keychain Access, or delete the `com.morph.dictation` / `morph-api-key` item there and save the key again.

**Stale-bundle Accessibility trap:** two bundles can have the same name and identifier but different paths and code hashes. A grant attached to this checkout's `dist/Morph Dictation.app` does not grant access to the installed copy. The installer removes that stale output. If Accessibility still appears allowed in System Settings while the app reports it missing, remove the old entry and explicitly add `~/Applications/Morph Dictation.app` using `+`. Remove any other development copies you created manually before granting access. Always grant the installed path after installation has finished.

For stable signing when you have an Apple Development certificate:

```bash
security find-identity -v -p codesigning
MORPH_SIGN_IDENTITY='Apple Development: Your Name (TEAMID)' ./scripts/run.sh
```

Always run the installed copy from `~/Applications/Morph Dictation.app`. Do not run the executable from `.build` for real dictation: that can associate privacy grants with the wrong process/path. This local build is not notarized for distribution to other Macs.

**Real-API smoke test**

```bash
./scripts/smoke.sh
```

The smoke script generates this synthetic fixture and removes it after the test:

```bash
say --file-format=WAVE --data-format=LEI16@16000 -o /tmp/dictation-test.wav \
  "Testing one two three. This is a dictation test."
./scripts/smoke.sh /tmp/dictation-test.wav
```

It uses the app's actual `PCMConverter`, `PCMChunker`, `RealtimeClient`, and `LivePreviewSession`. The final dictation session is warmed first; the preview socket opens at simulated key-down, exactly as in the app. Both receive the same PCM chunks at capture speed, including audio buffered before the preview is ready. The CLI prints accumulated live text as deltas arrive, first-delta reception latency, session shutdown/usage, then the final dictation transcript, the Character counts it would keep/delete/type (with trailing space on), and commit → completed latency. It uses the same `LiveTextSwap` calculation as the app and freezes the live string as soon as the final result arrives; later live deltas do not affect the simulated swap. The CLI never posts keyboard events or accesses the clipboard. Final-client timings never include waiting for preview shutdown; the CLI waits only to keep its printed output in that order. Preview refusal/failure is reported without failing an otherwise successful final dictation. An empty final transcript fails the smoke test. The real server is not mocked. Microphone capture uses the same converter and chunker through `CaptureProcessor`.

Run `./scripts/smoke.sh --no-type-as-i-talk`, or append that option after a WAV path, to skip the live model entirely. `--no-live-preview` remains an alias. The default smoke test exercises both sockets and incurs both audio charges.

An ad-hoc CLI executable may not have access to the app's Keychain item. In that case, securely supply the key through stdin, never as an argument or file:

```bash
bash -c 'read -r -s -p "Morph API key: " morph_api_key; printf "\n" >&2; printf "%s" "$morph_api_key" | ./scripts/smoke.sh /tmp/dictation-test.wav --key-stdin; unset morph_api_key'
```

The key is not echoed or saved in shell history. Never use `set -x` with credential setup. The app supports a headless `--store-key-stdin` bootstrap and a `--check-key` check; these run without constructing `NSApplication`, opening a microphone, or registering hotkey monitors. All Keychain reads and writes run on a dedicated background queue. Headless commands request noninteractive access through `LAContext`, but legacy Keychain code-signature access prompts can still block the Security call after an ad-hoc rebuild. Use the stdin smoke option to avoid reading that item. GUI launch, Save, and Test connection permit Keychain authorization and display its pending state without blocking the UI.

During the original restricted build session, macOS `say` returned a zero-length WAV because its speech service could not obtain a sandbox extension. The real smoke test instead used **Flite 2.2**, built locally under `.build` solely to generate the exact sentence. Flite is not bundled with the app. `scripts/generate-fixture.sh` supports that local fallback when it exists. Real microphone audio is never written to disk; synthetic test fixtures are the explicit exception.

**Typing as I talk and billing**

Settings → Speech → **Type as I talk** defaults to on. The existing `livePreview` preference is retained internally so saved on/off choices survive this rename. Off skips the live model and pastes the final transcript at the end. Turning it off during a dictation stops additional live words but retains ownership of already typed words for final correction; turning it on applies to the next dictation.

At hotkey-down, a disposable socket connects to `wss://api.morphllm.com/v1/realtime?intent=transcription&model=morph-transcribe-live`. After `session.created`, it configures 16 kHz PCM, `turn_detection: null`, and `chunk_ms: 320`, then waits for `session.updated` before appending. It uses the dictation's language only for `ar bg cs da de en es et fi fr hi hr hu it ja ko nl pl pt ro ru sk sv tr uk vi zh`. Auto or another language omits the field so the live model detects it. Style, vocabulary/keyterms, and prompt are never sent to the live model. The always-open `morph-transcribe` socket still supplies final text.

Each live delta is typed at the caret through `CGEventKeyboardSetUnicodeString`, in events containing at most 20 UTF-16 units without splitting a Swift `Character`. These events and Delete use a private event-source state, no modifier flags, and the HID event tap, so the held Right Option is not included in the typed events. Every posted event, including fallback Cmd+V, carries an app-specific user-data tag. Both local and global monitors ignore it. The normal live-typing/replacement path never reads or writes the clipboard.

When the final transcript arrives, live input is sealed immediately. The app keeps the longest common prefix of the typed text and the trimmed final text, measured by `Character`; it sends one Delete per remaining typed Character, then types the final suffix and the optional trailing space. An empty final removes the provisional words and reports No speech. Esc or a short tap removes that dictation's provisional words when ownership is still valid. Each dictation holds an ordered editing slot until final insertion or cancellation finishes; newer live words wait behind earlier turns, including a fallback paste's restoration wait.

Before typing starts, the app records the frontmost process, focused text element, its text, and its caret. For the setup editor it reads the native text view; external apps must expose a readable AX value/selection and focus notifications. External text/focus reads run on a dedicated background queue, with bounded AX timeouts, and never block microphone forwarding or the menu. These reads never modify the input. Before every edit, the same target must still contain exactly the expected text at the expected caret. After posting, the worker waits only for that change to be reflected by the target, up to 0.5 seconds; capture and both sockets keep running independently. There is no fixed typing delay when delivery is already reflected.

Changing app/element, pressing another key, or clicking to move the caret stops further edits for that dictation, including deletion on cancellation. Esc cancels its active turn; it also interrupts an older turn if that is the one currently editing. If text/caret changes unexpectedly, Secure Input starts, permission is revoked, or delivery cannot be verified, the app leaves the input alone. Secure Input also ends capture because it can hide the hotkey release; the collected audio is committed for final delivery/recovery. The final transcript goes to the clipboard and History/recovery with **Copied**. Select or remove any provisional fragment yourself before pasting that complete transcript.

If no live events were posted (typing off, connection refusal/failure, unavailable permissions, Secure Input, a rejected/unverifiable input, or an existing selection), the final result follows the existing clipboard/Cmd+V path. Containers without a verifiable editable range, including some terminals and web editors, use that fallback. A single grapheme longer than 20 UTF-16 units cannot fit without being split: it uses final paste if nothing was typed yet, otherwise the full final is copied when replacement cannot safely be posted. Partial live-session failures retain already typed text for a normal final swap; they never append a second complete transcript.

The pill shows only the level meter while recording and a spinner while transcribing. It contains no transcript or status words; **Copied** is the explicit notification exception. Other errors remain in setup and the menu, with an information icon in the pill. The pill never receives focus or clicks. The setup test box receives live typing just like an external input.

The live session retains its independent audio queue and writer, 10-second setup/backlog limit, 5-second stalled-write deadline, and no retry. Refusal (including HTTP 429) leaves final transcription working. At key-up it commits after the last partial chunk, then closes on live `completed` or one second after release. Esc/short taps send clear and close. No live session stays open between dictations. Sleep and quit close outstanding sessions. Lifecycle logs retain their `preview_` prefix for continuity.

Billing is **$0.18 per audio hour** for dictation plus **$0.198 per audio hour** for live typing: **$0.378, about $0.38 total**, or **$0.18 with Type as I talk off**. An idle final socket is free; live sessions occupy worker slots and are closed between dictations.

CGEvent posting is not an atomic transaction with another application's focus or editing behavior. The ownership checks stop on any observed mismatch, but custom editors, automatic substitutions, and character-deletion behavior still need the manual checks below. The app never guesses an unverified deletion range or retries an uncertain edit.

**Menu indicators**

| State | Icon |
|---|---|
| Idle | Waveform (pause circle while paused or Secure Input is active) |
| Recording | Pulsing microphone, including while offline |
| Transcribing/inserting | Speech bubble with dots |
| Waiting for permission | Lock |
| Copied to clipboard | Checkmark for three seconds |
| Error | Exclamation mark |
| Disconnected | Wi-Fi with slash |

**Uninstall**

```bash
./scripts/uninstall.sh
```

This requests a normal quit, waits up to 10 seconds, then removes `~/Applications/Morph Dictation.app`, its UserDefaults domain, Application Support directory (including History), file logs, and the Keychain item. It runs `tccutil reset All com.morph.dictation` to remove this app’s privacy grants. Data removal is permanent; copy any transcripts you need first. It refuses an unrelated/symlinked app and aborts before deletion if the app does not quit. Already absent data is harmless; other failures are reported and return a nonzero exit status. macOS-owned unified logs and crash reports remain under OS retention. The script does not remove this source checkout or unrelated build directories.

**Architecture and state**

- `DictationCore`: one explicit dictation-state enum, hotkey gesture reducer, settings-to-protocol JSON, chunking, latency, commit ledger, ordered results, persistent final-transcript client, and disposable live-preview sessions.
- `DictationMac`: AVAudioEngine/AVAudioConverter, Core Audio device selection by persistent UID, global and local NSEvent monitors, guarded ordered Unicode typing, full clipboard snapshots and serialized fallback paste transactions, permission entry points, Keychain, UserDefaults, history, and rotating logs.
- `MorphDictation`: AppKit menu/NSPanel, SwiftUI setup and settings, a native dictation editor, and orchestration.
- `DictationSmoke`: real WAV-driven API exercise, sharing the production audio and networking code.

Every dictation owns a `DictationState`: Idle → Recording → Transcribing → Inserting → Idle. Short releases/Esc return Recording → Idle with `clear`; errors have explicit transitions. The coordinator can hold multiple such records while only one microphone capture is active.

The transport waits for `session.created` and `session.updated`, streams while recording, and commits only after the final partial chunk. First unmatched commits are paired with server `item_id`s. Completed results are delivered in commit order even when completion events arrive out of order. Audio-buffer ownership prevents a replay from mixing with a newer recording.

The final dictation socket remains open while idle, pings every 20 seconds, and reconnects if a pong has not arrived within 10 seconds. Backoff starts at 0.5 seconds, doubles, caps at 10 seconds, and includes jitter. Network monitoring establishes a baseline, then reconnects only on an unsatisfied → satisfied path or a change to the preferred interface used by a satisfied path. Repeated callbacks, unrelated available-interface changes (including VPN churn), and expense/constraint flag changes leave a healthy socket alone. Losing reachability alone does not close it; send/ping failures still detect a dead socket. Wake and the manual Reconnect command remain explicit triggers, with separate log reasons.

Sleep cancels an active recording with `input_audio_buffer.clear`, discards its buffered audio, and releases the microphone even when keep-ready is enabled. Already committed dictations remain pending. Wake restores the optional keep-ready mode and hotkey. Microphone selection persists `kAudioDevicePropertyDeviceUID`, never the transient numeric device ID; reconnecting a selected device therefore keeps the selection. Dictations retain PCM in memory until completion or terminal failure; transmitted unfinished audio is replayed at most once. Retryable per-dictation errors wait one second and retry once. Authentication and billing errors stop retries. Recording automatically stops and commits at 59 minutes.

Audio notifications are hints, not proof of an input change. Capture compares the selected/default device, the input audio unit's current device, the node format, and the hardware input-stream formats before rebuilding. Notifications from retired engines are ignored. An unchanged input keeps its tap, resampler, and partial PCM chunk; if an output-side change stopped the engine, it resumes the same graph. A real input change drains all accepted old tap buffers before switching converters, preserves the resampler tail and partial chunk, and keeps the dictation's accumulated PCM. Hardware removal or reconfiguration can itself interrupt capture; if restarting fails, the app reports the error and commits the audio collected so far. The live session only receives PCM and never creates or changes an audio engine.

Normal networking uses `URLSessionWebSocketTask` at exactly the Morph realtime endpoint. For the final dictation client only, because Apple's WebSocket API hides failed upgrade response bodies, a refused upgrade is repeated as an HTTP Upgrade diagnostic against **the same realtime endpoint** to recover Morph's exact JSON error. It sends no audio, does not bill a dictation, follows no redirects, and contacts no other service. There are no analytics, crash reporters, telemetry, or update checks.

**Storage and privacy**

| Data | Location / behavior |
|---|---|
| API key | macOS Keychain generic password; service `com.morph.dictation`, account `morph-api-key`; never a settings field or log value |
| Settings | `UserDefaults.standard` in the app domain `com.morph.dictation`, keys `settings.v1`, `setup.firstSuccessfulDictation`, and `accessibility.lastLaunchBuildIdentifier`; normally `~/Library/Preferences/com.morph.dictation.plist` |
| History | `~/Library/Application Support/Morph Dictation/history.json`, at most 50 transcripts with timestamps, owner-only permissions |
| File logs | `~/Library/Logs/Morph Dictation/dictation.log`, rotated at 5 MiB to `dictation.1.log` |
| Unified logs | subsystem `com.morph.dictation`, category `dictation` |
| Audio | Memory only; freed after completion, cancellation, or terminal failure |
| Last transcript / failed paste recovery | Memory only until quit; available from the menu/settings even when History is off |

Disabling History clears its saved file. **Clear history** removes saved entries. The separate debug transcript switch is off by default; enabling it allows text into logs. Turning it off stops future transcript logging; previously written logs remain until rotated or manually deleted. Logs otherwise contain timings, event names, IDs, usage, and error codes. Every recording logs `microphone_first_buffer` with `down_to_first_buffer_ms`, measured from the hotkey event timestamp to the first captured buffer callback. A recording canceled or failed before any buffer logs `result: no_buffer`. Engine startup and first transmitted 100 ms chunk remain separate measurements. Each dictation also logs `live_typing_latency`: `down_to_first_live_typed_ms` ends when the first posted live text is confirmed in the target. If nothing was typed, it logs a reason such as `off`, `canceled`, `no_live_text`, or a live-session/input error code. `live_swap` records Character counts `kept`, `deleted`, and `typed` and its result/reason; skipped swaps record why. These records contain no text. The smoke command measures first-delta reception only, since it never sends keystrokes. Live-session logs contain lifecycle events, IDs, usage, and error codes, never live text. Credential-like values are redacted.

`network_path_update` records ignored/unavailable updates; `disconnected.reason` distinguishes restored reachability, an active-interface change, wake, manual reconnect, and transport failures. `audio_configuration_notification` records unchanged-input or retired-engine notifications. `audio_device_changed` now means a detected device/format change and records its source and before/after numeric format metadata. `audio_engine_resumed` records a same-input restart; `audio_configuration_probe_failed` records a failed metadata read without tearing down a running input. Device names and persistent UIDs are not logged.

The final-paste fallback snapshots every item and advertised type, writes the trimmed transcript plus an optional space, posts Cmd+V, waits **1 second** so slow apps can read it, and restores the old clipboard only if `changeCount` still matches the transcript write. Paste transactions are serialized to prevent overlapping restoration races. If posting fails, the transcript stays on the clipboard, a notification pill and menu message appear, and a recovery entry is retained. If clipboard writing itself fails, use **Recover a transcript…** to select/copy its text manually. A **Copy last transcript** command remains available as an additional recovery path.

Before a fallback paste, the app queries the focused Accessibility element, its role, and `AXIsEditable`. A clearly non-text button, checkbox, radio button, or menu item gets **Copied** and a checkmark icon, leaving the transcript on the clipboard. An explicitly editable element is allowed. Unavailable focus/role queries and ambiguous/container roles (including AXWindow) still allow paste for Electron, Firefox, and terminals. A missing editable attribute alone does not classify a container as non-text.

The paste uses Command-flagged `CGEvent`s from `.hidSystemState`, posted to `.cghidEventTap`. The V key is resolved through `UCKeyTranslate` on `TISCopyCurrentKeyboardLayoutInputSource`, with Command held so both Dvorak and Dvorak–QWERTY Command layouts are respected. If the current layout cannot supply V, the transcript stays on the clipboard for manual paste.

macOS offers no universal acknowledgement that another app accepted Cmd+V. For fallback paste the measured insertion timestamp is event dispatch, not independently observed pixels; live replacement instead confirms the expected text/caret through AX or the native setup view. An app can silently reject a posted paste; use Copy last transcript or History in that case. Full-screen, multiple Spaces, real devices, and actual visible latency require the manual acceptance checks below.

**Troubleshooting**

Setup retains the latest dictation outcome until another dictation begins. The menu shows current readiness or activity. Error/notice pills disappear after three seconds; later dictations remain usable. External server and OS messages can vary, so the table covers their error families as well as every app-defined error code.

| Message / code | What to do |
|---|---|
| `invalid_app_bundle` / Invalid app bundle | Run `scripts/install.sh` to restore the required identity, metadata, executable, and icon. Run the installed `.app`, not the bare SwiftPM executable. `--check-bundle` prints the exact failed requirement and exits 78. |
| `invalid_endpoint` | The built-in realtime URL or its diagnostic form is invalid. Rebuild from the source; this is an implementation error, not a credential problem. |
| `build_identity_failed` | The signed executable’s code directory hash could not be read. Rebuild and sign using the installer; the app shows the OS status instead of guessing an identity. |
| `accessibility_reset_failed` | The app could not reset its stale grant. Read the exact `tccutil` error, remove the old Accessibility entry manually, then add the installed app. The normal request button remains available. |
| Could not acquire the single-instance lock | Check permissions on `~/Library/Application Support/Morph Dictation`. Do not remove the lock while another instance runs; the OS releases it automatically on exit. |
| Add/enter your Morph API key; `missing_api_key` | Open Morph Dictation, paste a key from https://www.morphllm.com/dashboard/api-keys, and Save. Wait for the live connection result. |
| `authentication_error`, `invalid_api_key`, HTTP 401 | Replace the invalid/disabled key. Retries stop until a key is saved. |
| `quota_exceeded_error`, HTTP 402 | Check billing at https://www.morphllm.com/dashboard, then save/test your valid key to reconnect. |
| `rate_limit_error`, HTTP 429 | Wait for backoff. A failed dictation gets one retry; avoid many simultaneous clients. |
| Disconnected, waiting for connection, send/keepalive/configuration timeout | Restore network access to `api.morphllm.com:443`; audio waits in memory. Reconnect from the menu. Keep the app open. |
| Live typing missing / `preview_http_429`, `preview_transport_error`, `preview_configuration_timeout`, `preview_send_timeout`, `preview_keepalive_timeout`, `preview_backpressure`, `preview_invalid_event`, `preview_configuration_failed` | Final dictation continues with the level meter. Live-session failures are metadata-only in the app log; there is no retry within that dictation. Check Type as I talk in Settings, the key/network, and live capacity; try a new dictation. Unsupported live languages automatically use detection. |
| `retry_exhausted` | A second connection loss exhausted that dictation's replay. No final text exists to recover; repeat the dictation after restoring a stable connection. |
| `server_error` | The dictation retries once after one second. If it fails again, the exact message is shown; try again later. |
| `live_swap`/`live_typing_latency` reports an input reason | `unverifiable_text_input`, `focus_unavailable`, `focus_monitor_unavailable`, or `selection_not_a_caret`: use a normal editable field with a caret, or accept final paste. `user_key`, `user_pointer`, `focus_changed`, `text_or_caret_changed`, `focus_or_permission_changed`, `secure_input`, `hotkey_monitor_stopped`, or `typing_not_acknowledged`: editing stopped; use the copied final and remove any provisional fragment manually. `live_character_too_long`/`unverifiable_character_boundary` cannot be typed safely within the event limit. `live_event_creation_failed`/`live_typing_unavailable`: retry; the final is retained for paste/copy recovery. |
| `invalid_server_event`, unknown server error | Check network/proxy interference, retry, and inspect metadata logs. Other pending dictations remain independent. |
| Error with a `param`, including `session.audio.input.transcription.keyterms` | Correct the named setting; save and test again. The app displays Morph's message and field. |
| `input_audio_buffer_commit_empty` | Unexpected: the client never intentionally commits an empty buffer. Retry and preserve event/timing logs for diagnosis. |
| `audio_too_long` / stopped at 59 minutes | Start a new dictation. The app stops at 59 minutes to stay below the server's 60-minute limit. |
| No speech / `empty_transcript` | Nothing was inserted. Speak closer to the selected microphone; check its input level. For the smoke test, verify the WAV contains speech. |
| `invalid_language` | Select Auto-detect or a supported language from the Settings list. |
| `too_many_keyterms` / `keyterms_too_long` | Use at most 100 terms and fewer than 2,000 combined characters. Angle brackets/control characters are removed. |
| Permissions required / `microphone_permission_required` | Choose Open Morph Dictation and grant Microphone and Accessibility to the installed app. |
| Hotkey event monitors could not be started | Check Accessibility for the installed app and choose Try again. Follow the stale-bundle instructions if System Settings and the app disagree. |
| Click in the dictation box or leave the password field | Leave the password field. Secure Input suppresses keyboard monitoring; an active capture is ended to avoid a lost hotkey release, retaining its final transcript for paste/copy recovery. |
| Dictation paused | Choose Resume dictation. |
| `microphone_unavailable`, `audio_device_unavailable`, `audio_format_unavailable` | Connect a microphone and select System Default. Check macOS Sound → Input. |
| `audio_device_selection_failed` | Select System Default, reconnect the device, and retry. A missing selected device falls back to the current default. |
| `audio_device_query_failed` / `audio_configuration_probe_failed` in the log | Core Audio could not report the current input or its hardware format. A running input is preserved on a notification probe failure. If capture stops, the collected audio is finalized and the error is shown; reconnect the microphone or select System Default and retry. |
| `microphone_capture_failed`, `audio_conversion_failed`, `audio_allocation_failed` | Retry with the built-in microphone. Close apps monopolizing the device; reconnect hardware if needed. The underlying OS error is shown. |
| `slow_microphone_start` | Bluetooth startup exceeded 150 ms. Optionally enable Keep microphone ready; this leaves the orange indicator on and holds AirPods in headset mode with reduced playback quality. |
| Copied / Copied. Press Cmd+V to paste. | Click a text field and paste manually. If live typing stopped after user input/focus changed, select/remove its provisional fragment before pasting the complete final transcript. A clearly non-text focused control is deliberately skipped. Also check Accessibility, Secure Input, and the keyboard layout if this recurs. History/recovery retain the transcript. |
| Canceled because the Mac went to sleep | The recording was cleared without insertion. Wake the Mac and start a new dictation. |
| `clipboard_snapshot_failed`, `clipboard_changed_during_snapshot` | A clipboard owner supplied unavailable data or changed it during the snapshot. The transcript is copied for manual pasting; the app does not guess a partial restoration. |
| `clipboard_restore_failed` | Text may already be pasted. The app tries to leave the transcript on the clipboard and retains a recovery entry. A clipboard manager may be interfering. |
| `clipboard_write_failed` / clipboard unavailable | Use Recover a transcript in Settings, select the text, and copy it manually. Check clipboard-management utilities. |
| Waiting for Keychain access… / `keychain_error` | Approve or deny the macOS Keychain prompt if shown, or unlock your login Keychain. The UI and Quit remain usable during the wait. Denial/failure shows the OS error. After ad-hoc rebuilds, update the item's Access Control in Keychain Access or re-enter the key. Headless commands request noninteractive access, but legacy signature prompts may still occur; use stdin for the smoke test if necessary. |
| `settings_read_failed` | Defaults are active. Open Settings and Save settings to replace the damaged value. |
| `history_read_failed` | Use Clear history to remove the malformed history file. |
| `history_write_failed`, `history_clear_failed` | Check disk space and permissions on the Application Support directory. The message includes the OS reason. |
| Debug log could not be written | Check disk space and permissions on the Logs directory. Unified logging remains available. |
| `login_item_failed` | Run the installed `.app`, then check System Settings → General → Login Items. Enable it only if wanted. |
| Connection check failed / `session_configuration_timeout`, `transport_error`, `keepalive_timeout` | Read the exact connection-line error. Check the key, network, and proxy/firewall. Save/Test connection uses the production socket; configuration has a 30-second deadline and network failures reconnect with backoff. |
| `usage`, `invalid_key_input`, `wav_read_failed`, `empty_wav`, `missing_transcript`, smoke timeout | Use a real speech WAV and the documented CLI syntax. Do not pass the key in argv. Inspect `afinfo` output; a zero-second WAV is a synthesis failure, not an API failure. |
| Destination contains a different app | The installer refused to overwrite an unrelated bundle. Choose another destination manually. |
| Quit Morph Dictation before replacing it | Quit through the menu, then rerun the build/install command. |
| A different or invalid app was not changed / refusing a symlinked bundle | Inspect the path printed by the installer. It will not overwrite or delete unrelated bundles or symlinks, including at legacy cleanup paths. |
| Install rollback needs attention | The installer prints the preserved previous-app path. Restore it manually before retrying; it is retained rather than deleted if rollback fails. |

**Manual acceptance checklist**

Run the real-API smoke test and installed launch check when ready. Neither verifies dictation through a real microphone into a focused app. Then check the following on your Mac:

| # | Check |
|---|---|
| 1 | In setup, save a valid key and see the live result; grant the requested permissions and see each button disable. Dictate “testing one two three” into the box and see words at the caret, followed by Transcribing and Inserted with latency. |
| 2 | Tap Right Option quickly: nothing is inserted and no error appears. |
| 3 | Start dictating and press Esc: nothing is inserted. |
| 4 | Copy a word, dictate with Type as I talk on, and confirm the clipboard and its changeCount never change. Turn typing off and repeat in a slow app: after 1 second the original clipboard is restored. Change it during that wait and confirm your new contents survive. |
| 5 | Dictate twice quickly: both results appear in order. |
| 6 | Turn Wi-Fi off, dictate, turn it on: the connection line updates and buffered audio is transcribed after reconnection. |
| 7 | Speak continuously for 60 seconds: one complete transcript. |
| 8 | Select Auto language and dictate in a second language. |
| 9 | Add a made-up name to Vocabulary and check its spelling in the result. |
| 10 | Before a successful insertion, quit/relaunch and confirm setup reopens. After success, confirm it stays closed on launch and Open Morph Dictation still opens it. Settings and the masked Keychain key remain saved. |
| 11 | Dictate into a full-screen app and on a second Space; the overlay never takes focus. |
| 12 | After a baseline launch, rebuild and check Accessibility: if untrusted, the app resets its entry and requests access again. Grant it and confirm readiness updates within 0.5 s. Confirm no stale `dist` app remains after installation. |
| 13 | Connect AirPods or another microphone: the next dictation uses the new default input. With keep-ready off, ending dictation releases headset mode. Choose a specific device, reconnect it, and confirm its UID selection persists. |
| 14 | Change the hotkey and mode in Settings: the setup headline and menu use the actual key and supported gesture. |
| 15 | Enter an invalid key: setup shows the exact server error and never claims readiness. Restore a valid key and confirm it clears. |
| 16 | Open the running app again: the same setup window appears and there is still only one process. |
| 17 | Select Dvorak and Dvorak–QWERTY Command layouts and dictate into setup and an external app; live typing works without layout/Option substitutions, and final-paste fallback resolves the correct V key. |
| 18 | Focus a button/checkbox and dictate: see Copied and a check icon. Focus a field in Electron/Firefox/a terminal and confirm paste is still attempted. |
| 19 | Sleep while recording, then wake: capture is canceled and released, no further text is typed, and a fresh dictation works. Any provisional fragment is left alone once ownership is interrupted by sleep. Check first-buffer timing in the log. |
| 20 | Observe the idle icon, pulsing recording mic, transcription bubble, permission lock, copied check, error indicator, and disconnected icon. |
| 21 | With Type as I talk on, dictate into setup and an external native text field while holding Right Option. Words appear at the caret without Option characters or shortcuts. Release: the provisional words are replaced in place by the final result and exactly one optional trailing space; no duplicated transcript. The pill has only a meter/spinner. |
| 22 | Check `preview_opened`/`preview_closed` logs: one preview socket per dictation, none left idle, closure by one second after release. Short tap/Esc clears and closes; repeat rapidly to check late deltas cannot type after a final result or into a newer turn. |
| 23 | Turn Type as I talk off, save, and dictate: no preview socket opens, final dictation still works. Enable it again for the next dictation. With Auto or an unsupported live language, preview uses detection. |
| 24 | Disconnect the network or encounter a live-capacity refusal: the meter continues and final dictation follows its normal reconnect/retry path. With no live text, final paste works; with a provisional fragment already typed, final text replaces that fragment. Check live-typing latency and swap/reason logs. |
| 25 | After an ad-hoc rebuild, leave the Keychain access prompt pending. Open setup from the menu: it says Waiting for Keychain access. Check that the menu and Quit still work. Relaunch and authorize access; the connection test should complete. |
| 26 | Leave the app connected with Tailscale running. Repeated unchanged path notifications must not produce disconnects. Restore Wi-Fi after an outage, switch the active interface, and wake the Mac: each real trigger should reconnect with its specific reason. |
| 27 | Dictate on an unchanged input with Type as I talk on and off: notifications must not cause repeated `audio_device_changed` rebuilds or lost words. Change the actual default input/format mid-dictation and confirm words already captured are retained. Attach an unrelated device while a specific input is selected and confirm capture stays on that input. |
| 28 | Dictate among existing text, then press Esc: only the provisional insertion disappears. Repeat a short tap. Existing prefix/suffix and clipboard remain unchanged. |
| 29 | After live words appear, switch apps/fields, click elsewhere in the same field, or press another key. No more edits or deletions occur; the final transcript is copied and the pill says Copied. Repeat while awaiting final transcription. |
| 30 | Start a second dictation before the first final arrives. Its live words wait and both finals finish in order; canceling the second via a short hotkey tap must not interrupt the first. |
| 31 | Exercise accented/combining text, emoji, long deltas, automatic substitutions, and a custom editor. Confirm Characters are preserved and unexpected text/caret changes stop editing rather than risk deleting existing text. Unsupported AX inputs use final paste. |

See [validation-log.md](validation-log.md) for the build results and real-API measurements recorded while Codex built each revision.
