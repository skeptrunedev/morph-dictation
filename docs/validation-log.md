# Validation log, 2026-11-30

Codex's notes from each revision of the build, newest first. "Reference checks" are the numbered items in the manual acceptance checklist in [reference.md](reference.md).

**Type as I talk revision**

The release build succeeds with the command documented below; the only link warnings are the existing optional Command Line Tools search paths. No app was installed, assembled, launched, or quit. No permission request, Keychain access, keyboard event, clipboard operation, microphone capture, or real-API smoke/launch check was performed. The following older sections record prior revisions; the display-only preview behavior is superseded by this revision.

Implementation review:

- Both socket implementations and their audio/lifecycle behavior are unchanged. Live deltas now feed an ordered editing coordinator. Final-model deltas remain unused. A final result immediately seals its turn, discarding queued and late live text, even while an earlier insertion is pending.
- Unicode and Delete events use a private source, explicitly empty modifier flags, HID posting, and a shared user-data tag. Fallback Cmd+V is also tagged. Both global and local monitors ignore tagged events. The Unicode chunker measures UTF-16 units and preserves complete Characters; a single Character larger than 20 units explicitly rejects live posting.
- Live admission requires a verifiable collapsed caret and editable input. The coordinator tracks process/element, exact text, and selection, checks them before every edit, and confirms the expected change afterward. It reads the native setup text view without modifying it and uses AX reads/focus observation in external apps. External text/focus queries run on a dedicated queue; final/cancel/disable and interruption state are rechecked after those awaits before posting. Unsupported/unverifiable inputs fall back before any live event. Uncertain delivery after posting never triggers an automatic full paste that could duplicate text.
- Final correction and cancellation share the Character-based ownership path. The final swap keeps the longest common prefix of live and trimmed final text, deletes each remaining live Character, then sends the final suffix and optional space. Accepted input from another key, a click/caret move, focus changes, permission/Secure Input changes, or a text mismatch permanently stops further edits for that turn. Its final is copied with recovery/history retained. An Esc cancellation can delete its own turn without interrupting it; a short hotkey-only tap on a newer turn does not interrupt the older turn's editing.
- A live failure/disable keeps the already typed fragment for final reconciliation. With no live events, the existing guarded clipboard paste is used. Earlier turns retain the editing lane through swap, cancellation, or the complete fallback paste transaction. Microphone and socket processing never await this lane. Final text enters History before correction begins.
- The pill has a meter/spinner and no text except the requested Copied notification. Setup has no Listening/preview line; its editor receives the actual keyboard events. The renamed default-on setting retains the existing stored preference. New logs record first confirmed live typing and per-turn swap counts or a reason for skipping. No live text or target field contents enter logs/History.
- The smoke executable freezes its accumulated live text when the final result arrives and prints the same `LiveTextSwap` counts after the transcript. It measures reception, not GUI typing, and sends no keyboard events. `--no-type-as-i-talk` skips the live session; the old `--no-live-preview` spelling remains an alias.

Runtime verification remains for the user: Reference checks 4 and 21–24, 28–31 cover untouched clipboard, Right Option modifiers, in-place correction, cancellation, focus/key interruption, overlapping turns, late deltas, refusal/fallback, and Unicode. Custom editors and automatic substitutions need particular attention: macOS provides no atomic focus-and-edit transaction or universal Delete semantics. On an observed mismatch the app stops rather than attempting an unverified correction. The delivery confirmation deadline is 0.5 seconds and is not a fixed typing delay; actual latency has not been measured in this session.


**Keychain launch freeze, network churn, and capture rebuild revision**

Root causes were established from source and existing log metadata before editing:

- `AppModel` runs on the main actor. Its launch `Task` inherited that actor, then synchronously called `SecItemCopyMatching`; Save also called Security synchronously. A legacy Keychain ACL prompt after an ad-hoc rebuild blocked the UI even with noninteractive `LAContext` settings. Every Keychain read/write now runs on a dedicated serial DispatchQueue behind an async API. Setup displays the pending access state. Quit never awaits that operation, and a late result is ignored after shutdown begins. Headless commands use the same async store without changing the GUI's synchronous AppKit entry point.
- `networkChanged` checked only whether a prior signature existed, never whether it changed. Every subsequent NWPathMonitor callback therefore reconnected. The signature also included all available interfaces and unrelated flags. The existing log contained 16 disconnects labeled “Network changed or Mac woke from sleep.” Ordered snapshots now compare reachability and the preferred interface whose type the path uses. Only unsatisfied → satisfied, a changed used interface, wake, or manual reconnect forces replacement; ordinary transport/ping failure recovery remains. Ignored updates and distinct reconnect reasons are logged.
- The default-input/device-list listener and every `AVAudioEngineConfigurationChange` called `rebuild()` unconditionally. No input comparison or retired-engine check existed, allowing unrelated/startup notifications to tear down capture repeatedly. The old log collapsed all these sources into the same `audio_device_changed` event, so it cannot identify the initial OS callback. Live preview has no audio-engine calls. Capture now compares device identity, active AudioUnit device, node format, and hardware input-stream formats, takes its baseline after startup negotiation, and rejects notifications from retired engines. Output-only stops resume the same graph. On actual input changes, a tap-delivery gate and processing-queue drain preserve accepted buffers, the converter tail, and the partial PCM chunk. Failures finalize collected audio explicitly. Physical hardware interruptions can still create a capture gap; this change eliminates unnecessary app-initiated teardown and stale-buffer discards.

The release executables build successfully with the command below. `git diff --check` passes. No app was assembled, installed, launched, or quit; no Keychain item was accessed, permission requested, microphone opened, or live API check run. The installed app was left untouched. The compiler reports only the existing optional Command Line Tools search-path linker warnings.

The smoke and launch checks remain for the user. Reference checks 25–27 cover the pending Keychain prompt with responsive UI/Quit, an idle Tailscale session plus real route transitions/wake, and unchanged-input versus actual input-change capture with preview both on and off. Those runtime checks have not been performed for this revision. New source/reason and format metadata in the log make any remaining notification churn diagnosable without recording audio or transcripts.

**Live preview revision**

The release build includes the per-dictation live-preview client, its independent PCM queue, the two-line overlay/setup displays, default-on settings migration, first-draw latency logging, and the dual-socket smoke command. It builds successfully with the same release command below. No installation, launch, quit, permission change, live API call, or real-device check was performed for this revision.

Source review confirms: only the final client's results enter insertion; preview configuration contains no style/keyterms/prompt; unsupported live languages omit language; PCM queues before acknowledgement; key-up sets a one-second close deadline before capture drains; cancellation clears; failures do not retry or trigger a diagnostic upgrade. The two displays report the first actual glyph draw. Preview-off skips session creation, and existing settings decode with preview on without resetting other preferences.

The updated smoke test has not been run. Run `./scripts/smoke.sh` to exercise both real sockets and see incremental preview output followed by the final transcript and commit latency; `./scripts/smoke.sh --no-live-preview` exercises final dictation alone. GUI layout, live API behavior/capacity, rendered timing, cancellation, overlap, and worker-slot release still require the manual checks in the README. Historical API measurements below predate live preview and do not validate it.

**Setup editor wrapping follow-up**

The setup editor previously started at a fixed 560-point width inside an initially zero-sized scroll view. Its flexible-width autoresizing mask did not enforce equality with the visible clip width, and the text container tracked that incorrect document width. The scroll view now sets the document width from its actual clip bounds after tiling, including on resize and scrollbar changes. Text wraps inside 10-point side insets, grows vertically, and cannot scroll horizontally, including caret autoscroll.

The release build and `git diff --check` pass. No app was installed, launched, or quit. After installing, verify long dictation in the setup box, narrow/wide window resizing, vertical scrolling, and horizontal trackpad gestures: both margins should remain visible, with no lost or overwritten text.

The paste, hotkey, permission-recovery, and microphone revision is built in this checkout. The release products are `MorphDictation` and `dictation-smoke`. No installation, GUI launch, quit, permission request, live microphone capture, or key posting was performed during this change. The user's installed app and running processes were left untouched.

**Build verification**

The release build uses the installed Swift 6.4 Command Line Tools, Swift 5 language mode, and a macOS 13 deployment target:

```bash
bash -c 'source scripts/swift-env.sh; swift build -c release --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security'
```

The build succeeds. The installed mixed Command Line Tools still report missing optional Developer search paths at link time; both products link. The app-control helper also compiles, shell syntax checks pass, and `git diff --check` passes. The uninstall script was not executed. No system toolchain files or packages were changed. Runtime compatibility on macOS 13 has not been observed on that OS.

This change built the executables only. It did not assemble another `.app` copy beside the installed app. The installer will assemble and sign the updated bundle when the user runs it.

**Implementation review**

- Setup opens on each launch until a nonempty transcript completes the normal paste transaction. A separate UserDefaults boolean records that milestone, independently of History and without changing the existing settings format. Cancellation, no speech, and clipboard fallback do not complete setup.
- Save stores the key in Keychain and starts the production Morph session. The displayed live check passes only after `session.updated`. The connection line follows that same socket and preserves exact server/transport errors until reconnection succeeds.
- The headline and menu derive readiness from the key result, live permissions, actual hotkey availability, pause/Secure Input, and connection state. They name the configured hotkey and show the applicable hold or double-tap gesture.
- Microphone and Accessibility buttons call the native request APIs; Accessibility also opens its System Settings page. Trust polling runs every 0.5 seconds. Global and local NSEvent monitors use the same flagsChanged/keyDown mask and leave events untouched. Input Monitoring and the Relaunch button/helper are removed. Caps Lock is not an available hotkey.
- The setup box is an ordinary editable `NSTextView`, without a transcript binding. Standard Edit-menu responder actions receive the existing synthetic Cmd+V. The shared insertion path snapshots every clipboard format and restores it after 1 second unless another application changes it.
- The setup window activates normally. The overlay remains a nonactivating, click-through panel whose `canBecomeKey` and `canBecomeMain` are false. Status updates do not change the box's contents or focus.
- The status under the box follows capture, transcription, paste dispatch, and errors. The displayed insertion latency ends at Cmd+V dispatch. macOS offers no universal acknowledgement that another app accepted the paste or rendered its text; actual visible insertion remains a manual check.

- Paste resolves V from the current keyboard layout with UCKeyTranslate, including Command translation, and uses Command-flagged HID-system CGEvents. Clear non-text AX roles cause clipboard-only delivery; failed/ambiguous focus queries still attempt paste. There is no hard-coded key-code fallback.
- The GUI records its code directory hash on each launch. A changed hash plus untrusted Accessibility runs the bundle-specific reset and requests access again. Headless paths skip this logic. The first launch establishes the baseline; older builds never saved a hash.
- Capture teardown stops, resets, and uninitializes the input unit, removes the tap, and releases the engine. No voice processing is enabled. UID-based microphone selection is preserved. Sleep cancels the active recording and synchronously releases capture, including keep-ready. A separate first-buffer log records each dictation’s callback latency or no-buffer result.
- The menu distinguishes seven states, with a timer that pulses only during recording. Copied fallback and manual copies use the checkmark instead of an error icon.
- The new uninstall script uses a normal quit, refuses unrelated app paths, deletes the app and per-user data/Keychain item, and resets all privacy grants for this bundle ID. It reports partial failures; it never force-kills.

**Checks to run after installation**

Quit all old app instances before running the installer. Then:

```bash
cd morph-dictation
./scripts/launch-check.sh
./scripts/smoke.sh
```

The launch check builds and installs via temporary staging, opens the installed copy, observes process survival and crash reports for 10 seconds, and requests a normal quit. It does not click permission buttons or grant access; automatic stale-build recovery can request Accessibility when its conditions apply. The real-API smoke test streams synthetic speech through the production converter/chunker and both clients, prints live preview as it arrives, then prints the final transcript and latency. Neither was run during this change, as requested.

Next, open the installed app and complete setup. Verify the key result, live Microphone and Accessibility states, the configured-hotkey instruction, and a real dictation into the focused box. Confirm Listening → Transcribing → Inserted with latency, restored clipboard contents, and that the overlay never steals focus. Check the exact error using an invalid key, then restore a valid one. Before successful insertion, relaunch should reopen setup; after success, launch should stay in the menu bar and **Open Morph Dictation** should still reveal setup.

The reference includes the full manual acceptance checklist, stale-bundle Accessibility trap, and ad-hoc signing re-grant instructions. Live monitor behavior, Dvorak paste, non-text focus detection, slow-app clipboard consumption, animation, stale-build grant recovery, sleep cancellation, AirPods release, and uninstall remain unverified in this session. They require the manual checks in the README; no system permissions or running app were touched here.

**Earlier real Morph API measurements**

These measurements are from the original build session and are not new results for this revision. Both used `URLSessionWebSocketTask`, `morph-transcribe`, 16 kHz PCM, `turn_detection: null`, clean style, and the production converter/chunker/client. Audio streamed at real-time pace after a warm session acknowledgement.

| Fixture | Audio duration | First chunk after simulated down | Release → commit | Commit → completed |
|---|---:|---:|---:|---:|
| “Testing one two three. This is a dictation test.” | 3.275 s | 107.9 ms | 1.1 ms | 158.1 ms |
| Continuous synthetic speech | 60.000 s | 111.4 ms | 0.1 ms | 475.6 ms |

The short transcript was **“Testing one, two, three. This is a dictation test.”** The long run returned one joined final transcript. These are individual measurements, not median benchmarks. The initial cold-connection smoke also succeeded, with 186.9 ms commit → completed. A deliberately invalid credential surfaced **“Invalid or disabled API key”**, type `authentication_error`, code `invalid_api_key`, and stopped retries.

In that restricted session, macOS `say` could not obtain its speech-service sandbox extension, so synthetic speech was generated using a local development-only Flite build. It is not an app dependency. Fixtures were temporary and removed after verification.

**Signing and credentials**

Previous installed builds were ad-hoc signed because no stable development certificate was available. Their signatures verified. After the first baseline launch, a changed build with untrusted Accessibility automatically resets that app-specific entry and asks for a new grant. You must still approve it. A stale grant on the first baseline launch needs manual removal/re-addition. Reauthorizing the Keychain item may also be necessary. An earlier unattended Keychain bootstrap failed with OSStatus `-25308` (“User interaction is not allowed”); there was no plaintext fallback. Save the key interactively in setup if needed.

The original bundled launch crash was fixed by using `UserDefaults.standard` instead of creating a suite named after the running app. Packaging still includes a headless `--check-bundle` mode for identity, signed code directory hash, resources, and settings validation. A historical launch attempt from the agent sandbox was refused by Launch Services with `-10827`, despite passing headless bundle checks; the current GUI launch check is left to the user.
