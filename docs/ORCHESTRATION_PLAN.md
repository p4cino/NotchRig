# Orchestration Plan (Waves 0–7)

> **Authoritative scope & IDs:** Open GitHub Issues (`#20`–`#47`) are the single source of truth for
> task IDs, module names, and acceptance criteria. Several legacy `PLG-*` labels in `BACKLOG.md`
> diverged from the issue titles (for example, `PLG-DEV-04` is OpenSpec in `BACKLOG.md` but
> `PluginGitPRMonitor` in issue `#23`). Always invoke `gh issue view <N>` before planning or coding.

---

## Wave Overview

- **Wave 0 (in flight):** `#20`, `#21`, `#22`, `#23`
- **Wave 0.5 Prep (this PR):** lint baseline cleanup, new `PluginPermission` cases (`.bluetooth`,
  `.downloadsFolder`, `.localNetwork`, `.location`, `.screenRecording`), shared `PluginKeychain`
  module extracted from `DevHubCore`, and this orchestration roadmap.
- **Wave 1 — Core, Media & `.app` Bundle:** `#24`, `#32`, `#29`, `#47`
- **Wave 2 — System, Hardware, Core Audio (stage 1) & Dev Hub Quota:** `#44`, `#25`, `#37`, `#30`
- **Wave 3 — Productivity & Daily Workflow:** `#27`, `#26`, `#31`, `#34`
- **Wave 4 — Offline Utilities & Audio DSP:** `#46`, `#28`, `#38`, `#35`
- **Wave 5 — Voice Capture, Local Sharing, Teleprompter & Wellbeing:** `#33`, `#40`, `#36`, `#45`
- **Wave 6 — High-Risk Spikes (Go / No-Go RFCs):** `#39`, `#42`
- **Wave 7 — Public SDK, Signing & Notarization:** `#41`, `#43`

---

## Complete Issue Mapping (`#20`–`#47`)

| Issue | Title / ID | Modules | Wave | Key Dependencies / Notes |
| --- | --- | --- | --- | --- |
| `#20` | `[PLG-SYS-01]` System Utility Trio | `PluginSystemHUD`, `PluginKeepAwake`, `PluginBattery` | 0 | In flight (`t3/plg-sys-01-notch-plugin`). |
| `#21` | `[PLG-PROD-02]` Clipboard & OCR | `PluginClipboardOCR` | 0 | In flight (retargeted inside `t3/plg-sys-02-notch-plugin-module` after run 1 stopped). |
| `#22` | `[PLG-CALL-01]` Camera & Mic Mute | `PluginCameraMirror`, `PluginMicMute` | 0 | In flight (`t3/plg-call-01-notch-plugin`); establishes call-state patterns used by `#46`. |
| `#23` | `[PLG-DEV-04]` PR & CI Monitor | `PluginGitPRMonitor` | 0 | In flight (`t3/plg-dev-04-notch-plugin`); uses `DevHubCore` (compatible via re-export). |
| `#24` | `[CORE-06]` Focus, Login & General Settings | `NotchCore` | 1 | Unlocks `#39`. Pairs cleanly with `.app` packaging from `#47` for App Intents / `SMAppService`. |
| `#29` | `[PLG-MEDIA-03]` Synced Live Lyrics | `PluginLyrics` | 1 | Builds on `MediaCoordinator`. Merge `#32` before `#29` if both touch `PluginMediaCore`. |
| `#32` | `[PLG-MEDIA-02b]` YouTube Music & Adapter | `PluginYouTubeMusic` | 1 | Adds new `MediaProvider` on `PluginMediaCore`. |
| `#47` | `[DIST-01]` `arm64` `.app`, `.dmg`, Cask & Sparkle | Release scripts / CI / App bundle | 1 | Required `.app` bundle + `Info.plist` + App Intents metadata to test `#24` & permissions; `.dmg`/Cask/Sparkle finalized in release pipeline. |
| `#25` | `[PLG-MEDIA-04]` Waveform & Output Switcher | `PluginAudioWaveform`, `PluginAudioOutput` | 2 | Establishes macOS 26+ Core Audio Process Tap pattern before `#46`. |
| `#30` | `[PLG-DEV-05]` AI Quota Tracker | `PluginAIQuota` | 2 | Uses `PluginKeychain`. Closes the Dev Hub epic. |
| `#37` | `[PLG-COMM-01]` Bluetooth Battery | `PluginBluetoothBattery` | 2 | Uses `PluginPermission.bluetooth` (from Wave 0.5). |
| `#44` | `[PLG-SYS-02]` System Monitor & Hardware Alerts | `PluginSystemMonitor`, `PluginHardwareAlerts` | 2 | **Not in Wave 0** (previous thread run switched to `#21`). Spawn 2 subagents inside 1 thread. |
| `#26` | `[PLG-PROD-03]` Bookmarks | `PluginBookmarks` | 3 | Static AppleScript browser adapters. Target of `#33` voice actions. |
| `#27` | `[PLG-PROD-01]` Tasks & Weekly Planner | `PluginTasksPlanner` | 3 | SwiftData + `EventKit`. Target of `#33` voice actions. |
| `#31` | `[PLG-FILE-02]` Downloads Activity | `PluginDownloadsActivity` | 3 | Uses `PluginPermission.downloadsFolder` (from Wave 0.5). |
| `#34` | `[PLG-COMM-04]` Compact Weather | `PluginWeather` | 3 | Open-Meteo + lazy `CoreLocation` (`PluginPermission.location` from Wave 0.5). |
| `#28` | `[PLG-UTIL-01]` Offline File Converter | `PluginFileConverter` | 4 | Adopts `FileDropReceiver` (see routing note below). |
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

1. **Multi-plugin `FileDropReceiver` routing (address in Wave 1):** Once `#21` (`PluginClipboardOCR`),
   `#28` (`PluginFileConverter`), `#40` (`PluginLANShare`), and `#45` (`PluginCloudUpload`) ship
   alongside `PluginFileShelf`, five active plugins can accept dropped files. Today `NotchHub`
   selects the open plugin if it accepts files, else the first active one (`PluginFileShelf`). Plan a
   chooser or priority routing design before Wave 4.
2. **Core Audio Process Tap sequencing (`#25` → `#46`):** Land `PluginAudioWaveform` (`#25`) in
   Wave 2 to validate macOS 26+ Process Tap setup, suspension, and teardown before building
   `PluginPerAppAudio` and `PluginEqualizer` (`#46`) in Wave 4.
3. **Shared `PluginKeychain`:** Non-DevHub plugins (`#30 PluginAIQuota`, `#45 PluginCloudUpload`, and
   future `SpotifyTokenStore`) import `PluginKeychain` directly rather than `DevHubCore`. Neither
   `NotchCore` nor `NotchPluginSDK` may ever depend on `PluginKeychain` or import `Security`.
4. **Wave 0 merge order:** Rebase and merge Wave 0 sequentially as `#22` → `#23` → `#20` → `#21`
   (after Wave 0.5 Prep lands on `main`).

---

## Orchestrator Rules

1. **Concurrency limit:** Run at most **3–4 parallel top-level threads** per wave.
2. **One issue = one fresh worktree from `origin/main`:** Never retarget an existing task thread to a
   different issue.
3. **Always cite the issue number:** Pass `gh issue view <N>` explicitly in the prompt instead of
   relying on `PLG-*` labels alone.
4. **Minimize merge conflicts inside a wave:** Feature PRs edit only their own `Sources/Plugin*`,
   `Tests/NotchCoreTests/*`, and minimal registration lines in `Package.swift` and
   `Sources/NotchHubApp/AppDelegate.swift`. Update `BACKLOG.md`, `ARCHITECTURE.md`, and `README.md`
   once when closing a wave.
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

## Reusable Wave Thread Prompt Template

```text
Implement GitHub Issue #<N> (run `gh issue view <N> --comments` first — the issue is authoritative
over any legacy PLG-* ID in BACKLOG.md).

Context:
- Read ARCHITECTURE.md, docs/ORCHESTRATION_PLAN.md, and relevant existing plugins for conventions.
- Work strictly on arm64 / macOS 26+ / Swift 6 (strict concurrency, ExistentialAny, warnings as errors, zero legacy #available fallbacks).
- Use `PluginKeychain` directly if the plugin stores secrets (do not import DevHubCore unless it is a Dev Hub plugin).
- Only touch your plugin module(s), your tests, and the minimal lines in Package.swift and Sources/NotchHubApp/AppDelegate.swift. Do not edit BACKLOG.md, ARCHITECTURE.md, or README.md unless required by the issue.

Quality & Lifecycle Requirements:
- Separate SPM module(s) implementing NotchPlugin (isEnabledByDefault = true), registered in AppDelegate.
- Zero idle polling and zero permission prompts in start() or when disabled.
- stop() synchronously releases observers, watchers, assertions, audio taps, listeners, and subprocesses.
- Unit tests covering state logic, start/stop lifecycle cleanup, disabled behavior, and edge cases.
- Multi-plugin issues: scaffold contracts first, delegate each module to a subagent in an isolated worktree, then integrate.

Verification before PR:
- `swift format lint --strict --recursive Sources Tests Package.swift`
- `swift build -Xswiftc -warnings-as-errors`
- `swift test -Xswiftc -warnings-as-errors`
- Independent second-model code & security review (`VERDICT: PASS`) before merge.
- PR title/body and GitHub comments in English, including `**Author:** @p4cino`.
```
