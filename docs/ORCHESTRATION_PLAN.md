# Orchestration Plan (Waves 0–7)

> **Authoritative scope & IDs:** Open GitHub Issues (`#20`–`#47`) are the single source of truth for
> task IDs, module names, and acceptance criteria. Several legacy `PLG-*` labels in `BACKLOG.md`
> diverged from the issue titles (for example, `PLG-DEV-04` is OpenSpec in `BACKLOG.md` but
> `PluginGitPRMonitor` in issue `#23`). Always invoke `gh issue view <N>` before planning or coding.

---

## Wave Overview

- **Wave 0 (done):** `#20`, `#21`, `#22`, `#23`
- **Wave 0.5 Prep (done, `#48`):** lint baseline cleanup, new `PluginPermission` cases (`.bluetooth`,
  `.downloadsFolder`, `.localNetwork`, `.location`, `.screenRecording`), shared `PluginKeychain`
  module extracted from `DevHubCore`, and this orchestration roadmap.
- **Wave 1 — Core, Media & `.app` Bundle (done):** `#24`, `#32`, `#29`, `#47`
- **Wave 2 — System, Hardware, Core Audio (stage 1) & Dev Hub Quota (done):** `#44`, `#25`, `#37`, `#30`
- **Wave 3 — Productivity & Daily Workflow (done):** `#27`, `#26`, `#31`, `#34` (prompts in [`docs/prompts/wave-3.md`](prompts/wave-3.md))
- **Wave 4 — Offline Utilities & Audio DSP (done):** `#46`, `#28`, `#38`, `#35`
- **Wave 5 — Voice Capture, Local Sharing, Teleprompter & Wellbeing (done):** `#33`, `#40`, `#36`, `#45`
- **Wave 6 (done) — High-Risk Spikes (Go / No-Go RFCs):** `#39`, `#42`
- **Wave 7 (done) — Public SDK, Signing & Notarization:** `#41`, `#43`

**Status (27 Dec 2026):** All of Waves 0, 0.5, 1, 2, 3, 4, 5, 6 and 7 are merged (`#48`–`#94`),
with 43 built-in plugins plus isolated out-of-process `.notchplugin` support on `NotchPluginSDK 1.0.0`.
PR `#89` resolved live-Mac QA findings on `Mac17,8` / `macOS 27.3.1`; `LICENSE` (MIT) and updated
`.github/workflows/ci.yml` (formatting lint, `-warnings-as-errors`, Linux job) are added in the
Wave 6–7 closing PR. GitHub Actions do not start (the account's billing blocks them), so every merge
so far was verified locally. Remaining: fix CI billing, finish interactive TCC/hardware checks
([checklist below](#hardware-verification-checklist)), add optional signing secrets and
`SPARKLE_EDDSA_PRIVATE_KEY`, publish tag `v0.1.0`, and triage the six competitive-review issues
(`#66`–`#71`). The review follow-ups of Waves 4 and 5 are in `BACKLOG.md` (*Fale 4 i 5: otwarte uwagi z przeglądów*).

---

## Complete Issue Mapping (`#20`–`#47`)

| Issue | Title / ID | Modules | Wave | Key Dependencies / Notes |
| --- | --- | --- | --- | --- |
| `#20` | `[PLG-SYS-01]` System Utility Trio | `PluginSystemHUD`, `PluginKeepAwake`, `PluginBattery` | 0 | Merged in `#49`. |
| `#21` | `[PLG-PROD-02]` Clipboard & OCR | `PluginClipboardOCR` | 0 | Merged in `#52` (the thread was retargeted from `#44` to `#21` after run 1 stopped). |
| `#22` | `[PLG-CALL-01]` Camera & Mic Mute | `PluginCameraMirror`, `PluginMicMute` | 0 | Merged in `#50`; establishes call-state patterns used by `#46`. |
| `#23` | `[PLG-DEV-04]` PR & CI Monitor | `PluginGitPRMonitor` | 0 | Merged in `#54`; uses `DevHubCore` (compatible via re-export). |
| `#24` | `[CORE-06]` Focus, Login & General Settings | `NotchCore` | 1 | Merged in `#51`. Unlocks `#39`. Pairs cleanly with `.app` packaging from `#47` for App Intents / `SMAppService`. |
| `#29` | `[PLG-MEDIA-03]` Synced Live Lyrics | `PluginLyrics` | 1 | Merged in `#55`. Builds on `MediaCoordinator`. |
| `#32` | `[PLG-MEDIA-02b]` YouTube Music & Adapter | `PluginYouTubeMusic` | 1 | Merged in `#56`. Adds new `MediaProvider` on `PluginMediaCore`. |
| `#47` | `[DIST-01]` `arm64` `.app`, `.dmg`, Cask & Sparkle | Release scripts / CI / App bundle | 1 | Merged in `#53`. `.app` bundle + `Info.plist` + App Intents metadata, `.dmg`, Cask template and Sparkle in the release pipeline. No release tag exists yet. |
| `#25` | `[PLG-MEDIA-04]` Waveform & Output Switcher | `PluginAudioWaveform`, `PluginAudioOutput` | 2 | Merged in `#61`. Establishes the Process Tap pattern (`ProcessTap.swift`, `SampleRing.swift`, `macOS/CoreAudioProcessTap.swift`) that `#46` reuses; no shared module yet. No real tap has been run. |
| `#30` | `[PLG-DEV-05]` AI Quota Tracker | `PluginAIQuota` | 2 | Merged in `#60`. Uses `PluginKeychain`. Closes the Dev Hub epic, with 3 of the 5 providers: Copilot, Claude API organizations and Codex. Cursor and Gemini have no legitimate source. Not tried with real accounts. |
| `#37` | `[PLG-COMM-01]` Bluetooth Battery | `PluginBluetoothBattery` | 2 | Merged in `#59`. Uses `PluginPermission.bluetooth` (from Wave 0.5). AirPods show no level (public API only). Not tried with real accessories. |
| `#44` | `[PLG-SYS-02]` System Monitor & Hardware Alerts | `PluginSystemMonitor`, `PluginHardwareAlerts` | 2 | Merged in `#62`. Hardware Alerts detects a weak charger and a USB link slower than the model's best seen; Thunderbolt and a first slow connection are not detectable. Not tried with a real charger or USB device. |
| `#26` | `[PLG-PROD-03]` Bookmarks | `PluginBookmarks` | 3 | Merged in `#75`. Four static AppleScripts, validated URLs, JSON library; its Command Palette commands are the contract for `#33`. Not tried with real browsers; no Reminders integration. |
| `#27` | `[PLG-PROD-01]` Tasks & Weekly Planner | `PluginTasksPlanner` | 3 | Merged in `#76`. SwiftData store behind `TaskStore`, calendar read-only after Connect Calendar, `TaskCapture` entry point for `#33`. Not tried with a real calendar. |
| `#31` | `[PLG-FILE-02]` Downloads Activity | `PluginDownloadsActivity` | 3 | Merged in `#73`. Watches `~/Downloads` after Connect; adds `NSDownloadsFolderUsageDescription`. Not tried with real browser downloads. |
| `#34` | `[PLG-COMM-04]` Compact Weather | `PluginWeather` | 3 | Merged in `#74`. Open-Meteo, rounded coordinates, 30-minute refresh while visible; adds the location entitlement. No real request or location fix was made. |
| `#28` | `[PLG-UTIL-01]` Offline File Converter | `PluginFileConverter` | 4 | Merged in `#80`. Narrow `FileDropOffer` (19 extensions, at most 10 files), `LocalOutputWorkspace` and `FFmpegRunner` (no shell, process group, `waitid(WNOWAIT)`), optional user-chosen `ffmpeg` for MP3. No permission. Not tried with a real drag, `ffmpeg` or HEIC and WebP encoders. |
| `#35` | `[PLG-UTIL-03]` Color Picker/QR, Translate & Shortcuts | `PluginColorPickerQR`, `PluginTranslate`, `PluginShortcuts` | 4 | Merged in `#81`. `PluginColorPickerQR` asks for `.screenRecording` only for the QR scan; `PluginTranslate` uses installed language packs only and never downloads; `PluginShortcuts` runs `/usr/bin/shortcuts` without a shell. No SDK or Info.plist change. Not tried with a real eyedropper, language pack or shortcut. |
| `#38` | `[PLG-UTIL-02]` Notch Terminal & Quick Calc | `PluginNotchTerminal`, `PluginQuickCalc` | 4 | Merged in `#83`. `PluginNotchTerminal` (direct argv, opt-in shell, 0600 history; reviewed twice, the first review failed on a PID-reuse race) and `PluginQuickCalc` (own parser; opt-in manual currency refresh from `api.frankfurter.dev` `/v2/rates`). No permission. Not tried in a real panel (focus, IME). |
| `#46` | `[PLG-SYS-03]` Per-App Audio & Equalizer | `PluginPerAppAudio`, `PluginEqualizer` | 4 | Merged in `#82`. `PluginPerAppAudio` and `PluginEqualizer`, each with its own Process Tap backend (no shared module), `PluginEqualizer` depends on `PluginMediaCore`; the two exclude each other's taps through `NotificationCenter`. `NSAudioCaptureUsageDescription` names Audio Waveform, Per-App Audio, and Equalizer. No real tap has been run. |
| `#33` | `[PLG-VOICE-01]` Offline Voice Capture (PL + EN) | `PluginVoiceCapture` | 5 | Merged in `#84`. On-device Apple Speech or the user's `whisper.cpp`, Foundation Models or rule-based intents, mandatory confirmation for calendar, bookmark and Keep Awake; the dispatcher lives in `BuiltInPlugins.swift`; adds the `audio-input` entitlement. Not tried with a real microphone, model, Reminders or Calendar. |
| `#36` | `[PLG-COMM-03]` Teleprompter | `PluginTeleprompter` | 5 | Merged in `#87`. Anchored-fraction playback, one sleeping task, optional window under the camera that is always `sharingType = .none` (the script inside the notch follows *Hide from screen capture*). No permission. Not tried on a notch Mac or over screen sharing. |
| `#40` | `[PLG-UTIL-04]` LAN File Share (QR) | `PluginLANShare` | 5 | Merged in `#86`. Temporary token-gated HTTP server strictly on one private RFC 1918 IPv4 address (no fallback to non-private addresses) after a drop; **disabled by default** because it serves files off the Mac; adds to `NSLocalNetworkUsageDescription`. Takes `anything`, one file, with `requiresChooser = true` so a drop always requires explicit chooser tile confirmation. Not tried on a real network. |
| `#45` | `[PLG-SYS-04]` Cleaning Lock, Eye Break, Snapping & Cloud | `PluginCleaningLock`, `PluginEyeBreak`, `PluginWindowSnapping`, `PluginCloudUpload` | 5 | Merged in `#85`. `PluginCleaningLock` (5× Esc failsafe, hard-capped timeout, fails open), `PluginEyeBreak`, `PluginWindowSnapping` (Accessibility, drag-to-top off by default) and `PluginCloudUpload` (one file, 43 extensions, Keychain token, pinned HTTPS hosts; `PluginKeychain` dependency). Nothing was tried against the real system or a real account. |
| `#39` | `[PLG-COMM-02]` Notifications (+ Inline Reply Spike) | `PluginNotifications` | 6 | Merged in `#93`. Spike `docs/spikes/notifications-inline-reply.md`: **NO-GO** for NC DB/FDA/default Accessibility scraping and third-party inline replies; **GO** for ingestor-fed queue (`NoOpNotificationIngestor` default) and separate `PLG-COM-03`. Per-app allow/deny filters, Focus Filters, Unicode `Cc`/`Cf`/bidi sanitization. |
| `#42` | `[PLG-COMM-05]` Lock Screen Widgets (Spike) | RFC / Spike doc | 6 | Closed in `#91`. **NO-GO** via public APIs on macOS 26/27 (`docs/spikes/lock-screen-widgets.md`); no dummy plugin added. |
| `#41` | `[DIST-03]` Public `NotchPluginSDK` & External Plugins | `NotchPluginSDK`, `NotchCore/ExternalPlugins`, `Examples/SampleExternalPlugin` | 7 | Merged in `#94`. `NotchPluginSDKVersion` (`1.0.0`) + DocC, out-of-process `.notchplugin` loader with SHA-256 trust pinning, `reservedIDs`, pre-spawn `O_NOFOLLOW` verification, bounded `EventDispatcher`, *Settings › Plugins* approval dialog, and `docs/EXTERNAL_PLUGINS.md`. |
| `#43` | `[DIST-02]` Optional Developer ID Signing & Notarization | Release workflow / `Scripts/` / `README.md` | 7 | Merged in `#92`. Conditional 6-secret signing/notarization in `release.yml`, fail-fast validator, post-staple `.sha256`/EdDSA/cask ordering, and macOS 26/27 Gatekeeper docs in `README.md`. Not yet run against real Apple credentials. |

---

## Key Architectural Sequencing Notes

1. **Multi-plugin `FileDropReceiver` routing (built before Wave 4, used by Waves 4 and 5):** `#28`
   (`PluginFileConverter`), `#40` (`PluginLANShare`) and `#45` (`PluginCloudUpload`) joined
   `PluginFileShelf` and `PluginClipboardOCR` as receivers. Each declares a `FileDropOffer` (tile title
   and icon, accepted name extensions, maximum number of files, and optional `requiresChooser`). A plugin
   is offered a drop only if it takes every file; otherwise the open tab or sole match takes it unless
   `requiresChooser` is set, in which case (or when several qualify) the notch shows a tile for each
   and the files go to the tile they are dropped on (see ARCHITECTURE §5 and §24). Consequences seen in
   the offers: a single PDF now qualifies for three tiles and a PNG for four (five with LAN Share on),
   so the chooser is the normal case; `#40` declared `anything` (one file) and `#45` 43 extensions
   (one file), and both set `requiresChooser = true` so drops on their open tab or as sole match still
   require explicit tile confirmation. LAN Share also stays off by default.
2. **Core Audio Process Tap sequencing (`#25` → `#46`):** Land `PluginAudioWaveform` (`#25`) in
   Wave 2 to validate macOS 26+ Process Tap setup, suspension, and teardown before building
   `PluginPerAppAudio` and `PluginEqualizer` (`#46`) in Wave 4. Done, but each of the three plugins
   carries its own backend; a shared tap module is an open decision (ARCHITECTURE §27), and none of
   them has run a real tap.
3. **Shared `PluginKeychain`:** Non-DevHub plugins (`#30 PluginAIQuota`, `#45 PluginCloudUpload`, and
   future `SpotifyTokenStore`) import `PluginKeychain` directly rather than `DevHubCore`. Neither
   `NotchCore` nor `NotchPluginSDK` may ever depend on `PluginKeychain` or import `Security`.
4. **Merge order inside a wave:** Wave 0 was merged sequentially after Wave 0.5 Prep landed, each
   branch by merging `main` into it. Wave 0 and Wave 2 PRs needed a hand-made conflict resolution in
   `Package.swift` and `AppDelegate.swift` every time, so the wave-closing PR of Wave 2 removed the
   cause: `Package.swift` discovers `Sources/Plugin*` by itself, and `BuiltInPlugins.swift` registers
   the plugins in four groups. That was not enough for Waves 4 and 5: nine merges of `main` into a
   branch still conflicted in `BuiltInPlugins.swift` (an `import` and a registration line at the end
   of a group, always additive) and one in `Package.swift` (`pluginDependencies`). Keep every line
   when resolving, run `swift build` after each merge (a dropped import fails to compile; a dropped
   registration silently removes the plugin), and merge a wave's PRs one at a time. Still check `main`
   locally after each merge while CI is unavailable.

---

## Orchestrator Rules

1. **Concurrency limit:** Run at most **3–4 parallel top-level threads** per wave.
2. **One issue = one fresh worktree from `origin/main`:** Never retarget an existing task thread to a
   different issue.
3. **Always cite the issue number:** Pass `gh issue view <N>` explicitly in the prompt instead of
   relying on `PLG-*` labels alone.
4. **Minimize merge conflicts inside a wave:** Feature PRs edit only their own `Sources/Plugin*`,
   `Tests/NotchCoreTests/<Plugin>/`, one registration line in `Sources/NotchHubApp/BuiltInPlugins.swift`
   and, only when the plugin needs a dependency beyond the SDK, one line in `pluginDependencies` in
   `Package.swift`. Demo data, screenshots and the docs (`DemoHub.swift`, `DemoUtilities.swift`, `ReadmeScreenshots.swift`,
   `README.md`, `BACKLOG.md`, `ARCHITECTURE.md`, this plan) are updated once, in the PR that closes the
   wave. A plugin that sends the user's files or data out of the Mac is off by default, or does nothing
   until the user configured it, and its PR says exactly what leaves (README, *What leaves your Mac*).
5. **Multi-plugin issues (`#44`, `#25`, `#35`, `#38`, `#45`, `#46`):** Define contracts and module
   scaffolding first, spawn one lightweight subagent per plugin module in isolated worktrees, then
   wire integration and run full verification in the parent thread.
6. **Quality gate before merge:** Every PR must pass:
   - `swift format lint --strict --recursive Sources Tests Package.swift`
   - `swift build -Xswiftc -warnings-as-errors`
   - `swift test -Xswiftc -warnings-as-errors`
   - CI on macOS 26 and macOS 27
   - Independent second-model code & security review (`VERDICT: PASS`)
   - PR description and GitHub comments in English with `**Author:** @p4cino`.

---

## Hardware verification checklist

Everything below ran only against fakes. Try it on a real Mac (a MacBook with a notch for the geometry
and the Teleprompter), with a build from `Scripts/build-app.sh`, and write what fails as an issue.
Rebuilding an ad-hoc app can invalidate a macOS permission, so grant it again before concluding that a
feature is broken. Items marked **first** are the ones most likely to fail or to do harm, so try them
first.

| Area | Try | Expect |
| --- | --- | --- |
| **First** Cleaning Lock (`#45`) | Set the timeout to 30 s, then press *Start Cleaning Lock* and grant Accessibility. Type, click and use the trackpad. Press Esc five times fast. Start again and wait out the timeout. Start again and sleep the display, lock the screen, unplug a display. Focus a password field in another app and start | Keyboard and mouse are blocked and the overlay counts down on every display; five Esc, the timeout, sleep, screen lock and a display change each unlock; Secure Event Input makes it fail open before an overlay shows. Keep another way into the Mac (SSH, a second Mac) for the first try |
| **First** Audio taps and EQ (`#25`, `#46`) | Press *Connect* in Waveform, Per-App Audio and Equalizer, and grant *System Audio Recording*. Play audio in two apps. Set one to 40%, mute the other, reset, quit one. Switch the output in System Settings; sleep and wake. Quit the app or disable the plugin | The prompt appears once per plugin; the volume and mute are heard and the original never plays twice; taps vanish on reset and quit; no `dev.notchhub.*` aggregate device is left in Audio MIDI Setup; no crash or silence after a route change |
| **First** Headsets (`#46`) | Make a Bluetooth or USB headset with a microphone the default output, then open Per-App Audio and the Equalizer | Both refuse with the unsupported-output message and the microphone indicator never lights |
| Equalizer | A/B *Flat* against the plugin off; *Bass Boost* on a track; bind a preset to Spotify and another to Apple Music and switch; start a FaceTime or Zoom call and end it; run it together with Per-App Audio | *Flat* is indistinguishable from off; presets are audible; the binding follows the player; the equalizer steps aside during the call and returns; no double processing or feedback with Per-App Audio |
| Window Snapping (`#45`) | Snap in Finder, Safari, Terminal and an Electron app on one and on two displays, with the Dock on each side; snap a minimized and a full-screen window; turn *Drag to top* on and drag a window to the top edge | Accessibility is asked at the first snap; windows land exactly in the zone with no gap; minimized and full-screen windows are refused with a message; drag-to-top snaps and stays off until enabled |
| Terminal (`#38`) | Press *Run Command…* and type, including Polish letters and an IME; run `ls`, a long output, `sleep 100` and press Stop; toggle Shell Mode and re-run a pinned command; disable the plugin while a command runs; share the screen | The panel takes keyboard focus and input; output is capped and clean; Stop ends the process group (check `pgrep`); a pinned command refuses to run in the other mode; disabling kills the command; the panel is hidden from the shared screen; `history.json` is 0600 in a 0700 folder |
| Voice Capture (`#33`) | Grant microphone and speech recognition. Say one sentence of each kind in Polish and in English: task, note, reminder, calendar event, timer, bookmark, Keep Awake. Turn Wi-Fi off and repeat. Point to a real `whisper-cli` (its resolved Cellar path) and a `.bin` model. Turn on ⌥ Space | Reminders and Calendar prompts appear on the first reminder and event; calendar event, bookmark and Keep Awake wait for *Confirm*; it works offline, or says that the on-device model is missing and never uses the network; the temporary WAV is gone after each run; the new reminder and event really exist; ⌥ Space does not collide with Spotlight or the input source switch |
| LAN Share (`#40`) | Turn the plugin on in Settings. Drop a PDF, allow the Local Network and firewall prompts, scan the QR code with a phone on the same Wi-Fi, and download. Try a second download, the timeout, *Stop*, and a denied prompt. Check `lsof -i` for the listening address; try the link over loopback and from another interface; send the link to an iPhone Messages preview | The file downloads with its name; the share ends after the first download or the timeout; a denied prompt shows a failure instead of *Starting…*; `lsof -i` shows the address that was chosen (it should be a private Wi-Fi or Ethernet address) and that the port is bound to it only; a link previewer does not use up the single download (known risk) |
| File drops (`#28`, `#40`, `#45`) | Drag from Finder onto the notch: one PNG, one PDF, three HEIC files, a folder, a mix of types. Repeat with the Cloud Upload and then the LAN Share tab open | The chooser lists exactly the plugins that take every file, tiles accept the drop, a drop elsewhere is refused; Cloud Upload and LAN Share still show the chooser because they set `requiresChooser` |
| File Converter (`#28`) | Convert HEIC to JPG, MOV to MP4, a GIF, PDF to TXT and a Markdown file to PDF; choose a real `ffmpeg` and convert to MP3; cancel a long video; drag the result into Finder and Mail; *Clear* | Outputs open correctly; MP3 needs `ffmpeg` and says so; cancel kills `ffmpeg` (`pgrep`); *Clear* and disabling delete the temporary folder |
| Cloud Upload (`#45`) | Create a Google Drive and a Dropbox access token, paste each, accept the Keychain prompt, drop a PDF; try an expired token, a file over 100 MiB and a revoked token | The upload completes and the link opens; the errors are readable and never show the token; no request is made before a drop |
| Translate (`#35`) | Install the English and Polish packs in *System Settings › General › Language & Region › Translation Languages*, translate with Wi-Fi off; remove a pack and try again; look up a word | Offline translation works; a missing pack gives the message and no download or sheet; the dictionary shows the system dictionary |
| Color Picker and QR (`#35`) | Pick colors on a P3 and an sRGB area; press *Scan QR on Screen*, grant Screen Recording, scan a QR code on a second display and on a 5K display; scan a code with a non-http link | Colors are right; the QR prompt appears at the first scan; a non-http or credential link is shown but cannot be opened |
| Shortcuts (`#35`) | Refresh the list, pin three, run one with output and one that you cancel | The real list appears; the pinned ones run from the notch and the palette; cancel ends the process |
| Quick Calc (`#38`) | Turn on manual refresh and press *Refresh* | One request to `api.frankfurter.dev` (`/v2/rates`), rates change, and nothing is requested before |
| Eye Break (`#45`) | Let a break come due; start a FaceTime call; lock the screen; sleep | A countdown and the *Skip* pill; the timer pauses for the call, the lock and sleep and resumes after |
| Teleprompter (`#36`) | On a Mac with a notch: write a script in *Settings › Plugins*, play it, hover, collapse the notch, open the window under the camera; share the screen in Zoom or Meet, and record with QuickTime; turn *Hide from screen capture* on and off | The script sits right under the camera and scrolls smoothly at 60 and 120 Hz; it holds when hovered and when the notch collapses, a moment after the animation starts; the window under the camera is never in the shared screen or recording; the in-notch script is visible there unless the setting is on |
| Notch layout | Open every new plugin tab on a notch Mac and on an external display | Each view fits the expanded notch (`608 × 192 pt`); Notch Terminal, Quick Calc, File Converter, Color Picker & QR and Notifications scroll vertically with pinned header/footer |
| Notifications (`#39`) | Open the Notifications tab and *Settings › Plugins › Notifications*; toggle a Focus filter hiding Communication plugins | Empty state explains macOS's public-API limit honestly with no permission prompt; Focus hides the tab and suppresses any future Live Activity |
| External Plugins (`#41`) | Run `Examples/SampleExternalPlugin/build.sh`, install the bundle into `~/Library/Application Support/NotchHub/ExternalPlugins`, click *Rescan* in *Settings › Plugins*, approve *Trust & Enable…*, then rebuild the binary and rescan | Disabled and untrusted until approved; dialog shows SDK version, sanitized path, permissions and SHA-256 prefix; rebuilt binary invalidates and disables trust automatically |

## Wave Thread Prompts

The prompts live in [`docs/prompts/`](prompts/): [`common.md`](prompts/common.md) is the block every
thread gets, and one file per wave holds the task of each issue ([`wave-3.md`](prompts/wave-3.md),
[`wave-6.md`](prompts/wave-6.md) covering Waves 6–7 and `#66`–`#71`). Update `common.md` with what
the last wave taught before writing the next one.

---

## Competitive Review (26 Dec 2026)

Checked against an article that compares seven notch apps (Droppy, Alcove, NotchNook, Vorssaint,
DynamicLake, Notchy, The Boring Notch). The article is written by the author of one of them, so the
descriptions of the others and the facts about new hardware are unverified. Most of the features it
lists are done or planned. What is not:

| Gap | Where it is tracked | Proposed handling |
| --- | --- | --- |
| No release exists; competitors advertise a signed and notarized build | `DIST-02` (`#43`, Wave 7) | Optional signing/notarization workflow is merged (`#92`); configure the 6 secrets and publish a first tag. |
| Launcher: search apps, files and settings, snippets, from one shortcut | `PLG-UTIL-09` (`#68`), with `CORE-07` and `PLG-UTIL-08` | Needs the global shortcut first. |
| Apple's camera island on the new MacBook Pro | `CORE-12` (`#66`) (spike) | **Wait for hardware / Defer** ([`docs/spikes/camera-island-geometry.md`](spikes/camera-island-geometry.md)): available `Mac17,8` is a standard Liquid Retina XDR notch Mac and `MacOSX.sdk 27.3` adds no cutout/island API beyond `safeAreaInsets` / `auxiliaryTop*Area`; keep `#66` open pending real hardware. |
| Settings per display | `CORE-13` (`#67`) | Low priority. |
| iPhone and Android companion | `PLG-COM-08` (`#71`) (spike) | `#40` is merged, so it can start. |
| "Playing Next" queue | `PLG-MEDIA-08` (`#69`) | After `PLG-MEDIA-03`. |
| Music visualizer in the compact notch | `PLG-MEDIA-09` (`#70`) (spike done) | **Scoped GO** ([`docs/spikes/compact-music-visualizer.md`](spikes/compact-music-visualizer.md)): Option 2 (`NotchPluginSDK 1.1.0` `.audioVisualizer` + lock-free `AudioLevelSink`) with mandatory `CALayer` renderer (`0.901%` live 20 Hz w/ 48 kHz ring, `0.007%` decorative; SwiftUI `TimelineView`/`Canvas` rejected at `3.972%–9.517%`). Zero production code yet; follow-up PR pending. |

Not goals: Intel Macs and macOS older than 26 (several competitors support them). The issues are `#66`–`#71`.
