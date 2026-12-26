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
- **Wave 4 (next) — Offline Utilities & Audio DSP:** `#46`, `#28`, `#38`, `#35`
- **Wave 5 — Voice Capture, Local Sharing, Teleprompter & Wellbeing:** `#33`, `#40`, `#36`, `#45`
- **Wave 6 — High-Risk Spikes (Go / No-Go RFCs):** `#39`, `#42`
- **Wave 7 — Public SDK, Signing & Notarization:** `#41`, `#43`

**Status (26 Dec 2026):** Waves 0, 0.5, 1, 2 and 3 are merged (`#48`–`#76`; the PRs that close Waves 2
and 3 also add the screenshots and the docs). GitHub Actions do not start (the account's billing
blocks them), so every merge so far was verified locally with the three commands of the quality gate
below. Fix the billing before relying on CI again. Open: nothing of Waves 2 and 3 has met real
hardware, a real browser or a real account (see the notes in the table), and the file-drop chooser
(note 1 below) has not been tried with a real drag.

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
| `#28` | `[PLG-UTIL-01]` Offline File Converter | `PluginFileConverter` | 4 | Adopts `FileDropReceiver` with a narrow `FileDropOffer`, not "anything" (routing is built: note 1 below). |
| `#35` | `[PLG-UTIL-03]` Color Picker/QR, Translate & Shortcuts | `PluginColorPickerQR`, `PluginTranslate`, `PluginShortcuts` | 4 | Uses `PluginPermission.screenRecording`. 3 independent subagents in 1 thread. |
| `#38` | `[PLG-UTIL-02]` Notch Terminal & Quick Calc | `PluginNotchTerminal`, `PluginQuickCalc` | 4 | Strict security review required for `PluginNotchTerminal` process execution. |
| `#46` | `[PLG-SYS-03]` Per-App Audio & Equalizer | `PluginPerAppAudio`, `PluginEqualizer` | 4 | Reuses Process Tap pattern from `#25` and active-call detection from `#22`. |
| `#33` | `[PLG-VOICE-01]` Offline Voice Capture (PL + EN) | `PluginVoiceCapture` | 5 | Run on a strong model. Integrates with `KeepAwake`, `Timers`, `Calendar`, `TasksPlanner`, `Bookmarks`. |
| `#36` | `[PLG-COMM-03]` Teleprompter | `PluginTeleprompter` | 5 | Respects `NSPanel.sharingType = .none`. |
| `#40` | `[PLG-UTIL-04]` LAN File Share (QR) | `PluginLANShare` | 5 | Uses `PluginPermission.localNetwork`. Strict HTTP/token/path-traversal review. |
| `#45` | `[PLG-SYS-04]` Cleaning Lock, Eye Break, Snapping & Cloud | `PluginCleaningLock`, `PluginEyeBreak`, `PluginWindowSnapping`, `PluginCloudUpload` | 5 | 4 subagents in isolated worktrees. Critical review of `5× Esc` failsafe & `PluginKeychain` OAuth. |
| `#39` | `[PLG-COMM-02]` Notifications (+ Inline Reply Spike) | `PluginNotifications` | 6 | Depends on `#24`. Spike `PLG-COMM-02b` must confirm public API boundaries first. |
| `#42` | `[PLG-COMM-05]` Lock Screen Widgets (Spike) | RFC / Spike doc | 6 | Technical feasibility + Go / No-Go recommendation only; no SIP weakening. |
| `#41` | `[DIST-03]` Public `NotchPluginSDK` & External Plugins | `NotchPluginSDK`, XPC loader | 7 | Stabilize after ~30 built-in plugins have validated the SDK contract. |
| `#43` | `[DIST-02]` Optional Developer ID Signing & Notarization | Release workflow / `README.md` | 7 | Depends on `#47`. |

---

## Key Architectural Sequencing Notes

1. **Multi-plugin `FileDropReceiver` routing (decided and built before Wave 4):** `#28`
   (`PluginFileConverter`), `#40` (`PluginLANShare`) and `#45` (`PluginCloudUpload`) will join
   `PluginFileShelf` and `PluginClipboardOCR` as receivers. Each declares a `FileDropOffer` (tile title
   and icon, accepted name extensions, maximum number of files). A plugin is offered a drop only if it
   takes every file; the open tab keeps the drop; one qualifying plugin gets it; several make the
   notch show a tile for each, and the files go to the tile they are dropped on (see ARCHITECTURE §5).
   A new receiver must declare an offer that is as narrow as its real input; `#28` must not take
   `anything`.
2. **Core Audio Process Tap sequencing (`#25` → `#46`):** Land `PluginAudioWaveform` (`#25`) in
   Wave 2 to validate macOS 26+ Process Tap setup, suspension, and teardown before building
   `PluginPerAppAudio` and `PluginEqualizer` (`#46`) in Wave 4.
3. **Shared `PluginKeychain`:** Non-DevHub plugins (`#30 PluginAIQuota`, `#45 PluginCloudUpload`, and
   future `SpotifyTokenStore`) import `PluginKeychain` directly rather than `DevHubCore`. Neither
   `NotchCore` nor `NotchPluginSDK` may ever depend on `PluginKeychain` or import `Security`.
4. **Merge order inside a wave:** Wave 0 was merged sequentially after Wave 0.5 Prep landed, each
   branch by merging `main` into it. Wave 0 and Wave 2 PRs needed a hand-made conflict resolution in
   `Package.swift` and `AppDelegate.swift` every time, so the wave-closing PR of Wave 2 removed the
   cause: `Package.swift` discovers `Sources/Plugin*` by itself, and `BuiltInPlugins.swift` registers
   the plugins in four groups. Still check `main` locally after each merge while CI is unavailable.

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
   `Package.swift`. Demo data, screenshots and the docs (`DemoHub.swift`, `ReadmeScreenshots.swift`,
   `README.md`, `BACKLOG.md`, `ARCHITECTURE.md`, this plan) are updated once, in the PR that closes the
   wave.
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

## Wave Thread Prompts

The prompts live in [`docs/prompts/`](prompts/): [`common.md`](prompts/common.md) is the block every
thread gets, and one file per wave holds the task of each issue (today
[`wave-3.md`](prompts/wave-3.md)). Update `common.md` with what the last wave taught before writing
the next one.

---

## Competitive Review (26 Dec 2026)

Checked against an article that compares seven notch apps (Droppy, Alcove, NotchNook, Vorssaint,
DynamicLake, Notchy, The Boring Notch). The article is written by the author of one of them, so the
descriptions of the others and the facts about new hardware are unverified. Most of the features it
lists are done or planned. What is not:

| Gap | Where it is tracked | Proposed handling |
| --- | --- | --- |
| No release exists; competitors advertise a signed and notarized build | `DIST-02` (`#43`, Wave 7) | Move `#43` ahead of the first release (before Wave 5), and publish a first tag. The most visible gap. |
| Launcher: search apps, files and settings, snippets, from one shortcut | `PLG-UTIL-09` (`#68`), with `CORE-07` and `PLG-UTIL-08` | Needs the global shortcut first. |
| Apple's camera island on the new MacBook Pro | `CORE-12` (`#66`) (spike) | Verify the hardware and its API before any design. |
| Settings per display | `CORE-13` (`#67`) | Low priority. |
| iPhone and Android companion | `PLG-COM-08` (`#71`) (spike) | After `#40`. |
| "Playing Next" queue | `PLG-MEDIA-08` (`#69`) | After `PLG-MEDIA-03`. |
| Music visualizer in the compact notch | `PLG-MEDIA-09` (`#70`) (spike) | Needs an SDK decision; the waveform stays expanded-only until then. |

Not goals: Intel Macs and macOS older than 26 (several competitors support them). The issues are `#66`–`#71`.
