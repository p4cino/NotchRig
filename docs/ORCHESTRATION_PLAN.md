# Orchestration Plan (Waves 0–7 and the P2 batch)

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
- **P1 closing batch (done):** PRs `#102`–`#110` (`CORE-06`, `CORE-09`, `PLG-COM-01`, `PLG-TIME-02`, ...).
- **P2 batch (done in code, not verified on hardware):** PRs `#112`–`#126`, listed in
  [the P2 table below](#p2-batch-prs-112126). No wave number and no GitHub issue per item: these were
  backlog rows (`CORE-10`, `CORE-11`, `PLG-UTIL-07`, `PLG-SYS-04`, `PLG-DEV-07`, `PLG-WELL-01`,
  `PLG-MEDIA-03`, `PLG-UTIL-13`, `PLG-COM-02`, `PLG-VOICE-05`/`06`/`07`, `PLG-COM-03`) plus three
  hardening PRs (`#124`, `#125`, `#126`).

**Status (29 Dec 2026):** All of Waves 0, 0.5, 1, 2, 3, 4, 5, 6 and 7 are merged (`#48`–`#94`), as
are the P1 batch (`#102`–`#110`), the P2 batch (`#112`–`#126`), deterministic test hardening
(`#128`), UX & search polish (`#129`–`#133`), Wave 1 (`#134`–`#136`), Wave 2 (`#138`–`#145`), and
the [Architectural & Quality Overhaul (Items 1–11)](#architectural--quality-overhaul-items-111),
with 48 built-in plugins (**12** curated defaults / **9** fresh-install tabs; **15** when all 48 are
enabled via `PluginTabGroup`), full EN/PL localization across all **51** `Localizable.xcstrings`
catalogs, modular `Sources/NotchCore/macOS/Settings/`, and isolated out-of-process `.notchplugin`
support on `NotchPluginSDK 1.2.0` (backward-compatible with `1.0.0` and `1.1.0` bundles). Nothing
from the P2 batch, Wave 1, or the overhaul's macOS integrations has met a real account, device,
microphone, screen capture, live Music.app/YouTube Music queue, live Process Tap, or Mac Focus; the
open work is the [checklist below](#hardware-verification-checklist) and the
[open decisions](#open-decisions-after-the-p2-batch).
PR `#89` resolved live-Mac QA findings on `Mac17,8` / `macOS 27.3.1`; `LICENSE` (`AGPL-3.0-only`) and updated
`.github/workflows/ci.yml` (formatting lint, `-warnings-as-errors`, Linux job) are added in the
Wave 6–7 closing PR. Hosted GitHub Actions do not start (the account's billing blocks them), so
merges are verified locally via `Scripts/verify-local-ci.sh` (with opt-in
`.github/workflows/ci-self-hosted.yml` ready for a `[self-hosted, macOS, ARM64]` runner). Remaining
external/physical work: fix hosted CI billing or register a self-hosted runner, finish interactive
TCC/hardware checks on a signed/Hardened Runtime `.app`
([checklist below](#hardware-verification-checklist)), add optional signing secrets and
`SPARKLE_EDDSA_PRIVATE_KEY`, publish tag `v0.1.0`, and resolve the two remaining open
competitive-review issues (`#66` waiting for hardware, and `#71`). The review follow-ups are in `BACKLOG.md` (*Fale 4 i 5: otwarte uwagi z przeglądów* and
*P2: otwarte uwagi z przeglądów*). The README screenshots of the P2 plugins (Disks, Meeting Status,
Slack, Breaks, Spotify's *Playing Next*, Cloud Upload's not-connected state, Voice Capture's dictation,
Recognize Text, Launcher, Reminders) and of the onboarding window were added by the PR that closed the
batch, all from fakes.

---

## P2 batch (PRs `#112`–`#126`)

Status: ✅ code and tests merged; 🟡 not verified on real hardware or accounts (every row except `#124` is
🟡 for that reason; the column says what the PR changed). Details per item are in `BACKLOG.md`; the design is in
`ARCHITECTURE.md` §28.

| PR | Item | Modules | Notes |
| --- | --- | --- | --- |
| `#112` | `CORE-10` Focus Filter hides plugins | `NotchCore` | ✅ 🟡 Tab, palette commands and non-critical activities of hidden plugins; memory-only. Not tried in System Settings › Focus |
| `#113` | `CORE-11` first-run onboarding | `NotchCore`, `NotchRigApp` | ✅ 🟡 `deferActivation()`, presets, `onboardingStatus`. The window was only rendered in the screenshot harness (`onboarding.png`), never seen in a real first launch |
| `#114` | `PLG-UTIL-07` Recognize Text from Screen | `PluginClipboardOCR` | ✅ 🟡 Adds `.screenRecording`; nothing is saved or sent |
| `#115` | `PLG-SYS-04` Disks | `PluginDisks` (new) | ✅ 🟡 No permission, no polling, never forces an eject |
| `#116` | `PLG-DEV-07` custom agent templates | `PluginAIAgents`, `DevHubCore` | ✅ 🟡 `--` rule, first-run approval card; no real CLI run |
| `#117` | `PLG-WELL-01` movement reminders | `PluginEyeBreak` (now *Breaks*) | ✅ 🟡 One armed task; no system notification |
| `#118` | `PLG-MEDIA-03` Spotify queue, `PLG-MEDIA-08` shared model | `PluginSpotify`, `PluginMediaCore` | ✅ 🟡 OAuth PKCE with the user's Client ID, `MediaQueueProvider` |
| `#119` | `PLG-UTIL-13` Cloud Upload OAuth | `PluginCloudUpload`, `OAuthLoopback` (new) | ✅ 🟡 Google Drive and Dropbox; shared loopback listener |
| `#120` | `PLG-COM-02` Meeting Status | `PluginMeetingStatus` (new) | ✅ 🟡 Event-driven, no permission; camera KVO unverified |
| `#121` | `PLG-VOICE-06` insert dictation | `PluginVoiceCapture` | ✅ 🟡 Adds `.accessibility`; clipboard fallback off by default |
| `#122` | `PLG-VOICE-05` summary, `PLG-VOICE-07` hand-off | `PluginVoiceCapture`, app target | ✅ 🟡 Foundation Models and rule-based summary; *Send to Agent…* |
| `#123` | `PLG-COM-03` Slack | `PluginSlack` (new) | ✅ 🟡 User token in the Keychain; `search.messages` |
| `#124` | Hardening 3: Voice command keys | `VoiceCaptureWiring` (new), Timers, Keep Awake | ✅ Keys owned by target plugins, contract test per key |
| `#125` | Hardening 1: File Converter, Notch Terminal, process runners | `PluginFileConverter`, `PluginNotchTerminal`, `PluginShortcuts` | ✅ 🟡 Decompression-bomb limits, `-format_whitelist`, `waitid` rules; Glibc branches not compiled |
| `#126` | Hardening 2: Launcher symlinks, localizations, audio exclusion ordering | `PluginLauncher`, `PluginPerAppAudio`, `PluginMediaCore`, Info.plist | ✅ 🟡 Safari visible again; `CFBundleLocalizations`; exclusion contract test; not run with real Core Audio |

Hardening 2 (`#126`, merged before this table was finished) fixed the Launcher hiding Safari (symlinks
into the system app roots), declared `CFBundleLocalizations` (`en`, `pl`) and made Per-App Audio publish
the exclusion set once with one shared `AudioTapExclusionChannel`; it left the shared call detector and
the process-runner and Process Tap deduplication open. The deterministic timing-test fixes later
landed on `origin/main` in PR `#128` (`TestClock.wait`, `ChildProcessEvents`). Check `gh pr list`
before treating a leftover in `BACKLOG.md` as open.

---

## Post-P2 Hardening, UX Polish & Wave 1 (PRs `#128`–`#136`)

| PR | Item | Modules | Notes |
| --- | --- | --- | --- |
| `#128` | Deterministic timing & child-process tests | `Tests/NotchCoreTests` | ✅ Merged: `TestClock.wait`, `ChildProcessEvents` (`kqueue` + renamed PID file, no FIFO / `kill(pid, 0)` polling) |
| `#129` | Selected tab persistence & unified `.music` model | `NotchPluginSDK`, `NotchCore`, `PluginMediaCore`, media plugins | ✅ `PluginTabGroup`/`NotchTab`, `collapse()` preserves `selectedPlugin`, `.music` group for Spotify / Apple Music / YouTube Music |
| `#130` | Dynamic Island animations & tab-bar scroll fix | `NotchCore` | ✅ Single-contour `NotchShape`, asymmetric Dynamic Island springs, `ScrollPosition(id:anchor:)` in `PluginTabBar` |
| `#131` | Unified Music tab UI wiring | `NotchCore` | ✅ Wires `NotchRig.visibleTabs` / `.music` group into `NotchHostView` and `PluginTabBar` |
| `#132` | iOS Liquid Glass search morph & Command Palette | `NotchCore` | ✅ Hero morph (`matchedGeometryEffect("searchPill")`, spring `0.36/0.88`) and Command Palette overhaul |
| `#133` | Search bar animation clipping fix | `NotchCore` | ✅ Inset `SpecularSheenBorder` inside matched capsule, outer scale removed, `CommandPaletteView` / `ScrollView` clipped |
| `#134` | `PLG-SYS-02` Apple Silicon thermals & fans spike | Docs RFC | ✅ [`spikes/apple-silicon-thermals-fans.md`](spikes/apple-silicon-thermals-fans.md): **NO-GO** for undocumented die temps / fan RPM; **Scoped GO** for `ProcessInfo.thermalState`; live `Mac17,8` probe recorded |
| `#135` | `PLG-MEDIA-09` (`#70`) compact music visualizer | `NotchPluginSDK`, `NotchCore`, `PluginAudioWaveform` | ✅ 🟡 `NotchPluginSDK 1.1.0`, lock-free `AudioLevelSink`, `CALayer` `CompactVisualizerView`, `CompactVisualizerMode` default `.off` (`priority: .ambient`, `relevantContexts: []`) |
| `#136` | `PLG-MEDIA-08` (`#69`) Playing Next & click-to-skip | `PluginMediaCore`, `PluginAppleMusic`, `PluginYouTubeMusic` | ✅ 🟡 Closes `#69`. Apple Music (honest empty on shuffle, `apple-music-db:<int>`, cap `50`) and YouTube Music (single-call DOM queue, fallback clears); Spotify stays read-only |

---

## Wave 2 (PRs `#138`–`#145`)

| PR | Commit | Item | Modules | Notes |
| --- | --- | --- | --- | --- |
| `#138` | `b5c70c8` | `PLG-SYS-02` Scoped GO thermal state | `PluginSystemMonitor` | ✅ Event-driven `ProcessInfo.processInfo.thermalState` (`0%` idle polling, `thermalAlertEnabled` default `false`, `SamplingPolicy` untouched, `syncCommands()`, compact thermal footer with honest `"no °C or fan RPM"` disclosure) |
| `#139` | `210ff6c` | Track artwork thumbnail | `NotchPluginSDK`, `NotchCore`, `PluginMediaCore` | ✅ `LiveActivity.thumbnailData`, `LiveActivityIcon` `16 × 16 pt` off-main-actor decoder + LRU cache, `MediaCoordinator.loadActiveArtworkIfNeeded()` with zero retry-loop / zero Automation prompts |
| `#140` | `2ed6aec` | Tab-bar frame-0 scroll-edge fade | `NotchCore` | ✅ `ScrollOverflow.estimatedTabBar`, removed `.animation(..., value: overflow)`, `ScrollViewReader` active-tab snap on open |
| `#141` | `7dd948f` | Collapsible *Settings › Plugins* | `NotchCore` | ✅ `PluginSettingsExpansionState`, collapsible category `Section` cards, single-level per-plugin `DisclosureGroup`, *Expand All / Collapse All*, `"No matching plugins."`, EN/PL strings |
| `#142` | `1ba2dae` | Shared OAuth PKCE & SHA-256 | `OAuthLoopback`, `PluginCloudUpload`, `PluginSpotify` | ✅ Shared `OAuthPKCE`, FIPS 180-4 `OAuthSHA256`, and `OAuthEncoding` in `Sources/OAuthLoopback/OAuthPKCE.swift` |
| `#143` | `45df4fa` | `SDK-03` serverless Git community catalog | `NotchCore`, `Catalog/plugins.json`, `docs/COMMUNITY_CATALOG.md` | ✅ 🟡 `ExternalPluginCatalogLoader`, manual-only `ExternalPluginCatalogStore` + `URLSessionExternalPluginCatalogFetcher`, collapsed-by-default *Community Catalog* inside *Settings › Plugins › External Plugins* (live GitHub HTTPS fetch unverified) |
| `#144` | `df933c8` | Spoken focus timer duration | `PluginVoiceCapture`, `VoiceCaptureWiring`, `PluginTimers` | ✅ PL + EN, clamps `1...180`, never mutates saved `focusMinutes` |
| `#145` | `0a8660c` | Shared `ProcessSpawn` module | `ProcessSpawn` + 5 runners | ✅ `Sources/ProcessSpawn/ProcessGroupSpawn.swift` migrated across `ExternalPluginProcessRunner`, `FFmpegRunner`, `MacTerminalProcessRunner`, `ProcessShortcutsRunner`, `WhisperProcessRunner` |

---

## Architectural & Quality Overhaul (Items 1–11)

Follow-up refactor, hardening, curation, and localization pass building on Wave 2 (`#138`–`#145`):

| Item | Commit(s) | Scope | Modules | Notes |
| --- | --- | --- | --- | --- |
| 1 | `527e8e7` | Shared call detector | `CallActivityCore`, `PluginMeetingStatus`, `PluginEqualizer`, `PluginEyeBreak` | ✅ Extracted `CallActivityCore` with duplex headset/AirPods per-process input check and own-PID exclusion; never imported by `NotchCore`/`NotchPluginSDK` |
| 2 | `66fadca` | `O(1)` pointer path & `clickOnly` detach | `NotchCore` | ✅ `PluginRegistry` `indexByID` + `activeFileDropReceiverIDs`, cached `NotchWindowState` snapshot in `PresentationObserver`, `GlobalMovementMonitorPolicy` detaches `.mouseMoved` monitor in `clickOnly` + `.compact` |
| 3 | `e666ec5` | Calendar entitlement & single bundle sign | `Packaging/`, `Scripts/build-app.sh` | ✅ Added `com.apple.security.personal-information.calendars` (6 entitlement keys total), single ad-hoc `codesign` pass, automated entitlement assertion |
| 4 | `e666ec5` | Self-hosted & local CI gate | `.github/workflows/ci-self-hosted.yml`, `Scripts/verify-local-ci.sh` | ✅ 4-step local gate (format lint, build, tests, signed bundle + entitlement check) and opt-in `[self-hosted, macOS, ARM64]` workflow |
| 5 | `a1f8689`, `b5b612b`, `b6c4cc6`, `e489b7d`, `221291b`, `b90aef4` | Shared crypto, audio, media, process, input, HTTP & clock modules | `NotchSHA256`, `CoreAudioTapCore`, `PluginMediaCore`, `ProcessSpawn`, `MacInputPanelCore`, `NotchHTTP`, `NotchPluginSDK` | ✅ Removed 5× SHA-256, 3× Process Tap backends, internal media views/runner (`ScriptRunner`/`Subprocess`/`ScrubBar`/`ArtworkView` now `public`; `ManagedSubprocess.swift` + `BoundedLineSplitter.swift` moved to `ProcessSpawn`), 4× Carbon hotkey registrars & 9× floating panels, 12× HTTP `RedirectRefuser` clients, and 20× `*Clock` structs (`NotchClock`) |
| 6 | `c4667c2` | Curated defaults & tab grouping | `NotchPluginSDK`, `NotchCore`, plugins | ✅ 12 default-enabled plugins / 9 fresh-install tabs (15 when all 48 enabled); `PluginTabGroup` static presets + `showsMemberPicker` pill strip |
| 7 | `e666ec5` | `NotificationsPlugin` default & Focus wiring | `PluginNotifications`, `NotchRigApp` | ✅ `isEnabledByDefault: false`, `isFocusSuppressed` wired to `!hub.focusPolicy.allows(NotificationsPlugin.manifest)` in `BuiltInPlugins.swift` |
| 8 | `9e68358`–`983a53d` | Full EN/PL localization (51 catalogs) | `NotchPluginSDK`, `NotchCore`, `NotchRigApp`, `PluginMediaCore`, 48 plugins | ✅ Added `PluginStrings` helper; populated all 51 `Localizable.xcstrings` catalogs; `LocalizationCatalogTests` enforces non-empty EN/PL with matching placeholders; `build-app.sh` checks per-bundle compiled strings |
| 9 | `19eefa4` | Explicit `Package.swift` & 6-target test split | `Package.swift`, `Tests/` | ✅ Replaced `FileManager` directory scan with explicit `pluginNames`; split `NotchCoreTests` into `NotchTestSupport` + `DevHubTestSupport` + `NotchCoreTests` (zero built-in plugins linked), `MediaPluginTests`, `DevPluginTests`, `SystemPluginTests`, `UtilityPluginTests`, and `NotchIntegrationTests` with `PackageManifestCoverageTests` (3,626 tests in 338 suites) |
| 10 | `3b50fee` | Modular `Settings/` & SDK `1.2.0` | `NotchPluginSDK`, `NotchCore/macOS/Settings/`, `NotchCore/ExternalPlugins/` | ✅ Split `SettingsView.swift` into 5 files; upgraded to `NotchPluginSDK 1.2.0` declarative `setExpandedCard`, `registerSettings`, and `updateSetting` (backward-compatible with `1.0.0`/`1.1.0` `setExpandedText`) |
| 11 | `c7799e0` | Doc sync | `ARCHITECTURE.md`, `docs/ORCHESTRATION_PLAN.md` | ✅ Synced module table, persistence, SDK `1.2.0`, settings, packaging, localization, Voice Capture, OAuth/PKCE, Item 9, and known gaps |

**Still requires physical / external action:**
- **CI:** Restore GitHub Actions billing for hosted runners, or register a `[self-hosted, macOS, ARM64]` runner and set `ENABLE_SELF_HOSTED_CI=true` (local merges currently run `Scripts/verify-local-ci.sh`).
- **Signing & release:** Configure the 6 optional Developer ID signing secrets and `SPARKLE_EDDSA_PRIVATE_KEY`, then tag `v0.1.0`.
- **Interactive hardware checks:** Run the [checklist below](#hardware-verification-checklist) on a signed / Hardened Runtime `.app` on a physical MacBook (with notch, Core Audio headsets, Focus filters, Accessibility dictation, Screen OCR, OAuth accounts, and live players).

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
| `#46` | `[PLG-SYS-03]` Per-App Audio & Equalizer | `PluginPerAppAudio`, `PluginEqualizer` | 4 | Merged in `#82`. `PluginPerAppAudio` and `PluginEqualizer`, each with its own Process Tap backend (no shared module), `PluginEqualizer` depends on `PluginMediaCore` (and, since `#126`, so does `PluginPerAppAudio`, for the shared `AudioTapExclusionChannel`); the two exclude each other's taps through `NotificationCenter`. `NSAudioCaptureUsageDescription` names Audio Waveform, Per-App Audio, and Equalizer. No real tap has been run. |
| `#33` | `[PLG-VOICE-01]` Offline Voice Capture (PL + EN) | `PluginVoiceCapture` | 5 | Merged in `#84`. On-device Apple Speech or the user's `whisper.cpp`, Foundation Models or rule-based intents, mandatory confirmation for calendar, bookmark and Keep Awake; the dispatcher lives in `BuiltInPlugins.swift`; adds the `audio-input` entitlement. Not tried with a real microphone, model, Reminders or Calendar. |
| `#36` | `[PLG-COMM-03]` Teleprompter | `PluginTeleprompter` | 5 | Merged in `#87`. Anchored-fraction playback, one sleeping task, optional window under the camera that is always `sharingType = .none` (the script inside the notch follows *Hide from screen capture*). No permission. Not tried on a notch Mac or over screen sharing. |
| `#40` | `[PLG-UTIL-04]` LAN File Share (QR) | `PluginLANShare` | 5 | Merged in `#86`. Temporary token-gated HTTP server strictly on one private RFC 1918 IPv4 address (no fallback to non-private addresses) after a drop; **disabled by default** because it serves files off the Mac; adds to `NSLocalNetworkUsageDescription`. Takes `anything`, one file, with `requiresChooser = true` so a drop always requires explicit chooser tile confirmation. Not tried on a real network. |
| `#45` | `[PLG-SYS-04]` Cleaning Lock, Eye Break, Snapping & Cloud | `PluginCleaningLock`, `PluginEyeBreak`, `PluginWindowSnapping`, `PluginCloudUpload` | 5 | Merged in `#85`. `PluginCleaningLock` (5× Esc failsafe, hard-capped timeout, fails open), `PluginEyeBreak`, `PluginWindowSnapping` (Accessibility, drag-to-top off by default) and `PluginCloudUpload` (one file, 43 extensions, Keychain token, pinned HTTPS hosts; `PluginKeychain` dependency). Nothing was tried against the real system or a real account. |
| `#39` | `[PLG-COMM-02]` Notifications (+ Inline Reply Spike) | `PluginNotifications` | 6 | Merged in `#93`. Spike `docs/spikes/notifications-inline-reply.md`: **NO-GO** for NC DB/FDA/default Accessibility scraping and third-party inline replies; **GO** for ingestor-fed queue (`NoOpNotificationIngestor` default) and separate `PLG-COM-03`. Per-app allow/deny filters, Focus Filters, Unicode `Cc`/`Cf`/bidi sanitization. |
| `#42` | `[PLG-COMM-05]` Lock Screen Widgets (Spike) | RFC / Spike doc | 6 | Closed in `#91`. **NO-GO** via public APIs on macOS 26/27 (`docs/spikes/lock-screen-widgets.md`); no dummy plugin added. |
| `#41` | `[DIST-03]` Public `NotchPluginSDK` & External Plugins | `NotchPluginSDK`, `NotchCore/ExternalPlugins`, `Examples/SampleExternalPlugin` | 7 | Merged in `#94`. `NotchPluginSDKVersion` (`1.0.0`, bumped to `1.1.0` in `#135`) + DocC, out-of-process `.notchplugin` loader with SHA-256 trust pinning, `reservedIDs`, pre-spawn `O_NOFOLLOW` verification, bounded `EventDispatcher`, *Settings › Plugins* approval dialog, and `docs/EXTERNAL_PLUGINS.md`. |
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
   `PluginPerAppAudio` and `PluginEqualizer` (`#46`) in Wave 4. Done, and the shared primitives are
   now extracted into `CoreAudioTapCore` (`b5b612b`); none of them has run a real tap on hardware yet.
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
   locally after each merge while CI is unavailable. The P2 batch (fifteen PRs, merged in sequence)
   conflicted only in `Sources/NotchRigApp/BuiltInPlugins.swift` and in `Package.swift`
   (`pluginDependencies` and the test target's dependency list), always additively.
5. **Shared modules that are not plugins:** `OAuthLoopback` (the redirect listener of the OAuth
   sign-ins, plus shared `OAuthPKCE`, `OAuthSHA256`, and `OAuthEncoding` since PR `#142`, backed by
   `NotchSHA256`), `VoiceCaptureWiring` (the Voice Capture dispatcher and route table, so that
   wiring which lives in the app target can be tested), and the overhaul's extracted shared
   libraries: `NotchSHA256`, `NotchHTTP`, `CallActivityCore`, `CoreAudioTapCore`,
   `MacInputPanelCore`, and `ProcessSpawn`. None starts with `Plugin`, so `Package.swift` does not
   register them as plugins. When two plugins need the same code, move it into a library of this
   kind after the first one has merged.

---

## Orchestrator Rules

1. **Concurrency limit:** Run at most **3–4 parallel top-level threads** per wave.
2. **One issue = one fresh worktree from `origin/main`:** Never retarget an existing task thread to a
   different issue.
3. **Always cite the issue number:** Pass `gh issue view <N>` explicitly in the prompt instead of
   relying on `PLG-*` labels alone.
4. **Minimize merge conflicts inside a wave:** Feature PRs edit only their own `Sources/Plugin*`,
   `Tests/NotchCoreTests/<Plugin>/`, one registration line in `Sources/NotchRigApp/BuiltInPlugins.swift`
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
| **First** Audio taps and EQ (`#25`, `#46`) | Press *Connect* in Waveform, Per-App Audio and Equalizer, and grant *System Audio Recording*. Play audio in two apps. Set one to 40%, mute the other, reset, quit one. Switch the output in System Settings; sleep and wake. Quit the app or disable the plugin | The prompt appears once per plugin; the volume and mute are heard and the original never plays twice; taps vanish on reset and quit; no `dev.notchrig.*` aggregate device is left in Audio MIDI Setup; no crash or silence after a route change |
| **First** Headsets (`#46`) | Make a Bluetooth or USB headset with a microphone the default output, then open Per-App Audio and the Equalizer | Both refuse with the unsupported-output message and the microphone indicator never lights |
| **First** Focus Filter (`#112`) | In System Settings › Focus, add the NotchRig filter to a Focus, choose *Hide plugins* (include a plugin that has a running Live Activity and one with a ringing timer), turn the Focus on and off; restart the app during a Focus | The hidden plugins lose their tab, palette commands and non-critical activities; a critical one still shows and its button works; everything returns when the Focus ends; no plugin setting changed in *Settings › Plugins*; the picker also lists external plugins |
| **First** Onboarding (`#113`) | Delete the app's `core.settings` defaults (or use a new user account), launch, look at the window in light and dark, try each preset, toggle a plugin, press *Done*; repeat with *Skip* and by closing the window; reopen from *Settings › General › Welcome* | No permission prompt appears at any point; layout and focus are fine; only the chosen plugins start and nothing starts before *Done*; Skip keeps the defaults; the window shows once; an upgrade from an older build with settings does not show it |
| **First** Insert dictation (`#121`) | Grant Accessibility at the first *Insert into Active App* press. Dictate into Notes, a browser text field, an Electron app (Slack, VS Code) and Terminal; with the clipboard fallback on, repeat in an app without Accessibility text; focus a password field and a field in another app | The text lands in the focused field; a changed target asks for confirmation; password fields, Secure Event Input and NotchRig's own windows are refused; the fallback restores the previous clipboard (check with a copied image and a file); Cmd+V works on a non-QWERTY layout |
| Screen OCR (`#114`) | Press *Recognize Text from Screen* and the palette command, grant Screen Recording, select text on one and on two displays (also a Retina and a non-Retina one), cancel with Esc and right click | The overlay dims every display and takes Esc; the text is right; *Join lines* mends hyphenation; *Copy* writes once and the history does not record it; denial shows *Open System Settings*; no file is left behind (`lsof`, `~/Library`) |
| Disks (`#115`) | Mount a USB stick, an SD card in a built-in reader, a disk image and a network share; eject each, one while a file is open in it | A short notice for each real drive; the list shows name, format and free space; images and shares appear only with their settings on; *Eject* never forces and shows macOS's error for a busy volume; *Safe to remove* shows afterwards |
| Custom agents (`#116`) | Add an agent for a harmless CLI with `--` before `{prompt}` and another with `--prompt={prompt}`; run each on a ticket; edit the definition; deny; try a hostile ticket title (leading `-`, newline, `$(…)`) | The approval card shows the exact command and the environment names; Deny starts nothing; a rename does not ask again but an edit does; the CLI receives the title as one argument; `-p{prompt}` is rejected in the editor |
| Breaks (`#117`) | Start movement reminders with a 15-minute interval and working hours; let one come due, press *Done*, snooze; lock the screen for 12 minutes; sleep; start a call; change the time zone and the clock | A short Live Activity with *Done*; pauses for lock, sleep and call; a lock of 10 minutes or more restarts the interval; the schedule follows a clock change; nothing runs before *Start* |
| Spotify queue (`#118`) | Create an app in the Spotify developer dashboard, register `http://127.0.0.1/callback` (try with and without a port), paste the Client ID, press *Sign in to Spotify*, approve, play a track, open the tab; disconnect | The dashboard accepts the redirect (if not, record which form it needs); the list shows the next tracks and refreshes about every 20 s only while visible; Disconnect empties the Keychain item; nothing is requested before sign-in |
| Google Drive and Dropbox sign-in (`#119`) | In Google Cloud create a *Desktop app* client with the Drive API on, in Dropbox an app with `files.content.write` and `sharing.write` and the redirect `http://127.0.0.1/callback`; press *Connect*, approve, upload a PDF, wait for expiry or revoke, upload again, *Disconnect* | Sign-in completes (does Google need the secret field? does Dropbox accept any loopback port?); the upload and share link work; the token refreshes and a revoked one asks to connect again; Disconnect removes the Keychain items and the grant (Dropbox may keep it); the listener is gone (`lsof -i`) |
| Slack (`#123`) | Create a Slack app with the four user token scopes, install it, paste the `xoxp-` token; open the tab; get a mention and a DM; set a status and presence; turn on mention alerts; turn on the call status and join a call; try a workspace that forbids user tokens | Mentions and DMs appear with the right author and channel; the status and presence change in Slack; alerts show a short *N mentions*; the call status is set and cleared; a forbidden workspace shows its message and stops polling; the token is never in a log or the UI |
| Meeting status (`#120`, `#123`) | Start a FaceTime or Zoom call with the built-in mic, with AirPods and with a USB headset; join with the camera only; play music on AirPods without a call; run the Audio Waveform on AirPods; sleep during a call | *In a call* appears after about 3 s with the right app name and ends within 8 s of leaving; music alone on AirPods and the waveform never show it; a missed camera-off event is recorded if it happens; no microphone or camera prompt appears; the last seven days add up |
| Voice summary and agent (`#122`) | With Apple Intelligence on and off, record a note (Polish and English), press *Summarize*, add action items to Tasks & Planner, use *Plain Summary*; send a note to an agent with a working folder | The summary is never produced before the button; unavailable models say so; items land in Tasks & Planner once; the agent gets one argument and the notch shows only "Voice note"; first-run approval of a custom agent still blocks |
| Equalizer | A/B *Flat* against the plugin off; *Bass Boost* on a track; bind a preset to Spotify and another to Apple Music and switch; start a FaceTime or Zoom call and end it; run it together with Per-App Audio | *Flat* is indistinguishable from off; presets are audible; the binding follows the player; the equalizer steps aside during the call and returns; no double processing or feedback with Per-App Audio |
| Window Snapping (`#45`) | Snap in Finder, Safari, Terminal and an Electron app on one and on two displays, with the Dock on each side; snap a minimized and a full-screen window; turn *Drag to top* on and drag a window to the top edge | Accessibility is asked at the first snap; windows land exactly in the zone with no gap; minimized and full-screen windows are refused with a message; drag-to-top snaps and stays off until enabled |
| Terminal (`#38`) | Press *Run Command…* and type, including Polish letters and an IME; run `ls`, a long output, `sleep 100` and press Stop; toggle Shell Mode and re-run a pinned command; disable the plugin while a command runs; share the screen | The panel takes keyboard focus and input; output is capped and clean; Stop ends the process group (check `pgrep`); a pinned command refuses to run in the other mode; disabling kills the command; the panel is hidden from the shared screen; `history.json` is 0600 in a 0700 folder |
| Voice Capture (`#33`) | Grant microphone and speech recognition. Say one sentence of each kind in Polish and in English: task, note, reminder, calendar event, timer, bookmark, Keep Awake. Turn Wi-Fi off and repeat. Point to a real `whisper-cli` (its resolved Cellar path) and a `.bin` model. Turn on ⌥ Space | Reminders and Calendar prompts appear on the first reminder and event; calendar event, bookmark and Keep Awake wait for *Confirm*; it works offline, or says that the on-device model is missing and never uses the network; the temporary WAV is gone after each run; the new reminder and event really exist; ⌥ Space does not collide with Spotlight or the input source switch |
| LAN Share (`#40`) | Turn the plugin on in Settings. Drop a PDF, allow the Local Network and firewall prompts, scan the QR code with a phone on the same Wi-Fi, and download. Try a second download, the timeout, *Stop*, and a denied prompt. Check `lsof -i` for the listening address; try the link over loopback and from another interface; send the link to an iPhone Messages preview | The file downloads with its name; the share ends after the first download or the timeout; a denied prompt shows a failure instead of *Starting…*; `lsof -i` shows the address that was chosen (it should be a private Wi-Fi or Ethernet address) and that the port is bound to it only; a link previewer does not use up the single download (known risk) |
| File drops (`#28`, `#40`, `#45`) | Drag from Finder onto the notch: one PNG, one PDF, three HEIC files, a folder, a mix of types. Repeat with the Cloud Upload and then the LAN Share tab open | The chooser lists exactly the plugins that take every file, tiles accept the drop, a drop elsewhere is refused; Cloud Upload and LAN Share still show the chooser because they set `requiresChooser` |
| File Converter (`#28`) | Convert HEIC to JPG, MOV to MP4, a GIF, PDF to TXT and a Markdown file to PDF; choose a real `ffmpeg` and convert to MP3; cancel a long video; drag the result into Finder and Mail; *Clear* | Outputs open correctly; MP3 needs `ffmpeg` and says so; cancel kills `ffmpeg` (`pgrep`); *Clear* and disabling delete the temporary folder |
| Cloud Upload with pasted tokens (`#45`) | Create a Google Drive and a Dropbox access token, paste each, accept the Keychain prompt, drop a PDF; try an expired token, a file over 100 MiB and a revoked token (the OAuth sign-in is in its own row above) | The upload completes and the link opens; the errors are readable and never show the token; no request is made before a drop |
| Translate (`#35`) | Install the English and Polish packs in *System Settings › General › Language & Region › Translation Languages*, translate with Wi-Fi off; remove a pack and try again; look up a word | Offline translation works; a missing pack gives the message and no download or sheet; the dictionary shows the system dictionary |
| Color Picker and QR (`#35`) | Pick colors on a P3 and an sRGB area; press *Scan QR on Screen*, grant Screen Recording, scan a QR code on a second display and on a 5K display; scan a code with a non-http link | Colors are right; the QR prompt appears at the first scan; a non-http or credential link is shown but cannot be opened |
| Shortcuts (`#35`) | Refresh the list, pin three, run one with output and one that you cancel | The real list appears; the pinned ones run from the notch and the palette; cancel ends the process |
| Quick Calc (`#38`) | Turn on manual refresh and press *Refresh* | One request to `api.frankfurter.dev` (`/v2/rates`), rates change, and nothing is requested before |
| Eye Break (`#45`) | Let a break come due; start a FaceTime call; lock the screen; sleep (the movement reminders have their own row above) | A countdown and the *Skip* pill; the timer pauses for the call, the lock and sleep and resumes after |
| Teleprompter (`#36`) | On a Mac with a notch: write a script in *Settings › Plugins*, play it, hover, collapse the notch, open the window under the camera; share the screen in Zoom or Meet, and record with QuickTime; turn *Hide from screen capture* on and off | The script sits right under the camera and scrolls smoothly at 60 and 120 Hz; it holds when hovered and when the notch collapses, a moment after the animation starts; the window under the camera is never in the shared screen or recording; the in-notch script is visible there unless the setting is on |
| Notch layout | Open every new plugin tab on a notch Mac and on an external display | Each view fits the expanded notch (`608 × 192 pt`); Notch Terminal, Quick Calc, File Converter, Color Picker & QR and Notifications scroll vertically with pinned header/footer |
| Notifications (`#39`) | Open the Notifications tab and *Settings › Plugins › Notifications*; toggle a Focus filter hiding Communication plugins | Empty state explains macOS's public-API limit honestly with no permission prompt; Focus hides the tab and suppresses any future Live Activity |
| External Plugins (`#41`) | Run `Examples/SampleExternalPlugin/build.sh`, install the bundle into `~/Library/Application Support/NotchRig/ExternalPlugins`, click *Rescan* in *Settings › Plugins*, approve *Trust & Enable…*, then rebuild the binary and rescan | Disabled and untrusted until approved; dialog shows SDK version, sanitized path, permissions and SHA-256 prefix; rebuilt binary invalidates and disables trust automatically |
| Apple Music queue (`#69`, `#136`) | Play a Music.app playlist with shuffle **off**, expand the unified *Music* tab, and click a row in *Playing Next*; toggle shuffle **on** and refresh | Up to 50 upcoming tracks appear and clicking skips to the exact `apple-music-db:<int>` track; with shuffle **on**, the list honestly shows empty instead of a stale or wrong order |
| YouTube Music queue (`#69`, `#136`) | Play a YouTube Music playlist in Safari/Chrome with *Connect* enabled, verify *Playing Next* populates and click a row to skip; switch playback to the optional `mediaremote-adapter` fallback | Live DOM queue selectors capture upcoming tracks with zero extra polling and click-to-skip plays the selected index; fallback playback clears the queue and disables click-to-skip cleanly |
| Compact music visualizer (`#70`, `PLG-MEDIA-09`, `#135`) | With Audio Waveform connected, test *Off*, *Decorative*, and *Live levels*; play audio while collapsed, lock the screen / sleep the display, toggle Accessibility *Reduce Motion*, monitor battery/Activity Monitor draw, and quit or disable the plugin | Default is *Off*; *Live levels* reacts smoothly at 20 Hz via `CALayer` and shows flat bars on silence; sleep/screen lock pause capture and animation; Reduce Motion renders static bars; no `dev.notchrig.*` aggregate device leaks; record real `coreaudiod`/battery impact |


## Review leftovers and open decisions after the P2 batch

The per-plugin review leftovers of PRs `#112`–`#126` are in the table *P2: otwarte uwagi z przeglądów*
in `BACKLOG.md` (in Polish, like the Waves 4–5 table), and the review state of each PR is in its
description. The decisions that nobody has taken yet:

<a id="open-decisions-after-the-p2-batch"></a>

| Decision | State |
| --- | --- |
| Shared process-runner module | ✅ Resolved (`#145`, `0a8660c`): `Sources/ProcessSpawn/ProcessGroupSpawn.swift` migrated across all 5 `posix_spawn` runners |
| Shared Core Audio Process Tap module | ✅ Resolved (`b5b612b`): `Sources/CoreAudioTapCore/CoreAudioTapUtilities.swift` shared by `PluginAudioWaveform`, `PluginPerAppAudio`, and `PluginEqualizer` (real-hardware tap test still pending) |
| One shared call detector | ✅ Resolved (`527e8e7`): `Sources/CallActivityCore/` (`SystemCallActivitySource`) shared by `PluginMeetingStatus`, `PluginEqualizer`, and `PluginEyeBreak` with duplex headset and own-PID exclusion (real-call test still pending) |
| Spotify portless loopback redirect | Spotify's documents disagree on whether `http://127.0.0.1/callback` without a port is accepted. If the dashboard refuses it, sign-in cannot succeed until a fixed-port setting exists |
| Google Desktop client secret | Google's token endpoint may still demand the secret with PKCE; the optional field exists, unconfirmed |
| Dropbox `sharing.read` | Needed only by the rare `list_shared_links` fallback; today that case ends in `forbidden` |
| PKCE convergence | ✅ Resolved (`#142`, `1ba2dae`): shared `OAuthPKCE`, FIPS 180-4 `OAuthSHA256`, and `OAuthEncoding` in `Sources/OAuthLoopback/OAuthPKCE.swift` used by `PluginCloudUpload` and `PluginSpotify` |
| Voice timer duration | ✅ Resolved (`#144`, `df933c8`): `PluginVoiceCapture` → `VoiceCaptureWiring` → `PluginTimers` (PL + EN, clamps `1...180`, never mutates saved `focusMinutes`) |

Open GitHub issues remaining: `#66` (`CORE-12` camera island spike, waiting for hardware) and `#71`
(`PLG-COM-08` iPhone/Android companion spike). `#69` was closed by PR `#136`.
No new issue was created for the leftovers above; write one when a checklist item fails.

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
| Launcher: search apps, files and settings, snippets, from one shortcut | `PLG-UTIL-09` (`#68`), with `CORE-07` and `PLG-UTIL-08` | Done in code as `PluginLauncher` (optional `⌥⇧L`, off by default); not tried on a real Mac. |
| Apple's camera island on the new MacBook Pro | `CORE-12` (`#66`) (spike) | **Wait for hardware / Defer** ([`docs/spikes/camera-island-geometry.md`](spikes/camera-island-geometry.md)): available `Mac17,8` is a standard Liquid Retina XDR notch Mac and `MacOSX.sdk 27.3` adds no cutout/island API beyond `safeAreaInsets` / `auxiliaryTop*Area`; keep `#66` open pending real hardware. |
| Settings per display | `CORE-13` (`#67`) | Low priority. |
| iPhone and Android companion | `PLG-COM-08` (`#71`) (spike) | `#40` is merged, so it can start. |
| "Playing Next" queue | `PLG-MEDIA-08` (`#69`) | Closed in PR `#136` (extending `PLG-MEDIA-03` `#118`): Apple Music (honest empty on shuffle, `apple-music-db:<int>`, cap `50`) and YouTube Music (single-call DOM queue, fallback clears) with clickable `NowPlayingView.UpNextList` rows; Spotify stays read-only. Pending live MacBook checks. |
| Music visualizer in the compact notch | `PLG-MEDIA-09` (`#70`) | Implemented in PR `#135` per [`spikes/compact-music-visualizer.md`](spikes/compact-music-visualizer.md): `NotchPluginSDK 1.1.0`, lock-free `AudioLevelSink`, `CALayer` `CompactVisualizerView`, `CompactVisualizerMode` default `.off` (`priority: .ambient`, `relevantContexts: []`). Pending live MacBook & battery checks. |

Not goals: Intel Macs and macOS older than 26 (several competitors support them). The issues are `#66`–`#71`.
