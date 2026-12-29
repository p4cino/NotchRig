# Architecture

Notch Hub is a small core that hosts plugins. The core knows how to draw a notch, rank Live
Activities and find commands. It does not know what a timer, a song or a Jira issue is.

**Fixed constraints:** `arm64` only, macOS 26.0 or later, Swift 6 language mode in every target, no
telemetry, no account. There are no `#available` fallbacks for older systems.

## 1. Modules

```mermaid
graph TD
  App[NotchHubApp] --> Core[NotchCore]
  App --> Timers[PluginTimers]
  App --> Shelf[PluginFileShelf]
  App --> Calendar[PluginCalendar]
  App --> Call[PluginCameraMirror, PluginMicMute]
  App --> Players[PluginSpotify, PluginAppleMusic, PluginYouTubeMusic, PluginLyrics]
  Players -.->|Spotify only| OAuth[OAuthLoopback]
  App --> Clip[PluginClipboardOCR]
  App --> Dev[PluginJira, PluginWorktreeOpenSpec, PluginAIAgents]
  App --> PRs[PluginGitPRMonitor]
  App --> Sys[PluginSystemHUD, PluginKeepAwake, PluginBattery, PluginDisks]
  App --> HW[PluginBluetoothBattery, PluginSystemMonitor, PluginHardwareAlerts]
  App --> Audio[PluginAudioOutput, PluginAudioWaveform]
  App --> Quota[PluginAIQuota]
  App --> Daily[PluginDownloadsActivity, PluginWeather, PluginBookmarks, PluginTasksPlanner]
  App --> Tools[PluginFileConverter, PluginQuickCalc, PluginColorPickerQR, PluginTranslate, PluginShortcuts, PluginNotchTerminal]
  App --> Share[PluginCloudUpload, PluginLANShare]
  App --> Voice[PluginVoiceCapture, PluginTeleprompter]
  App --> DSP[PluginPerAppAudio, PluginEqualizer]
  App --> Care[PluginCleaningLock, PluginEyeBreak, PluginWindowSnapping]
  App --> Extra[PluginLauncher, PluginLocalAPI]
  App --> Comm[PluginMeetingStatus, PluginSlack]
  App --> Wiring[VoiceCaptureWiring]
  Wiring --> Voice
  Wiring --> DevHubCore
  Wiring --> Core
  Wiring --> Timers
  Wiring --> Daily
  Wiring --> Sys
  App -.-> Future[Other Plugin* modules]
  CLI[NotchCTL] --> Extra
  Core --> SDK[NotchPluginSDK]
  Timers --> SDK
  Shelf --> SDK
  Calendar --> SDK
  Call --> SDK
  Clip --> SDK
  Players --> Media[PluginMediaCore]
  Audio -.->|Waveform only| Media
  Media --> SDK
  Dev --> SDK
  Dev --> DevHubCore
  PRs --> SDK
  PRs --> DevHubCore
  DevHubCore --> Keychain[PluginKeychain]
  Sys --> SDK
  HW --> SDK
  Audio --> SDK
  Quota --> SDK
  Quota --> Keychain
  Daily --> SDK
  Tools --> SDK
  Share --> SDK
  Share -.->|Cloud Upload only| Keychain
  Share -.->|Cloud Upload only| OAuth
  Comm --> SDK
  Comm -.->|Slack only| Keychain
  Players -.->|Spotify only| Keychain
  Voice --> SDK
  DSP --> SDK
  DSP -.-> Media
  Care --> SDK
  Extra --> SDK
  Future -.-> SDK
  Future -.-> Keychain
```

| Module | Owns | Must not |
| --- | --- | --- |
| `NotchPluginSDK` | `NotchPlugin`, `PluginContext`, value types, `NotchPluginSDKVersion` (`1.2.0`), `NotchClock` (`system`, `suspending`, tolerance overload), `PluginStrings`, and `PluginTabGroup` static presets (`.music`, `.audio`, `.calls`, `.files`, `.devHub`, `.tools`, `.system`) with `showsMemberPicker` | Depend on any other module |
| `NotchSHA256` | Shared FIPS 180-4 SHA-256 hasher with `CryptoKit` acceleration (`NotchSHA256Hasher`, `NotchSHA256`) used by `NotchCore` external-plugin verification, `OAuthLoopback`, `PluginClipboardOCR`, `PluginLyrics`, and `PluginVoiceCapture` | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `NotchHTTP` | Shared hardened HTTP transport (`NotchHTTPPolicy`, `NotchHTTPRedirectPolicy`, `NotchHTTPURLValidator`, ephemeral sessions, pinned hosts, byte caps, redirect refusal) used by all 12 HTTP clients across `NotchCore`, `PluginMediaCore`, and plugins | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `CallActivityCore` | Shared event-driven call detector (`CallInputClient`, `CallRawSignals`, `CallActivitySnapshot`, `CallAppName`, `CallActivitySource`, macOS `SystemCallActivitySource` with duplex headset/AirPods and own-PID exclusion) used by `PluginMeetingStatus`, `PluginEqualizer`, and `PluginEyeBreak` | Be imported by `NotchCore` or `NotchPluginSDK`, or import a plugin |
| `CoreAudioTapCore` | Shared Core Audio Process Tap primitives (`CoreAudioBuildIdentity`, `CoreAudioOutputDevice`, `CoreAudioTapFormat`, `CoreAudioTapError`, `CoreAudioTapUtilities`, `CoreAudioCaptureAccessProbe`, `CoreAudioDefaultOutputRouteObserver`) used by `PluginAudioWaveform`, `PluginPerAppAudio`, and `PluginEqualizer` | Be imported by `NotchCore` or `NotchPluginSDK`, or import a plugin |
| `MacInputPanelCore` | Shared macOS `CarbonHotkeyBridge` / `CarbonHotkeySignature` (backing all 4 zero-Accessibility global hotkeys) and `FloatingInputPanel` base class (backing floating input and overlay panels) used by `NotchCore` and 9 plugins | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `NotchCore` | Window host, `PluginRegistry`, `LiveActivityCoordinator`, `CommandPaletteRegistry`, modular `macOS/Settings/`, Focus filter, external-plugin supervisor (SDK `1.2.0`) | Import a plugin, `CallActivityCore`, `CoreAudioTapCore`, or link a privacy-sensitive framework |
| `Plugin*` | One feature each | Import `NotchCore` or another plugin |
| `PluginMediaCore` | Playback model, `MediaProvider`, `MediaQueueProvider`, `MediaCoordinator`, public `ScriptRunner`, `Subprocess`, `ScrubBar`, and `ArtworkView`, `MediaClock` (`typealias` to `NotchClock`), and `AudioTapExclusionChannel` (the one definition of the notification by which Per-App Audio tells the Equalizer which processes to skip) | Import `NotchCore` or a plugin |
| `PluginKeychain` | Shared `KeychainStore`, `KeychainItem`, `KeychainError` and `SystemKeychain` | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `OAuthLoopback` | The `127.0.0.1` redirect listener of OAuth sign-ins: request reader, answer page, `OAuthLoopbackListening`/`OAuthLoopbackSession`, the Network.framework listener under `macOS/` (§28.1), and shared `OAuthPKCE` / `OAuthSHA256` / `OAuthEncoding` (`OAuthPKCE.swift`, PR `#142`, backed by `NotchSHA256`) used by `PluginCloudUpload` and `PluginSpotify`. Not a plugin | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `ProcessSpawn` | Shared `ProcessGroupSpawn.swift` (PR `#145`) migrated across all 5 `posix_spawn` runners (`ExternalPluginProcessRunner`, `FFmpegRunner`, `MacTerminalProcessRunner`, `ProcessShortcutsRunner`, `WhisperProcessRunner`), plus `BoundedLineSplitter.swift` and `ManagedSubprocess.swift` (`BoundedSubprocess`, `AdapterStreamProcess`, `SubprocessTracker`, `ProcessKillHandle`, `CleanProcessEnvironment`, moved from `PluginYouTubeMusic`). Not a plugin | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `VoiceCaptureWiring` | The composition of Voice Capture with the plugins it drives: `VoiceDispatcherFactory`, the exhaustive `VoiceCommandRoutes` table and `DevHubVoiceAgentHandoff` (§22). Not a plugin; it exists so that the app target's wiring can be tested | Be imported by a plugin |
| `DevHubCore` | What the Dev Hub plugins share: contracts, `ProcessRunner` (depends only on `PluginKeychain`) | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `NotchCTL` | Standalone, Linux-compatible `notchctl` CLI executable (depends only on `PluginLocalAPI`) | Import `NotchCore`, AppKit, or SwiftUI |
| `NotchHubApp` | Startup, the list of built-in plugins (`BuiltInPlugins.swift`) and the Sparkle updater with its *Updates* settings tab | Contain feature logic |

SPM enforces the arrows: a forbidden import does not compile.

**Platform split.** Decisions live in plain Swift that compiles on Linux. Files under `macOS/` are
wrapped in `#if os(macOS)` and only translate between those decisions and AppKit or SwiftUI. For
example, `NotchPresentation` computes the window's frame, material and corner radius, and
`NotchWindowController` applies them. The manifest omits `NotchHubApp` on other platforms.

**Explicit plugin registration and split test targets (Item 9, Wave 5).** `Package.swift` replaces the
`FileManager` directory scan with an explicit `pluginNames` array listing all **48** built-in
plugins (every `Sources/Plugin*` folder excluding the shared libraries `PluginKeychain` and
`PluginMediaCore`), and splits the former monolithic `NotchCoreTests` target into
`NotchTestSupport` and `DevHubTestSupport` plus six focused targets: `NotchCoreTests` (zero
built-in plugins linked), `MediaPluginTests`, `DevPluginTests`, `SystemPluginTests`,
`UtilityPluginTests`, and `NotchIntegrationTests` (including `PackageManifestCoverageTests` to keep
`pluginNames` and `BuiltInPlugins.swift` registration in sync with `Sources/`). Only a dependency
beyond `NotchPluginSDK` is listed in
`pluginDependencies`. `BuiltInPlugins.swift` registers all **48** built-in plugins in four groups
(everyday: 24, media: 8, developer: 6, system: 10), and non-plugin support modules (`NotchSHA256`,
`NotchHTTP`, `CallActivityCore`, `CoreAudioTapCore`, `MacInputPanelCore`, `ProcessSpawn`,
`OAuthLoopback`, `VoiceCaptureWiring`, `DevHubCore`) stay separate from the core and plugins. On
fresh installs, **12** curated plugins are enabled by default, producing **9** visible tabs (**15**
tabs when all 48 are enabled via `PluginTabGroup`). Registration order is tab order, and a new
plugin goes at the end of its group.

**Tools version.** `Package.swift` declares tools version 6.2 because `.macOS(.v26)` does not exist
in earlier manifest APIs. The language mode is still Swift 6. Warnings are errors in every target.

## 2. Plugin lifecycle

```mermaid
stateDiagram-v2
  [*] --> Disabled: register
  Disabled --> Active: enable, start() returns
  Disabled --> Failed: enable, start() throws
  Failed --> Active: retry
  Failed --> Disabled: disable
  Active --> Disabled: disable or quit
```

The registry stores a manifest and a factory for each plugin. It creates an instance only when the
plugin is enabled, so a disabled plugin costs one manifest and one closure.

Disabling runs these steps synchronously, in this order:

1. `stop()` runs while the context still works, so the plugin can save its state.
2. The context is invalidated: every task started with `context.run` is cancelled.
3. The plugin's commands and Live Activities are removed.
4. The instance is released.

Steps 2 and 3 do not depend on the plugin behaving well. An invalidated context ignores later
calls, so work that finishes after its cancellation cannot bring anything back.

The host cannot see everything. A plugin must release observers, file watchers and subprocesses in
`stop()`, and must not start unstructured tasks outside `context.run`. Cancellation in Swift is
cooperative, so long loops must check for it.

Only explicit user choices are stored. A plugin the user never touched follows its
`isEnabledByDefault`.

**First run (`CORE-11`, PR #113).** `PluginRegistry.deferActivation()` registers plugins without
creating any of them, until `resumeActivation()`. On a first run `AppDelegate` defers before
`BuiltInPlugins.registerAll()`, shows the onboarding window and resumes after *Done*, *Skip* or
closing the window, so a plugin that the user switches off in the window is never instantiated, and
nothing in that window requests a permission. See §28.4.

## 3. Concurrency

- Plugins, the registry, the coordinators and all UI state are `@MainActor`. Values that cross
  isolation are `Sendable` structs and enums.
- Heavy work (parsing, file and network access) belongs in `nonisolated` async functions or a
  plugin's own actor, awaited from `context.run`.
- `@unchecked Sendable` is not used. Introducing it requires a lock and a comment that proves safety.
- **Nothing polls while idle.** A Live Activity carries dates (`.countdown`, `.elapsed`) that SwiftUI
  animates, so plugins do not publish every second. A running timer is one suspended task; a paused
  timer or a stopwatch has none. The exceptions are armed alert rules, which need a measurement to
  fire (System Monitor, every 5 s, only for the rules left on), plugins that poll a service the user
  configured (Pull Requests for GitHub and GitLab, AI Quota, never faster than minutes), the
  Bluetooth battery read while an accessory is connected, the size of a download in progress
  (Downloads, once a second, only while one runs), the forecast (Weather, at most every 30 minutes,
  only while its view is open), the break timer (Breaks, formerly Eye Break: one sleeping task while the work or
  break interval runs), the script (Teleprompter: one sleeping task until the end of the script and a
  frame callback, both only while the text scrolls on a surface that shows it), and single-task
  expiries (LAN Share, Cleaning Lock, Voice Capture's confirmation, and `PluginLocalAPI` TTL expiry:
  one sleeping task each, only while the item they time exists). Event-driven exceptions with zero
  idle polling include `PluginLocalAPI` (`DispatchSource` Unix socket IO, zero network) and
  `PluginTasksPlanner` (coalesced EventKit store-change notifications for Calendar and Reminders).
  The clipboard poll (§15) belongs to this list too: it is adaptive, and off while capture is paused
  or the plugin is disabled, but it is a poll and used to be missing here.
  Voice Capture model downloads (`PLG-VOICE-04`) touch the network only when the user presses
  *Download*. The P2 batch added more, each with one armed task at most and nothing at rest: the
  Spotify queue (every 20 s while the *Playing Next* list is visible and the user is signed in, at
  least 5 s between reads), Slack (every 30 s while its tab is visible, every 2 minutes while mention
  alerts are on, none otherwise), Breaks (one sleeping task for the next movement deadline), Meeting
  Status (one sleeping task only while a 3 s or 8 s debounce is pending) and Disks (expiry timers of
  a visible activity). For the opt-in compact music visualizer (`PLG-MEDIA-09`, PR #135),
  `.live(channelKey:)` runs one `20 Hz` (`50 ms`) `DispatchSourceTimer` inside `NotchCore`'s
  `CompactVisualizerView` reading a lock-free `AudioLevelSink` only while mounted in a compact wing
  (never when hidden, evicted, expanded, asleep, screen-locked or under Reduce Motion);
  `.decorative` uses a render-server `CABasicAnimation` with zero timer. **The no per-frame
  publishing rule remains intact:** plugins publish the `LiveActivity` descriptor once (just like
  `.countdown` or `.elapsed`) and never call `publish()` per frame. YouTube Music's *Playing Next*
  queue (`PLG-MEDIA-08`, PR #136) rides inside the existing single `stateJavaScript` call with zero
  extra polling. A plugin with nothing armed or configured has no task.
- `PresentationObserver` uses `withObservationTracking`, not `Observations`. Swift 6.3 (Xcode 26)
  miscompiles main-actor closures passed to `Observations`: it crashes the compiler or the app.

## 4. Live Activities and Smart Context

The coordinator sorts by these keys, most significant first:

1. critical priority,
2. relevance to the current Smart Context,
3. priority,
4. custom plugin tie-breaking order from `NotchSettings.Values.activityPriorityOrder` (`CORE-06`,
   PR #107; earlier plugins win ties, unlisted plugins rank after listed ones, capped at 128),
5. most recently started.

The top one to three activities (user setting, two by default) appear side by side. Expanding the
notch opens the plugin that owns the top activity, unless the user picks another tab. Updating an
activity never changes its place, so refreshes do not reshuffle the notch.

Smart Context comes from the frontmost app's bundle identifier, which needs no permission. A Focus
filter can override it and hide activities below a chosen priority. Critical activities always pass.
The Focus filter can also hide chosen plugins (`CORE-10`, PR #112): `FocusFilterPolicy` is plain
Swift (`init(timeSensitiveOnly:context:hiddenCategories:hiddenPlugins:allowedPlugins:)` maps the
Focus parameters, an empty or missing allowlist means no allowlist, `hiddenPlugins(among:)` gives the
ids it hides) and `FocusPluginCatalog` is the list behind the picker, which also offers discovered
external plugins and resolves a saved id even when that plugin is absent. A hidden plugin loses its
tab, its Command Palette commands (`NotchHub.searchCommands`) and its non-critical activities, on top
of the per-display hidden plugins (`CORE-13`), which it never writes to. Nothing is disabled, started,
stopped or stored: the policy is only the in-memory `NotchHub.focusPolicy`, so when the system performs
the intent with its defaults at the end of a Focus everything is back, including the selected tab.
A critical activity of a hidden plugin still shows and its button works.

An activity can carry one button (`LiveActivity.Action`). It names a command of the same plugin
rather than holding a closure, so activities stay comparable values and the button dies with the
command. Because hovering expands the notch, the button is also shown in the expanded header.

**Activity thumbnails (PR #139).** `LiveActivity.thumbnailData: Data?` (a trailing, defaulted
initializer parameter; `NotchPluginSDK` stayed `1.1.0` in PR #139 and is now `1.2.0`) carries encoded image data that the host
shows in place of `systemImage`. `MediaSession.liveActivity` fills it with the cover only while a
track is playing. The host draws every activity icon through `LiveActivityIcon`
(`Sources/NotchCore/macOS/LiveActivityIcon.swift`): a `16 × 16 pt` continuous rounded square with a
hairline border, used by `LiveActivityLabel` (compact wings and the expanded strip) and by the
icon-only overflow of the compact notch. Decoding never
runs on the main actor: `LiveActivityThumbnailDecoder.decode` is `@concurrent nonisolated`, refuses
data above 24 MiB, reads the pixel size from the ImageIO properties first and refuses an image
beyond `16 384` pixels per side or `64 000 000` pixels, and only then asks ImageIO for a
thumbnail of `size × displayScale` pixels. The result goes into `LiveActivityThumbnailCache`, a
`@MainActor` LRU of 8 entries keyed by the data and the target size, which also remembers a failed
decode so that it is not repeated. `body` only reads the cache; a `.task(id:)` decodes, then stores
and touches entries. While the thumbnail is missing, still decoding, or undecodable, the view shows
the SF Symbol, so nothing waits on a cover. `MediaCoordinator.loadActiveArtworkIfNeeded()` fetches
the cover of the active, playing source once per track (`Attachment.attemptedArtwork` is cleared on
a track change and by `refresh(_:)`, so there is no retry loop). A cover that only the player can
hand over (Apple Music) is requested with `automationAccess(askingUser: false)`, so it never
prompts; Spotify's comes from its URL.

**Compact audio visualizer (`PLG-MEDIA-09`, PR #135).** `LiveActivity.Content.audioVisualizer(AudioVisualizerSpec)`
(`barCount` clamped to `3...8`, default `5`) supports `.live(channelKey:)` (backed by lock-free
`AudioLevelSink` using `Synchronization` and `InlineArray<8, Atomic<UInt32>>`, zero
`@unchecked Sendable`) and `.decorative` (render-server `CABasicAnimation` driven solely by
playback state). `AudioLevelChannelRegistry` tracks registered in-process channels;
`PluginRegistry.release(_:)` calls `audioChannels.unregisterAll(from:)` synchronously before
dropping the plugin. `NotchHub.visibleCompactAudioVisualizerChannels` mirrors `CompactNotchView`'s
slot rules and `docs/spikes/compact-music-visualizer.md` §5.3 (returning empty when expanded, in
the Command Palette, asleep, screen-locked, or under Reduce Motion). `NotchWindowController`
observes `willSleepNotification`, `didWakeNotification`, `screensDidSleepNotification`,
`screensDidWakeNotification`, `com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`, and
`accessibilityDisplayOptionsDidChangeNotification`. **Ranking gotcha:** because `isRelevant`
(key 2) outranks `priority.rawValue` (key 3), ambient visualizer activities **must** be published
with `priority: .ambient` and `relevantContexts: []` so `.standard`/`.timeSensitive`/`.critical`
activities always evict them regardless of the frontmost app. `CompactVisualizerView` (under
`Sources/NotchCore/macOS/`) is the mandatory `CALayer` renderer (`20 Hz` `DispatchSourceTimer` for
`.live`, `CABasicAnimation` for `.decorative`, static bars under Reduce Motion).

## 5. Window and displays

**Panel.** `NotchPanel` is a borderless, non-activating `NSPanel` at status bar level that joins all
Spaces and full-screen apps. It becomes key only for the Command Palette. Ordering it out afterwards
returns the keyboard to the app the user came from.

The panel is a transparent canvas with room for every state. Its frame depends only on the display, so
opening and closing never resizes a window: SwiftUI animates the outline inside the canvas, while each
mode is laid out once at its final size. `ignoresMouseEvents` is on whenever the pointer is outside the
visible notch, so the rest of the canvas is click-through. While an active plugin accepts file drops
and the Command Palette is closed, a second, invisible panel with the frame of the compact notch
lies behind the canvas and never lets events through. It catches files dropped before the canvas has
turned interactive, and is torn down whenever no file-drop plugin is active.

**Hover.** `HoverStateMachine` decides when hovering opens and closes the notch. It compares the
pointer's position with zones computed from the display, never with enter and exit events, which AppKit
also sends when a view moves under a still pointer. `HoverController` runs it and owns its only timer.

| | Zone | Delay |
| --- | --- | --- |
| Opens | Compact notch, 7 pt below it and up to the top edge | 90 ms inside |
| Closes | Beyond 12 pt around the expanded notch | 300 ms outside, and never before the opening animation ends |

It does not close during a drag, while a menu or popover is open, or in the Command Palette. After the
user dismisses the notch, the pointer must leave it before hovering opens it again. The pointer is
watched with mouse-moved monitors; each event costs a few comparisons, and a still pointer costs
nothing.

**Pointer-path performance and `clickOnly` detachment.** `PluginRegistry` maintains an `O(1)`
`indexByID: [PluginID: Int]` lookup map and an observable `activeFileDropReceiverIDs: Set<PluginID>`
set so host lookups avoid scanning all 48 entries. `PresentationObserver` snapshots hub state into
an immutable `NotchWindowState` cached by `NotchWindowController`, so mouse-moved handlers run in
`O(1)` without touching `@Observable` properties on `NotchHub`. `GlobalMovementMonitorPolicy`
detaches the global `.mouseMoved` monitor completely whenever the notch is in `clickOnly` +
`.compact` mode (the click target panel handles expansion directly).

**Geometry.** `NSScreen` values are copied into `DisplayMetrics`. `NotchGeometry` does the rest:

| | Notch | Pill |
| --- | --- | --- |
| Chosen when | `safeAreaInsets.top > 0` and both auxiliary top areas exist | Otherwise |
| Idle frame | Exactly the camera housing | Centered, just below the top edge |
| With activities | A wing on each side of the housing | Wider pill |
| Expanded | Content starts below the housing | Content fills the window |

**Choosing a display.** The policy is `followActiveDisplay` (default), `builtInDisplay` or
`primaryDisplay`. The active display is the one under the pointer. It is re-evaluated after a click,
an app switch, a Space change or a display change, not on every mouse move. Global *mouse* monitors
need no Accessibility permission. A missing display falls back to the primary one.

**Appearance.** Liquid Glass is SwiftUI's `glassEffect(.regular)` with a black tint, a black scrim
and a thin white specular edge, in the shape of the notch; Classic Black is a plain fill, drawn
exactly as before. A compact notch is black in both themes, because glass would reveal the outline
of the camera housing. Plugins get `NotchButtonStyle` by default and `notchCard()` for grouping
from the SDK. System button styles are avoided because they turn gray in a window that is not key.

*Glass material (Liquid Glass like a macOS widget).*
- **Darkness mapping.** *Settings › General › Appearance › Glass darkness* stores
  `NotchSettings.Values.glassDarkness` in `0...1` (clamped on assignment and on decoding, NaN gives
  the default; settings stored before it existed decode to the default). `NotchGlassStyle`
  (`Sources/NotchCore/Settings`, no SwiftUI) maps it to the layers: the black tint of the glass
  (`0` to `0.3`), the scrim over the glass (`0` to `0.7` at the top, `0` to `0.55` at the bottom,
  and `0` to `1` just below a camera housing, so that the old gradient is kept at the dark end) and
  the specular edge (`0.5` to `0.1` at the top, `0.16` to `0.1` at the bottom). `0` is the system
  glass with nothing black over it, `1` is the near-black look the theme had before.
  `NotchPresentation.glassDarkness` carries the value, so the slider animates like any other change.
- **Camera housing.** Where `opaqueHeight > 0` the scrim is opaque black at any darkness and fades
  into the glass over 14 pt, so the physical notch never looks cut. The specular edge starts below
  the housing, for the same reason.
- **Soft shadow.** The glass casts a widget-like shadow, but only the part outside the outline is
  drawn: a shadow under translucent glass would show through it.
- **Legibility.** The panel is always dark Aqua and plugin text is white or white at reduced
  opacity, so a surface that is lighter than the glass at the default would lose it. The default
  darkness is `0.5`: measured on rendered notches over a nearly white wallpaper, white text has
  4.3:1 contrast there (2.9:1 at `0`, 6.9:1 at `1`) and 6.9:1 over a dark wallpaper. `.regular`
  glass keeps the dark appearance, which darkens what is behind it; `.clear` glass turned a light
  wallpaper into 1.6:1 white text and was dropped. Reduce Transparency and Increase Contrast select
  `NotchGlassStyle.accessible` (`NotchGlassStyle(darkness:reduceTransparency:increaseContrast:)`):
  black at 92 % over the darkest tint, whatever the slider says. The mini player and the lyrics
  overlays do the same from their own views. Light-appearance widgets (dark text on light glass) are not reproduced: they would
  need every plugin to drop its fixed white text, and Classic Black needs it.
- **Other glass users.** The YouTube Music mini player (`MiniPlayerHostAppearance.Glass`) and the
  Lyrics strip and pop-out (`LyricsHostGlass`) receive the same opacities from the host, since a
  plugin cannot import `NotchCore`; their defaults are the look they had before. They redraw when
  the setting changes. The slider is shown when the global theme or any display's override is
  Liquid Glass.

**Unified tabs, curated defaults, notch animations and search morph (PRs #129–#133, overhaul).**
`PluginManifest.tabGroup: PluginTabGroup?` merges visible peers sharing the same group ID into one
`NotchTab` (`NotchHub.visibleTabs` / `activeTab`). `PluginTabGroup` defines 7 static presets:
`.music` (`showsMemberPicker: false`, because `NowPlayingView` provides its own player switcher),
`.audio`, `.calls`, `.files`, `.devHub`, `.tools`, and `.system` (`showsMemberPicker: true`, showing
a compact member-switcher pill strip whenever more than one member is visible; legacy JSON without
the field decodes to `true`). Eight plugins remain standalone. On a fresh install, **12** curated
plugins are enabled by default (Timers, File Shelf, Calendar, Clipboard & OCR, Launcher, Mic Mute,
Spotify, Apple Music, YouTube Music, Audio Output, Battery, and System HUD), producing **9** visible
tabs (**15** tabs when all 48 built-in plugins are enabled). `NotchHostModel.collapse()` preserves
`selectedPlugin` across collapses.
`NotchShape` is a single closed `InsettableShape` contour with `strokeBorder` (replacing dual
`Path.union` calls) animated with asymmetric Dynamic Island springs (`notchExpand` `0.36/0.78`,
`notchCollapse` `0.24/0.92`, `notchCompact` `0.30/0.84`, `notchTab` `0.26/0.86`,
`notchSearchMorph` `0.36/0.88`), while `PluginTabBar` avoids an initial scroll sweep on open
(PRs #130, #140; details below). The expanded search pill morphs into `CommandPaletteView`
through `matchedGeometryEffect(id: "searchPill", ...)` with an inset animatable
`SpecularSheenBorder` inside the matched capsule and clipping on `CommandPaletteView` and its
results `ScrollView` so animations stay strictly inside the notch (PRs #132–#133).

**Tab bar scrolling and edge fade (PR #140).** `PluginTabBar` is a `FadingScrollRow` (a horizontal
`ScrollView` with a `24 pt` gradient mask on each side that has hidden content) inside a
`ScrollViewReader`. The fades follow `ScrollOverflow`, which is first estimated for frame 0 by
`ScrollOverflow.estimatedTabBar` (about `34 + 7.2 × characters` points per tab, a `538 pt` visible
width and the selected tab centred) and passed as `initialOverflow`, so the edges that hide
content are faded from the first frame instead of after the first scroll measurement. Later changes come from
`onScrollGeometryChange` and animate over `0.15 s` only once the bar has settled (after the first
measurement and one main-actor turn; never under Reduce Motion); the earlier `.animation(..., value: overflow)` modifier, which delayed the fade,
is gone. Until the first geometry has arrived (and one more main-actor turn has passed) the bar
snaps without animation to the selected tab with `scrollTo(_, anchor: .center)`, so the active tab is
already centred when the notch opens. After that, a selection change scrolls the new tab to the centre
with `.notchTab` (no animation under Reduce Motion).

**Screen capture.** The privacy toggle sets `sharingType = .none`. It hid the window from
`screencapture` on macOS 26.7.3 and 27.0.1. Still treat it as best effort: the window was
[reported as visible](https://github.com/tauri-apps/tauri/issues/14200) to ScreenCaptureKit on
macOS 15, and Accessibility clients can read its text. Never promise that it hides secrets.

**File drops.** A plugin that adopts `FileDropReceiver` accepts files dropped anywhere on the notch,
and says which ones through `fileDropOffer`: a title and an icon for its tile, the name extensions it
takes (or anything), the most files it takes at once, and whether it `requiresChooser` (default
`false`). By default it takes anything. Dragging files over the notch asks the pure `FileDropRouter`
where they go. A plugin qualifies only if it takes **every** file of the drag, so a mixed drop goes
only to a plugin that takes anything. Then:

- no plugin qualifies: the drag is refused and nothing expands;
- the plugin whose tab is open qualifies and does not set `requiresChooser`: it keeps the drop;
- exactly one qualifies and does not set `requiresChooser`: the notch opens on it and it gets the
  files;
- several qualify, or the winning receiver sets `requiresChooser`: the notch shows a tile for each
  (`host.fileDropChoices`), the one used last first, and the files go to the tile they are dropped
  on. A drop that is not on a tile is refused, because some receivers send files out of the Mac,
  and `receiveDroppedFiles(_:into:)` checks the offer again before it hands anything over.

The tiles are SwiftUI drop targets that only ever answer "copy". The chooser disappears when the
drag ends, the notch collapses or the Command Palette opens. The core reads the URLs of a drag but no
file, and knows nothing else about them. It never answers a drag with "move", because the source
might then delete the original.

**Global shortcut.** The Command Palette supports an optional, user-configurable global shortcut
(`CORE-07`, unset by default; recommended preset `⌥⇧Space`) backed by Carbon
`RegisterEventHotKey` via the shared `MacInputPanelCore` `CarbonHotkeyBridge`, which requires no
Accessibility permission. `GlobalShortcut` and `GlobalShortcutController` live in pure Swift and
reject bare keys, Shift-only chords, modifier key codes, unsupported key codes and reserved
single-Command system shortcuts (`⌘Q`, `⌘W`, `⌘H`, `⌘M`). `NotchSettings.Values` sanitizes corrupt
persisted values back to `nil`. Pressing the shortcut calls `toggleCommandPalette()`. While recording
a new shortcut in *Settings › General*, `ShortcutRecorderView` delegates capture state and its local
`.keyDown` monitor to `ShortcutRecorderModel` (weakly captured, cleaned up synchronously on exit
or `isolated deinit`) and suspends the active global registration until capture finishes, is
cancelled (Escape or focus loss) or cleared (Delete). `shutDown()` unregisters synchronously and
drops late callbacks.

All four Carbon global hotkeys share `MacInputPanelCore`'s `CarbonHotkeyBridge` with distinct
four-character signatures (`CarbonHotkeySignature`) and require zero Accessibility permission:
`"NHCP"` (`0x4E48_4350`, Command Palette), `"NHVC"` (`0x4E48_5643`, Voice Capture), `"NHLN"`
(`0x4E48_4C4E`, Launcher), and `"NHMM"` (`0x4E48_4D4D`, Mic Mute).

## 6. Permissions

1. The manifest declares every permission the plugin may ever request. Settings shows the list.
2. `start()` never prompts. The prompt waits for the user's first use of the feature.
3. The prompt goes through `context.requestAccess(to:using:)`, which refuses inactive plugins and
   undeclared permissions. If the plugin is disabled while the prompt is open, the grant is discarded.

```swift
let isAllowed = try await context.requestAccess(to: .camera) {
  await AVCaptureDevice.requestAccess(for: .video)
}
```

The plugin supplies the system call, so the core never links AVFoundation, EventKit or Security.
Accessibility, Screen Recording and the Keychain go the same way (Voice Capture asks for
Accessibility after the first *Insert into Active App* press, Clipboard & OCR for Screen Recording
after the first *Recognize Text from Screen*; the user-facing list is the README's *Permissions*
section). A plugin that reads only a device flag needs none: Meeting Status and Disks declare no
permission.
Built-in plugins share the app's process, so this boundary is enforced by API design and review, not
by a sandbox. Untrusted external plugins need process isolation (epic E8).

## 7. Persistence

Preferences are small `Codable` values in `UserDefaults`, namespaced per plugin. Unknown or damaged
values fall back to defaults one by one. Clipboard history does **not** use SwiftData: it is stored
as JSON (`history.json`) plus image blobs (`images/<UUID>.png`) by `FileClipboardStorage` in
`Sources/PluginClipboardOCR/ClipboardServices.swift`, written atomically into a `0600` sibling file
inside a `0700` directory with symlink checks. **SwiftData is used only by `PluginTasksPlanner`**,
which owns its `ModelContainer` created in `start()`. Credentials go only to the Keychain.

## 8. Calendar plugin

- **EventKit stays in one file.** `EventKitSource` is the only code that imports it. It copies events
  into `Sendable` values; everything else works on those and is tested on Linux.
- **One wait, no polling.** `Agenda` is computed for a moment and knows when it changes next: an event
  enters its lead time, starts or ends. The model sleeps until then, or until midnight, when the
  week moves on. `EKEventStoreChanged` triggers a reload; bursts are merged.
- **Two activities.** The meeting in progress and the next one are separate, so back-to-back meetings
  never hide each other's **Join** button. A meeting without a link disappears once it starts.
- **Links are untrusted input.** Anyone can send an invitation, so only `MeetingLink` can be opened.
  It exists only for `https` URLs (`http` is upgraded) on a known provider's host whose path is a
  meeting. Self-hosted Jitsi and Webex on custom domains are therefore not recognized.

## 9. File Shelf plugin

The shelf keeps references to files, never copies, and forgets them on quit. Only the paths of pinned
folders are stored. Nothing watches the files: their state is read when the shelf appears and before
they are used. Dragging a file out writes its original URL to the pasteboard through AppKit, because
SwiftUI's `onDrag` would hand over a copy made in `~/Library/Caches`.

Archives are handled by `/usr/bin/zip` and `/usr/bin/unzip`, launched with an argument array and an
environment of their own. The rules:

- Work happens in a private folder on the destination's volume. Only a finished result is moved to
  the user's folder, under a name that is still free.
- Before extraction, the central directory is parsed directly. Absolute names, "..", entries below a
  symbolic link, encrypted entries and ambiguous archives are rejected.
- After extraction, every symbolic link must stay inside the extracted folder. Folders whose
  permissions prevent checking this are rejected.
- The quarantine mark of a downloaded archive is copied to its contents, so Gatekeeper still works.
- Cancelling the job or disabling the plugin kills the tool at once with `SIGKILL`. A child process
  inherits blocked signals from a concurrency thread, so it would never receive `SIGTERM`.

## 10. Media

```mermaid
graph LR
  Spotify[PluginSpotify] -->|attach in start, detach in stop| Coordinator[MediaCoordinator]
  Music[PluginAppleMusic] -->|attach in start, detach in stop| Coordinator
  Coordinator --> Provider[MediaProvider]
  Provider -.-> Scripted[ScriptedPlayerProvider]
  Scripted --> Bridge[PlayerBridge]
```

`PluginMediaCore` is a library, not a plugin. `NotchHubApp` creates one `MediaCoordinator` and hands
it to every media plugin. With no plugin enabled, the coordinator holds no provider,
observer or task.

- **Provider.** A `MediaProvider` reports `MediaProviderState` through a callback, not a stream, so
  `stop()` is synchronous and nothing can arrive after it. A new source, such as YouTube Music or a
  MediaRemote adapter, is one more provider in its own plugin.
- **Time.** `PlaybackSnapshot` holds a position *at a date* and a rate. The UI and the Live Activity
  derive the current position from it, so nothing ticks.
- **Active source.** The source that most recently started playing, or the one the user picked since.
  Only this source has a Live Activity, published through the context of its own plugin.
- **Changes** come from the players' distributed notifications. The players do not announce every
  seek, so while a track plays the provider also reads the state shortly after the expected end of
  the track, and at least every 30 seconds. It never does so while the player is paused or closed,
  or without Automation access.
- **Commands** run `/usr/bin/osascript` with a constant script. Text goes in as arguments and is
  never inserted into the source. The effect is shown at once and read back after 1.5 seconds,
  because the players report the old state right after a command.
- **Automation access** is requested when the user presses *Connect*, never in `start()`. Until then,
  notifications still provide the track and the playback state.
- **Artwork** is loaded when a view shows it, and (since PR #139) once per track for the active
  source while it plays, so that the compact notch can draw the thumbnail described in §4 even
  when the Music tab is closed. Spotify supplies an HTTPS URL, and the cover is downloaded from
  it. This is the only network request; Music exports the cover locally.

**The queue (`PLG-MEDIA-03`, PR #118; `PLG-MEDIA-08`, `#69`, PR #136).** The shared model is
`MediaSession.upNext` (capped at `MediaSession.maximumUpNextCount = 50`) in `PluginMediaCore`,
driven by `MediaQueueProvider` (`observeQueue(onChange:)`, `queueVisibilityDidChange(isVisible:)`,
`canPlayQueuedTrack`, and `playQueuedTrack(_:at:)`) via `MediaCoordinator.setQueueVisible(_:for:)`.
`NowPlayingView.UpNextList` renders clickable rows fitting the `608 × 192 pt` expanded notch
(`maxHeight: 40` vertical scroll).

- **Spotify (`PluginSpotify`):** OAuth Authorization Code + PKCE with the user's own Client ID
  (§28.1, §28.2). Remains read-only (`user-modify-playback-state` is not requested).
- **Apple Music (`PluginAppleMusic`):** reads upcoming tracks from `current playlist` when shuffle
  is off and returns an honest empty queue when `shuffle enabled` is true, using `\u{1E}` record
  and `\u{1F}` (`PlayerScript.fieldSeparator`) field delimiters, `apple-music-db:<int>` IDs passed
  via `argv`, and cap `50`. Clicking a row skips via `argv`.
- **YouTube Music (`PluginYouTubeMusic`):** extracts up to `50` queued DOM items inside the
  single `stateJavaScript` call (zero extra polling), skips via `playQueueItemScript(at:in:)`
  passing the index through `argv`, and clears the queue (and refuses skips) in
  `YouTubeMusicFallbackProvider.emitEffectiveQueue()` whenever fallback playback is active.

The private MediaRemote framework is not a foundation: Apple restricted it in macOS 15.4.

**`PluginYouTubeMusic`** is a provider like the others, with two sources behind one source ID:

- The direct provider reads the YouTube Music tab in Safari or Chrome through Automation, after the
  user presses *Connect*. An optional floating mini-player follows the host's theme and its
  screen-capture privacy setting without importing `NotchCore`.
- The fallback is an optional [`mediaremote-adapter`](https://github.com/ungive/mediaremote-adapter)
  that the user installs and points to in the plugin's settings. Nothing is downloaded or run
  until then. A composite provider is attached to the coordinator, so the two sources cannot
  overwrite each other's commands or end the plugin's Live Activity early.

**`PluginLyrics`** observes the coordinator's active source and looks the track up in LRCLIB.

- **No polling.** While synchronized lyrics play, at most one sleeping task waits for the next line,
  adjusted for the playback rate. Paused, idle and unsynchronized lyrics have no timer.
- **One network host.** Requests go to LRCLIB over HTTPS only, with enforced host, transport and
  size limits. The title, artist, album and duration leave the Mac, so the settings say so. Nothing is requested
  while the plugin is off, because `stop()` cancels every task.
- **Cache.** A bounded in-memory LRU cache with an optional copy on disk. Cached files are opened
  without following links and are rejected when they were tampered with.
- **Surfaces.** The expanded tab, a Live Activity with the current line, an optional strip, and a
  pop-out window. Clicking a line seeks the player.

## 11. Dev Hub

Three plugins turn a Jira ticket into code. [`docs/DEV_HUB.md`](docs/DEV_HUB.md) covers the setup, the
Keychain schema and the security invariants.

```mermaid
graph LR
  Jira[PluginJira] -- WorkspaceService.start --> Work[PluginWorktreeOpenSpec]
  Work -- AgentService.run --> Agents[PluginAIAgents]
```

**Finding each other.** Plugins cannot import one another, so `DevHubCore` defines the protocols
`WorkspaceService` and `AgentService`. The app creates one `DevHub` object and passes it to the three
factories. A plugin connects its service in `start()` and disconnects it in `stop()`, so a missing
service means exactly that its plugin is off. The core is not involved.

**Ownership of work.** `AgentsModel.run` starts the agent with its own plugin's `context.run`, even
though another plugin asked for it. Disabling either plugin therefore stops the agent.

**Processes.** `ProcessRunner` is the only code that starts programs. It takes an executable and an
argument array; there is no shell anywhere. Cancelling the consuming task sends `SIGTERM` to the
program's process group before returning, which also works while the app quits, and `SIGKILL` after a
grace period. Output is read on one thread per program: the event loop below `readabilityHandler` and
`DispatchIO` lost data and crashed in tests on Linux.

**Agents.** All CLIs write newline-delimited JSON, but neither the flags nor the event schemas are the
same. Each format has a decoder that maps it to `AgentEvent`. Unknown events are skipped, and a
malformed line becomes a diagnostic. `CodexEventDecoder` (`PLG-DEV-05`, PR #102) decodes
`codex exec --json -- <prompt>` (`RunnerTemplate.codex`), tracking item lifecycles across lines,
keeping the turn's last `agent_message` for `turn.completed`, and ignoring internal `reasoning`
items to match `ClaudeEventDecoder`.

```swift
protocol AgentRunner: Sendable {
  func events(for run: AgentRun) -> AsyncThrowingStream<AgentEvent, any Error>
}
```

**Custom agents (`PLG-DEV-07`, PR #116).** A user can define an agent in *Settings › Plugins › AI
Agents › Custom Agents* (`CustomAgentDefinition`: name, absolute executable path, an argument array of
templates, environment variable names to pass through). `CustomAgentRunner` reuses `ProcessRunning`,
cancellation and teardown of the built-in pipeline, and a generic line decoder turns output into
progress and the last lines into the result. The rules, all pure Swift and tested with hostile text,
are in §28.5.

**Workflow.** OpenSpec's propose workflow always ends after planning, so *Propose + Apply* is two
agent runs. The proposal on disk, not the agent's answer, decides whether the first one succeeded.

## 12. Call tools

`PluginCameraMirror` and `PluginMicMute` help before and during a call. Each keeps its system
framework in one file (`AVFoundationCamera.swift`, `CoreAudioMicrophone.swift`) behind a small
protocol (`CameraSource`, `MicrophoneControl`), so the state logic is tested on Linux with mocks.

- **Camera Mirror never starts by itself.** The session is created and started only when the user
  presses *Start Mirror*. It is stopped when the preview view disappears (another tab, the notch
  collapsing), on *Stop*, on an interruption, and in `stop()`. A permission prompt or a start that
  finishes after the plugin was disabled is discarded and leaves the camera off. The Camera prompt
  appears only on that first press, through `context.requestAccess`. There is deliberately no
  palette command that starts the camera, because it could run with no visible preview.
- **Microphone Mute needs no permission.** It changes a CoreAudio property of the default input
  device and records nothing, so the manifest declares none. Devices without a mute switch are
  muted by setting the input volume to zero and restored afterwards. It does not poll: listeners on
  the default-device property and on the current device report changes, including mutes made in
  other apps. `stop()` removes every listener. A device muted through its volume keeps volume zero
  if the plugin is disabled meanwhile, and unmuting later restores full volume instead of the old
  level, because the level is remembered in memory only. While muted, a Live Activity with an **Unmute**
  button shows in the compact notch. An optional, user-configurable Carbon global shortcut
  (`PLG-CAM-02`, PR #103; `MicMuteShortcut` + `CarbonMicMuteHotkeyRegistrar`, signature `"NHMM"` /
  `0x4E48_4D4D`, recommended `⌥⇧M`, unset by default, zero Accessibility permission) toggles mute
  and is suspended while recording a new shortcut in settings.

`PluginMeetingStatus` (`PLG-COM-02`, PR #120) answers "is the user in a call?" without listening.
Details in §28.3.

## 13. System plugins

Three independent plugins (`PluginSystemHUD`, `PluginKeepAwake`, `PluginBattery`) expose system
controls and status without requesting macOS permissions or polling while idle:

- **`PluginSystemHUD`** observes CoreAudio default output volume/mute via
  `AudioObjectAddPropertyListenerBlock` and public IOKit display brightness: `IODisplayConnect`
  is tried first (read/write), falling back to read-only `AppleARMBacklight`, while
  `AppleARMBacklight` is observed via `IOServiceAddInterestNotification`. It does not load private
  frameworks (`DisplayServices`, `CoreBrightness`) or open `IOHIDManager`, so keyboard backlight is
  reported as unavailable on hardware that exposes no public IORegistry control. Transient overlays
  auto-dismiss via a single sleeping task.
- **`PluginKeepAwake`** creates `IOPMAssertionCreateWithName` (`PreventUserIdleDisplaySleep` /
  `PreventUserIdleSystemSleep`) paired with `ProcessInfo.beginActivity`. Switching presets or modes
  acquires the new assertion before releasing the previous one. Indefinite sessions hold no task;
  timed sessions hold one skew-safe expiration task.
- **`PluginBattery`** reads `IOPSCopyPowerSourcesInfo` and optional `AppleSmartBattery` wattage,
  and observes changes via `IOPSNotificationCreateRunLoopSource`,
  `NSProcessInfoPowerStateDidChange`, and `NSWorkspace.didWakeNotification`.

`PluginDisks` (`PLG-SYS-04`, PR #115), the fourth system plugin, is in §28.3.

Each macOS bridge removes its CoreAudio listener blocks, detaches and invalidates its
`CFRunLoopSource`, releases IOKit objects and power assertions, and unregisters notification
observers synchronously in `stop()` (and again defensively in `isolated deinit`).

## 14. Pull Request monitor

`PluginGitPRMonitor` shows the user's open GitHub pull requests with their CI status and the reviews
people requested. [`docs/PR_MONITOR.md`](docs/PR_MONITOR.md) covers setup and the token's scope.

```mermaid
graph LR
  Plugin[GitPRMonitorPlugin] --> Model[PRMonitorModel]
  Model -->|one sleeping task| Provider[PullRequestProvider]
  Provider -.-> GitHub[GitHubProvider]
  GitHub --> Parser[GitHubParser]
  GitHub --> HTTP[PRHTTPClient]
  Model --> Planner[PRActivityPlanner]
  Model --> Schedule[PollSchedule]
```

- **No traffic until asked.** `start()` touches neither the network nor the Keychain. Only after the
  user saved a token (`isConnected`) does it start a task, which reads the Keychain once, so a
  returning user may see the system prompt right after launch. This is the one deliberate bend of
  rule 2 in section 6: the user already opted in by saving the token. Every Keychain read goes
  through `context.requestAccess(to: .keychain)`, and a denied or unreadable item stops polling
  instead of asking again. Disabling the plugin cancels the poll task through the
  context, so a response that arrives later cannot publish anything.
- **One task, no timers.** Polling is a loop in `context.run`: poll, ask `PollSchedule` how long to
  wait, sleep. Settings edits restart it after a two-second pause, so typing makes no request per key.
- **Conditional requests.** `GitHubProvider` stores each response's `ETag` per URL and sends
  `If-None-Match`. `304 Not Modified` answers do not count against the rate limit, and the cached
  body is reused. The cache lives and dies with the provider, which is recreated for a new token.
- **Rate limits.** The provider remembers `x-ratelimit-remaining` and `-reset`, and refuses to send
  while the quota is empty. `PollSchedule` waits for the reset when few requests remain, backs off
  exponentially (up to 15 minutes) on other errors, and stops on a missing or rejected token.
- **Sequential, bounded.** A poll runs two searches and then three requests per authored pull
  request (details, check runs, combined status), at most 20 of them. They are sequential so the
  burst stays small and tests are deterministic.
- **CI aggregation.** Failing beats pending beats passing. GitHub reports a combined status of
  `pending` when a commit has no statuses at all, so an empty status list is ignored.
- **Activities.** Failing CI is `timeSensitive`; running CI and unread review requests are
  `standard`; all green is `ambient`. Drafts are left out of the CI summary. A review request is
  unread until the user leaves the tab, and one that disappears and returns is unread again.
- **The token** is only in the Keychain (`dev.notchhub.gitprmonitor` / account `github.com` for
  GitHub; `dev.notchhub.gitprmonitor.gitlab` / account `gitlab` for GitLab) and in the provider's
  memory. It goes into the `Authorization` (GitHub) or `PRIVATE-TOKEN` (GitLab) header only, error
  messages are stripped of it, and redirects are refused so it cannot reach another host.
- **Links are untrusted input.** Only `https://github.com/…` (or the configured validated GitLab
  origin) URLs without credentials or an unexpected port are parsed, and the model checks again
  before opening one.
- **GitLab REST API v4 (`PLG-DEV-08`, PR #104).** `GitLabProvider` and `GitLabParser` implement
  `PullRequestProvider` alongside `GitHubProvider`. `PRMonitorConfiguration.validatedGitLabBaseURL`
  defaults to `https://gitlab.com` and accepts only HTTPS origins without paths (other than a single
  trailing `/`), queries, fragments, credentials, backslashes, `localhost`, or IP literals. It calls
  `/api/v4/user`, `/api/v4/merge_requests`, and `/api/v4/projects/<encoded>/merge_requests`, caps
  responses at 2 MiB, refuses redirects, and tracks `connectedProviders` independently so switching
  providers never touches the other provider's Keychain item.

## 15. Clipboard & OCR

`PluginClipboardOCR` keeps a local clipboard history and recognizes text in images, offline. The
history is a pure value type (`ClipboardHistoryStore`) that deduplicates, applies retention, pins and
searches; search folds case and diacritics, including the Polish `ł`.

- **Metadata first.** The plugin reads only the pasteboard's change count and types until
  `ClipboardPrivacyFilter` has decided that the copy is not a secret or a transient item, for
  example from a password manager. Only then does it read the payload.
- **Polling is adaptive.** It follows app activation and system sleep and wake, and is off while the
  plugin is off or capture is paused.
- **OCR** uses Vision on the device, with a language preset. Images have limits on their size and
  on their pixel count.
- **Everything is injectable** through `ClipboardServices` (pasteboard, storage, image processor,
  text recognizer, clock), so the tests and the README screenshots never touch the real clipboard.
- The plugin also takes one dropped image file (`FileDropReceiver`, as "Recognize Text"), by the rules
  of file drops in §5.
- **Recognize Text from Screen (`PLG-UTIL-07`, PR #114).** A toolbar button and the palette command
  `clipboard.ocr.screen` open a dimmed overlay on every display; the user drags a rectangle. The
  region is captured once with ScreenCaptureKit (`SCScreenshotManager.captureImage`, the overlay's
  windows excluded, Retina-sharp) and read by Vision on the device, using the language preset of the
  file OCR. The `CGImage` lives in one task and is released on success, failure, cancel and `stop()`:
  no PNG encoding, no temp file, nothing sent. The text is copied only when the user presses *Copy*,
  and that write is marked as our own so the history does not record it. The manifest now declares
  `.screenRecording`, requested through `context.requestAccess` only after the user triggers the
  command and only if `CGPreflightScreenCaptureAccess()` is false; a second trigger while the system
  prompt is open is ignored, and a denial shows *Open System Settings* and *Try Again*. The overlay
  follows the host's *Hide from screen capture* setting, read each time it opens (a closure from
  `BuiltInPlugins.swift`). Pure logic (`ScreenOCRGeometry`, `ScreenOCRTextProcessor`, `ScreenOCRModel`
  with generation guards after every `await`) compiles on Linux; AppKit, ScreenCaptureKit and the
  overlay are under `macOS/` behind injected protocols. Vision is therefore used by two modules:
  this one and `PluginColorPickerQR` (QR codes).

## 16. Accessories and hardware

Three plugins read the machine through public APIs only. None of them prompts at `start()`.

- **`PluginBluetoothBattery`** (permission `.bluetooth`). `start()` reads `CBManager.authorization`
  and never prompts; IOBluetooth is touched only when access is already granted, and the prompt comes
  from the *Connect Bluetooth* button through `context.requestAccess`. Connect and disconnect arrive
  as IOBluetooth notifications. The battery comes from the IORegistry (`BatteryPercent` on the HID
  service) and is read only while an accessory is connected: at once, then after 3 s, 18 s and 78 s
  (HID services attach late), then every 5 minutes, because nothing announces a change. Devices
  without such an entry, AirPods among them, show *Battery unavailable*: their levels need private
  API. Alerts fire once per crossing with a 5-point hysteresis; a connect notice lasts 6 s and a
  low-battery alert 60 s, and a device that flaps is announced at most once in 30 s.
- **`PluginSystemMonitor`.** CPU, memory, GPU, network and disk come from `host_processor_info`,
  `host_statistics64`, `getifaddrs`, `statfs` and the IOKit accelerator statistics, behind a
  `SystemMetricsProvider`. Sampling is every second only while the view is on screen (it reports
  `onAppear` and `onDisappear`); otherwise only the enabled overload rules are sampled, every 5 s,
  and with every rule off and the view closed no task exists. The detector (`OverloadDetector`:
  threshold, sustained time, hysteresis, cooldown) is plain Swift. A Live Activity exists only while
  an alert is raised and is never published per sample. Thermal pressure (PR #138) is the OS's
  coarse `ProcessInfo.thermalState` (`ThermalState`: nominal, fair, serious, critical), read
  through `ThermalStateMonitoring` once at start and then from
  `thermalStateDidChangeNotification`, so nothing polls. The view's *Thermal Pressure* footer always
  shows it; an opt-in `thermalAlertEnabled` setting (default off) also publishes a Live Activity at
  serious or critical, dismissable until the state drops or reaches critical. It is never a
  temperature or fan speed.
- **`PluginHardwareAlerts`.** Two checks, each with an observer that exists only while the check is
  on: a charger that cannot keep up (`AppleSmartBattery` power telemetry against the adapter's rated
  watts, confirmed by three re-reads) and a USB device connected slower than the best link seen
  before for the same vendor and product id (a baseline learned locally, no serial stored). It does
  not judge a device it has never seen at full speed, because the public registry cannot tell a slow
  cable from a slow device, and it does not read Thunderbolt links. `AlertCenter` allows one alert per
  kind and device per connection, with a cooldown across replugs.

Every bridge to IOKit or IOBluetooth is released synchronously in `stop()`; late callbacks are
dropped.

**Thermals & fans spike (`PLG-SYS-02`, PR #134).** [`docs/spikes/apple-silicon-thermals-fans.md`](docs/spikes/apple-silicon-thermals-fans.md)
records **NO-GO** for undocumented die temperatures and fan RPM (`AppleSMC`, private
`IOHIDEventSystemClient` event APIs, `sudo powermetrics`) in default built-in plugins, **Scoped GO**
for event-driven `ProcessInfo.thermalState` (`0.0%` idle CPU), and notes the out-of-process
`.notchplugin` escape hatch. Live probe on `Mac17,8` (`Apple M5 Pro`, `macOS 27.3.1` / `26C91`):
`AppleSmartBattery` exposes neither `Temperature`, `VirtualTemperature`, nor `kIOPSTemperatureKey`,
and both `IOPMCopyCPUPowerStatus` and `IOPMGetThermalWarningLevel` returned `-536870160`
(`kIOReturnNotFound`). No production code was added.

## 17. Audio

- **`PluginAudioOutput`** lists the output devices with their transport and marks the default one; a
  click, or a Command Palette action, sets the default and system output. CoreAudio property
  listeners report changes made elsewhere, so there is no polling, no task and no Live Activity. The
  waveform's own private aggregate device is never listed.
- **`PluginAudioWaveform`** (permission `.audioCapture`) draws the system audio with a Core Audio
  Process Tap. `start()` creates nothing. The *System Audio Recording* prompt appears only after the
  user presses *Connect*; macOS has no public API for the answer, so *Connect* records an opt-in, and
  if a player is playing but only exact zeros arrive for about 3 s the view says so and offers *Open
  Settings*. Capture runs only while the plugin is connected, a visible surface needs it, and a player
  is playing (or none is attached); a pause has a 1.5 s grace and hiding the surfaces tears the tap
  down. `CompactVisualizerMode` (`PLG-MEDIA-09`, PR #135) defaults to **`.off`** and adds opt-in
  `.decorative` and `.live` compact-notch modes behind dual visibility in `CaptureGate`
  (`isExpandedVisible || isCompactVisible`), publishing once with `priority: .ambient` and
  `relevantContexts: []`, zero per-frame `publish()`, honest decorative copy, an explicit battery
  note in `WaveformSettingsView`, the duplex headset refusal retained, and zero fake fallback on
  silence.

The tap builds on the shared `CoreAudioTapCore` module (`CoreAudioTapUtilities.swift`: output
device lookup, format reading, private aggregate device creation, process tap creation, ordered
teardown helpers, `CoreAudioCaptureAccessProbe`, and `CoreAudioDefaultOutputRouteObserver`):
`ProcessTap.swift` holds the backend protocol and `ProcessTapSession`, which always runs `stopIO`,
`destroyAggregateDevice` and `destroyTap`, in that order, on `stop()`, on a failed start and in
`deinit`; `SampleRing.swift` is the hand-over from the real-time thread;
`macOS/CoreAudioProcessTap.swift` is the only file in the plugin that calls Core Audio. The IO
block allocates nothing, takes no lock and uses no Swift concurrency: the ring is an array of
atomics read through a sequence counter. The aggregate device lists the default output as its clock
only when that device has no input streams, because an aggregate starts every input stream of its
sub-devices and would switch on the microphone of AirPods and USB headsets. Nothing here has been
run against a real tap, so the first run on hardware is still open.

## 18. AI Quota

`PluginAIQuota` shows how much of their limits the user has used and warns near a threshold (80% by
default). The providers share no API, so each source sits behind a `QuotaProvider`, and only
providers with a legitimate source ship:

| Provider | Source |
| --- | --- |
| GitHub Copilot | The billing usage REST API with a token the user saves |
| Claude | The Admin API cost report, for API organizations only, as spend against a budget the user sets |
| Codex | `rollout-*.jsonl` session logs in a folder the user chooses; only the numbers are read |
| Cursor, Gemini | Not supported: no source for an individual user that does not need a web session or another app's credentials |

Keys live in the Keychain and only in the request header of their own provider's fixed host; the
request is HTTPS, redirects are refused and the response is capped. `start()` begins one task per
provider that is both enabled and configured and does nothing else: no Keychain, network or file
access otherwise. Polling is every 5 minutes at the fastest, with backoff and the server's rate-limit
headers respected. There is one Live Activity, and it exists only while a limit is over the
threshold and the user has not seen it. The response shapes come from the public documentation and
were tested against fixtures, not real accounts.

## 19. Downloads, Weather, Bookmarks and Tasks

Four everyday plugins, each behind protocols that the tests replace. None of them prompts at
`start()`, and each declares what it may ask for.

- **`PluginDownloadsActivity`** (permission `.downloadsFolder`). The folder is protected, so nothing
  touches it before the user pressed *Connect*; the first access goes through
  `context.requestAccess` and is what makes macOS prompt. A `DispatchSource` on the folder reports
  added, removed and renamed entries but not growth, so one sleeping task reads the sizes of the
  tracked partial files once a second while at least one download runs, and no task exists
  otherwise. A pure `DownloadsTracker` recognises the partial formats (Safari `.download` bundles with
  the expected size in their `Info.plist`, `.crdownload`, `.part`, `.partial`), follows the rename to
  the final name and treats a partial that vanishes without a final file as cancelled. A percentage is
  shown only when the expected size is known. At most two download activities are published, more
  are summarized in one. A finished file is a drag source for its original URL, after its existence is
  checked. Only names and sizes are held, in memory.
- **`PluginWeather`** (permission `.location`). Open-Meteo forecast and geocoding over HTTPS, no key.
  Hosts are matched exactly, every redirect is refused, the response is capped at 256 KiB, and the only
  coordinate type that can reach a URL rounds to two decimals. A pure `RefreshState` decides when to
  fetch: 30 minutes after the last good answer, with backoff after failures, the server's rate limit
  and a minimum spacing, and a single sleeping task exists only while the view is visible and a place
  is set. `WeatherDisplay` never shows old data as fresh: it adds an age and a badge, and does not show
  data older than 24 hours. The city is chosen in Settings, because the notch panel is never the key
  window and cannot hold a text field. *Use my location* is one request after a press; the location
  manager lives only inside it. There is no Live Activity, because one would have to refresh while
  hidden.
- **`PluginBookmarks`** (permission `.automation`). The active tab is read by one of four AppleScripts
  that are string literals taking no argument, run through `osascript -e` without a shell, so nothing
  can be put into script text. The answer is parsed as data and its URL is validated (`http` and
  `https` only, no credentials) on capture, on load and before opening. Only a browser that is
  already running is asked, and never launched. The library is a JSON file in Application Support
  (directory 0700, file 0600, written atomically, symbolic links refused); a file that cannot be read
  is set aside and never overwritten. Search is plain Swift, ignores case and diacritics, and
  ranks title over tags over URL over note. The plugin makes no network request.
- **`PluginTasksPlanner`** (permissions `.calendars`, `.reminders`). Tasks and notes live in SwiftData in the app's
  Application Support folder, with CloudKit off and a versioned schema with a migration plan, behind
  a `TaskStore` protocol; the planning logic is plain Swift over that protocol. Calendar events are
  read-only context behind a `PlannerEventSource`, and calendar access is requested only after
  *Connect Calendar*; without it the planner still works with tasks alone. Apple Reminders
  (`PLG-UTIL-03`, PR #106) sits behind `PlannerReminderSource` / `EventKitReminderSource` (no-op on
  Linux) for reading open/due reminders, creating reminders, toggling completion, and receiving
  coalesced store-change notifications, requested only after pressing *Connect Reminders*. Week
  boundaries come from an injected calendar and clock. Quick-add works from the Command Palette and
  from a small panel hidden from screen capture. `TaskCapture` is the small entry point through which
  the planned voice plugin can add a task or a note by command, without importing this plugin.

## 20. Offline tools, files and terminal (Waves 4 and 5)

Waves 4 and 5 added 15 plugins and **no SDK or core API**: they use what exists (the file-drop offer
of §5, `context.requestAccess`, commands, Live Activities). The only shared files they touched are
`Package.swift`, `BuiltInPlugins.swift`, `Packaging/NotchHub.entitlements` and
`Packaging/Info.plist.template` (§24). Every plugin keeps its decisions in plain Swift behind
protocols that the tests replace, and the screenshots of the README use the same fakes. None of them
prompts, binds a socket, creates a tap, runs a process or touches the network at `start()`.

- **`PluginFileConverter`** (no permission). It takes dropped files and converts them offline: images
  through ImageIO (PNG, JPG, HEIC, WebP, where the system can encode them), video and audio through
  AVFoundation (MP4, M4A, GIF and GIF to MP4), documents through PDFKit and CoreText (PDF to TXT;
  TXT, Markdown and RTF to PDF; RTF to TXT) and MP3 through a local `ffmpeg` that the user points to. A pure
  `ConversionPlanner` decides which targets a batch shares. `LocalOutputWorkspace` keeps outputs in a
  per-session folder (mode 0700, created on first use) and opens every input with `O_NOFOLLOW` and a
  size cap; `FFmpegRunner` never uses a shell, restricts the protocols and spawns with
  `posix_spawn` in its own process group, kills the group on cancel and in `stop()`, and waits with
  `waitid(WNOWAIT)` so that a recycled PID is never signalled. Its offer is the 19 extensions it can
  read and at most 10 files. Hardening 1 (PR #125) added limits for what a hostile file can cost: still
  images up to 16 384 px per side and 64 MP, GIF frames up to 8 192 px and 16 MP, checked from the size
  that ImageIO reports from the header *before* the pixels are decoded (a missing size is refused
  too); `-format_whitelist` before `-i` so that `concat`, `hls` and playlist demuxers are refused;
  RTF decoded off the main actor; 500 pages at most for TXT, Markdown and RTF to PDF; a partly failed
  batch drops the inputs that already produced a result; and the drag source offers only `.copy`. The
  `waitid` loop retries only `EINTR` (`ECHILD` is reported without signalling the PID, any other error
  kills the group), as in Shortcuts and Notch Terminal, which also got a per-cycle byte cap on the
  output drain and an `EINTR` retry in `waitpid`.
- **`PluginQuickCalc`** (no permission). A hand-written recursive-descent evaluator (never
  `NSExpression`), eight unit families and a currency converter with bundled, user-editable reference
  rates. The one network call is a manual *Refresh* behind a setting that is off: a pinned HTTPS URL
  on `api.frankfurter.dev` (`/v2/rates`), redirects refused, an ephemeral session, a 64 KiB cap. The input panel is
  hidden from screen capture by default.
- **`PluginColorPickerQR`** (permission `.screenRecording`). The eyedropper is `NSColorSampler` and
  needs no permission. *Scan QR on Screen* asks through `context.requestAccess`, takes a
  ScreenCaptureKit screenshot that excludes Notch Hub and detects codes with Vision. A payload is
  never opened by itself; `ValidatedQRURL` accepts only `http` and `https` without credentials,
  re-validates on *Open* and warns about non-ASCII hosts.
- **`PluginTranslate`** (no permission). Apple's `Translation` framework, used only through
  `TranslationSession(installedSource:target:)` after `LanguageAvailability`, so a missing language
  pack is an error message and never a download. Dictionary Services supply short lookups. Text,
  results and a 20-entry history stay in memory and are cleared in `stop()`; the clipboard is read
  only on *Translate Clipboard*.
- **`PluginShortcuts`** (no permission). Lists and runs Apple Shortcuts with `/usr/bin/shortcuts`
  (`list`, `run -- <name>`), without a shell, through the same spawn, process-group and `waitid`
  pattern as the converter, with 256 KiB of captured output. The list is read on the first view or on
  *Refresh*, never at `start()`. Pinned names are validated and become Command Palette entries whose
  keys are base64url of the name.
- **`PluginNotchTerminal`** (no permission, category *developer*). Runs a command only after the user
  pressed *Run Command…* (or re-ran a pinned or recent one). `TerminalCommandParser` makes an argv
  without interpolation; `/bin/zsh -c` is an explicit setting, and each pinned or recent entry
  remembers the mode it used and refuses to run if it differs. The environment is rebuilt from
  `PATH`, `HOME`, `USER`, `LANG`, `TERM=dumb` and `TMPDIR`. Output is capped at 256 KiB and stripped of
  escape sequences and bidi controls before it is shown. History is at most 50 entries in a 0600 file
  in a 0700 folder; the output is saved only if the user turns that on.
- **`PluginCloudUpload`** (permission `.keychain`; depends on `PluginKeychain` and `OAuthLoopback`).
  One dropped file of 43 common document, image, media and archive types, up to 100 MiB, uploaded to
  Google Drive or Dropbox with an OAuth access token that lives only in the Keychain
  (`dev.notchhub.cloudupload.gdrive` and `.dropbox`): either one that the user pasted
  (`oauth-access-token`) or one obtained by *Connect Google Drive* / *Connect Dropbox* (PKCE with the
  user's own client ID, §28.1). The upload starts as soon as the file is
  dropped, so the plugin does nothing without a saved token or a completed sign-in. `URLSessionCloudUploadHTTPClient` pins
  the hosts in the request and again in the response delegate, refuses every redirect, caps the
  response at 256 KiB and sends the token only in the `Authorization` header; share links are
  validated as HTTPS on the provider's host. Drive never gets a `permissions.create` call.
- **`PluginLANShare`** (permission `.localNetwork`, **disabled by default**). A drop creates a
  `Network.framework` listener on one IPv4 address of a network interface and an ephemeral port, never
  `0.0.0.0`, IPv6 or loopback. The address comes from `LANShareAddressSelector`: no loopback,
  link-local, multicast or tunnel interface, and strictly private (RFC 1918) IPv4 addresses only
  (with no fallback to non-private addresses);
  among equals `en0` comes first, then other `en*` interfaces, then any other interface. The URL is `/download/<token>` with 32 random bytes from
  `SecRandomCopyBytes`, compared in constant time; every other request gets the same 404. The HTTP
  parser is strict (8 KiB of headers, no bodies, no pipelining, 5 s deadline, four connections). The
  file is opened with `O_NOFOLLOW` after `lstat`, checked with `fstat` and streamed from that
  descriptor. The server ends after the first completed download (default), a timeout of 1 to 60
  minutes (default 5) or `stop()`. The link is plain HTTP on the local network.

## 21. Per-app audio and the equalizer

Both plugins (permission `.audioCapture`; both depend on `PluginMediaCore` and `CoreAudioTapCore`,
for the equalizer's player binding, the shared `AudioTapExclusionChannel`, and the shared Process Tap
utilities; `PluginEqualizer` also depends on `CallActivityCore`) use a Core Audio Process Tap like
the waveform of §17 and keep its rules: `start()` creates nothing, *Connect* is an opt-in that
survives only for the same build, and teardown is always `stopIO`, `destroyAggregateDevice`,
`destroyTap`. The real-time block is built in a `nonisolated static` function, allocates nothing and
takes no lock; the parameters reach it through atomics (a sequence-counter hand-over for the
equalizer's coefficients).

- **`PluginPerAppAudio`** discovers audio processes through Core Audio property listeners (no
  polling), groups them by bundle ID and taps only an app that is running output and whose volume is
  below 100% or which is muted, with `mutedWhenTapped` so that the original does not play twice. The
  tap goes away when the app is reset, quits or the plugin stops. Preferences are per bundle ID.
- **`PluginEqualizer`** is a five-band peaking biquad (60 Hz to 14 kHz, plus or minus 12 dB) with a
  soft limiter that is an exact identity below 0.9, so *Flat* is bit-for-bit passthrough. Presets
  can be bound to a player (`MediaCoordinator.activeSource`, observed with `withObservationTracking`).
  A global tap that excludes Notch Hub's own process (it fails closed if the process cannot be
  resolved) is torn down while a call is detected (a setting, on by default) from `kAudioDevicePropertyDeviceIsRunningSomewhere`
  of the default input, which needs no microphone permission.
- **They know each other without importing each other.** Per-App Audio posts the Core Audio object IDs
  it taps in a `NotificationCenter` notification (`dev.notchhub.audio.perAppTappedProcesses`, and
  `dev.notchhub.audio.requestPerAppTappedProcesses` to ask again), and the equalizer excludes them from
  its global tap. The two notification names are a contract in two files.
- **Safety rule for headsets.** A default output that is a duplex, aggregate or virtual device is
  refused (`unsupportedOutputDevice`), because an aggregate device starts every input stream of its
  sub-devices and would turn the microphone of a headset on. The private aggregate devices use the
  UID prefix `dev.notchhub.`, which `PluginAudioOutput` hides from its list.

## 22. Voice Capture and its dispatcher

`PluginVoiceCapture` (permissions `.microphone`, `.speechRecognition`, `.reminders`, `.calendars`,
`.accessibility`) turns a sentence in Polish or English into one of seven intents: reminder, calendar
event, task, quick note, timer, bookmark and Keep Awake. Each prompt is requested only when the user
triggers the matching action. `VoiceCaptureMode` has three cases: `.command` (the above), `.dictation`
(insert into the active app, §28.6) and `.recording` (a note that can be summarized and sent to an
agent, §28.6).

- **Transcription** sits behind `VoiceTranscriber`. `AppleSpeechTranscriber` checks
  `supportsOnDeviceRecognition`, sets `requiresOnDeviceRecognition = true` and fails with
  `onDeviceModelUnavailable` rather than fall back to the network. `WhisperCppTranscriber` records a
  16 kHz mono WAV in a 0700 folder (file 0600, at most 30 s), validates the executable and the model
  (a regular, non-empty file that is not group or world writable and not a symbolic link: a Homebrew link has to be given as
  its resolved path), spawns it without a shell via the shared `ProcessSpawn` module
  (`WhisperProcessRunner`, PR `#145`) and deletes the WAV when the run ends. The composite
  uses only the engine the user chose, with no silent fallback to the other.
- **Opt-in `whisper.cpp` model manager (`PLG-VOICE-04`, PR #108).** `VoiceModelCatalog`,
  `VoiceModelManager`, `VoiceModelSHA256`, and `URLSessionVoiceModelDownloader` manage official
  `ggerganov/whisper.cpp` GGML models (`tiny`, `base`, `small`) pinned to Hugging Face LFS SHA-256
  digests and exact byte sizes (`77,691,713`, `147,951,465`, `487,601,967` bytes). Initialization
  creates no directories and performs zero network access. Clicking *Download* streams into
  `<fileName>.part` under `~/Library/Application Support/NotchHub/VoiceModels` (`0700` dir, `0600`
  model files), allows redirects only to HTTPS port 443 without userinfo on `huggingface.co`,
  `*.hf.co`, or single-label `cdn-lfs*.huggingface.co`, verifies exact size and SHA-256 before
  moving into place, cleans up `.part` files on cancel/`stop()`, and refuses symlinks on selection.
- **Intent parsing** sits behind `VoiceIntentParser`. `FoundationModelsIntentParser` uses
  `SystemLanguageModel.default` when it is available, treats the transcript as untrusted data inside
  delimiters and passes the result through `VoiceIntentDTOValidator`; anything invalid, or no model, falls
  back to the pure-Swift `RuleBasedVoiceIntentParser` and its DST-safe relative date parser.
- **Confirmation is a property of the intent.** `requiresConfirmation` is computed from `kind` and
  is always true for a calendar event, a bookmark and Keep Awake, whatever the parser said. `confirm()`
  advances the generation before it awaits, so a double tap or the timeout cannot execute twice.
- **The global shortcut** (⌥ Space, a Carbon hot key) is off by default and never registered at
  `start()` unless the user turned it on; a conflict is shown, not thrown.
- **The dispatcher lives in `Sources/VoiceCaptureWiring`** (Hardening 3, PR #124). The plugin may not
  import `PluginTasksPlanner`, `PluginTimers`, `PluginBookmarks` or `PluginKeepAwake`, so it receives
  a `VoicePluginDispatcher`: five closures built by `VoiceDispatcherFactory.make(hub:)`, each holding
  the hub weakly (`BuiltInPlugins.swift` only calls the factory). Tasks and notes go through
  `hub.plugins.activePlugin(...) as? any TaskCapture` (the protocol of §19). The timer, the bookmark
  and Keep Awake go through `hub.commands.perform`. The command keys are owned by the target plugins
  as public constants (`TimersPlugin.CommandKey`, `KeepAwakePlugin.CommandKey`,
  `BookmarksPlugin.CommandKey`), which the plugins' own registration uses too, and `VoiceCommandRoutes`
  maps every `VoiceTimerKind`, `VoiceKeepAwakeAction` and the bookmark to a `ContributionID` through
  an exhaustive `switch`, so a new case without a route does not compile. `VoiceCommandRoutesTests`
  starts a real target plugin on a real `NotchHub` for each key the dispatcher can emit and requires a
  command registered under exactly that key, so renaming a key in the target fails a test. A disabled
  target answers `unavailable(pluginName:)`, which the view reports. Since PR `#144`, spoken focus
  timer durations are parsed in both Polish and English, clamped to `1...180` minutes, and passed
  through `VoiceCaptureWiring` to `PluginTimers` without mutating the user's saved `focusMinutes`.
- **Dictation insertion, summaries and the agent hand-off** (PRs #121, #122) are described in §28.6.

## 23. Wellbeing, windows and the Teleprompter

- **`PluginCleaningLock`** (permission `.accessibility`). A `CGEvent` tap swallows keyboard and mouse
  input while a full-screen overlay (hidden from screen capture) counts down. It is built to fail
  open: no overlay appears if the tap cannot be created, and the lock ends on five presses of Esc
  within 5 s (auto-repeat is ignored, and the fifth press passes through), on a timeout that is
  clamped to 30 to 300 s (60 by default, never indefinite), when the tap is disabled by the system
  (it is never re-enabled), on Secure Event Input, sleep, screen lock and a display change. The
  failsafe uses a monotonic clock, so changing the wall clock cannot extend the lock. The callback is a
  `nonisolated static` trampoline with a `Mutex`-guarded bridge, and the event mask is explicit.
- **`PluginEyeBreak`**, shown as **Breaks** since `PLG-WELL-01` (PR #117; the manifest id
  `dev.notchhub.eye-break` is unchanged; no permission). A pure scheduler for the 20-20-20 rule with
  several pause reasons (the user, a locked screen, sleep, an active call) and a screen-time summary
  that lives in memory, resets at midnight and excludes the time the Mac was locked or asleep. A call
  is inferred from the running state of the default input device, read-only, with no microphone
  access. The Live Activity exists only while a break is due. The movement half is in §28.3.
- **`PluginWindowSnapping`** (permission `.accessibility`). `WindowSnapGeometry` is plain Swift: ten
  zones, partitions without gaps for odd sizes, the visible frame of the display that holds the window
  and the flip between AppKit's bottom-left and the Accessibility API's top-left origin. The macOS
  bridge skips Notch Hub's own windows, minimized and full-screen windows and attributes that cannot
  be set. The drag-to-top-edge watcher is off by default, is created only on opt-in and is detached in
  `stop()`.
- **`PluginTeleprompter`** (no permission). `TeleprompterPlayback` is a value type with no timer: the
  position is a fraction anchored at a monotonic instant, so changing speed, font size or the hold
  never makes the text jump. The model owns one sleeping task until the end of the script, and only
  while the text really scrolls; views sample the position in a `TimelineView` that is paused
  otherwise. The text is held when no surface shows it or the pointer is over it (if the user wants
  that). One surface is active at a time: the expanded notch tab, or the optional window under the
  camera. The script is a 64 KiB local file (`script.json`, folder 0700, atomic write, symbolic links
  refused) edited in *Settings › Plugins*, because the notch panel never becomes key.
  **Screen capture:** the window under the camera is always `sharingType = .none`. The script drawn
  inside the notch is part of the host's window and follows *Hide from screen capture*, which is off by
  default; the view says so. As in §5, neither is a guarantee against every capture tool.

## 24. What the two waves changed in shared files

- **Two shared files still conflict.** `Package.swift` is moving from directory discovery to an
  explicit `pluginNames` array (plus `pluginDependencies` and the 6-target test split; Item 9,
  Wave 5), and `BuiltInPlugins.swift` registers every plugin at the end of its group. Both
  conflict additively when parallel branches touch the same group. Resolve both by keeping every
  line, then run `swift build`: a plugin whose import, manifest entry, or dependency was dropped
  fails to compile (or fails `PackageManifestCoverageTests`), and one whose registration was
  dropped silently vanishes from the app.
  Dependencies added in these waves: `PluginCloudUpload` on `PluginKeychain` and `PluginEqualizer` on
  `PluginMediaCore`; `PluginPerAppAudio` later gained the same dependency (PR #126). The P2 batch added
  `PluginSpotify` on `PluginKeychain` and `OAuthLoopback`, `PluginCloudUpload` on `OAuthLoopback`,
  `PluginSlack` on `PluginKeychain`, and two non-plugin targets (`OAuthLoopback`,
  `VoiceCaptureWiring`).
  Registration order is tab order. After Waves 4 and 5 each group ended with: everyday, File
  Converter, Quick Calc, Voice Capture, Cloud Upload, Color Picker & QR, Translate, Shortcuts, LAN
  Share and Teleprompter; media, Per-App Audio and Equalizer; developer, Notch Terminal; system,
  Cleaning Lock, Eye Break and Window Snapping. The P2 batch added Meeting Status and Slack at the end
  of everyday and Disks at the end of system. Voice Capture's registration is still more than one
  line, but only because it passes the dispatcher and the agent hand-off that
  `VoiceCaptureWiring` builds (§22); the keys themselves no longer live there. The P2 batch
  merged in sequence conflicted only in `BuiltInPlugins.swift` and `Package.swift`
  (`pluginDependencies` and the test target's dependencies), always additively.
- **Entitlements.** `Packaging/NotchHub.entitlements` declares 6 keys:
  `com.apple.security.automation.apple-events`, `com.apple.security.device.audio-input`,
  `com.apple.security.device.bluetooth`, `com.apple.security.device.camera`,
  `com.apple.security.personal-information.calendars`, and
  `com.apple.security.personal-information.location`. `Scripts/build-app.sh` and
  `Scripts/verify-local-ci.sh` both assert that `com.apple.security.personal-information.calendars`
  is present in the signed bundle entitlements. (These matter for Hardened Runtime / Developer ID
  builds; ad-hoc builds still do not enable Hardened Runtime.)
- **Info.plist.** `NSLocalNetworkUsageDescription` now also says that Notch Hub serves a file you chose to
  share to a device on your Wi-Fi. `NSAudioCaptureUsageDescription` names Audio Waveform, Per-App
  Audio and Equalizer, promising that capture starts only after pressing *Connect* and nothing is
  stored or sent anywhere. Accessibility has no usage string, and Screen Recording (QR scan and *Recognize Text from Screen*) has none either.
- **File-drop offers and routing.** The routing of §5 was built before Wave 4; these plugins are the
  receivers it was built for. Each offer is as narrow as the plugin's real input:

  | Plugin | Tile | Takes | At most |
  | --- | --- | --- | --- |
  | File Shelf | Shelf | anything | any number |
  | Clipboard & OCR | Recognize Text | image extensions | 1 |
  | File Converter | Convert | 19 extensions of images, audio, video and documents | 10 |
  | Cloud Upload | Cloud Upload | 43 document, image, media and archive extensions | 1 |
  | LAN Share (off by default) | LAN Share | anything | 1 |

  The consequences follow from "a plugin qualifies only if it takes every file, and `requiresChooser`
  always requires explicit tile confirmation":
  - A single PNG or PDF qualifies for the shelf, Convert, Cloud Upload and, for an image, Recognize
    Text, so the chooser appears. A folder, or a file type that no narrow offer lists, goes to
    the shelf, and to LAN Share too if it is on (which then refuses a folder).
  - **Cloud Upload and LAN Share set `FileDropOffer.requiresChooser = true`**, so a drop on their
    open tab or as the sole matching receiver still shows chooser tiles and never uploads or starts
    serving without explicit confirmation on the tile. In addition, LAN Share is off by default and
    Cloud Upload does nothing without a saved token.
  - Several files go only to the shelf and to Convert (up to ten, if all are supported).

## 25. Packaging and updates

`Scripts/build-app.sh` builds `NotchHub.app` for `arm64` from `Packaging/Info.plist.template`, which
holds every usage description (camera, microphone, Apple Events, calendars, Bluetooth, system audio
recording, location and others), the App Intents metadata and the Sparkle feed. Before code signing,
it calls `Scripts/extract-app-intents.sh` to extract `Contents/Resources/Metadata.appintents` via
`appintentsmetadataprocessor` (two-step `NotchCore` to `NotchHubApp` extraction from Release
`.swiftconstvalues`, falling back to `swiftc -typecheck -wmo -parse-as-library -emit-const-values`
when Release const values are absent) so the metadata is sealed inside the bundle signature.
`Scripts/build-dmg.sh` wraps it in a `.dmg`. The release workflow (tag `v*`) runs the same quality gate as development, then builds,
signs the update with Sparkle's EdDSA key and publishes the `.dmg`, a checksum, a ready Homebrew cask
(stable releases only) and a rolling appcast.

- **Sparkle lives only in `NotchHubApp`.** `NotchCore` shows the settings tab through a view the app
  passes in, so the core still imports no updater. Profiling is off, and there are two channels,
  Stable and Beta, chosen in *Settings › Updates*.
- **Signing is ad-hoc by default; Developer ID notarization is wired optionally (`#43`).** Without
  the 6 optional GitHub Actions secrets, `release.yml` builds an ad-hoc signed `.dmg` and `.sha256`.
  When all 6 secrets are set, `Scripts/check-release-signing-config.sh` and `Scripts/notarize-dmg.sh`
  sign with the hardened runtime and timestamp, notarize, staple, validate, and recompute `.sha256`,
  the Sparkle EdDSA signature/appcast and the Homebrew cask SHA-256 after stapling. Partial secret
  sets fail fast.
- **Launch at login** uses `SMAppService.mainApp` behind a `LaunchAtLoginService` protocol, so the
  logic is tested on Linux. It works only from an installed app bundle, and macOS may ask for
  approval in *Login Items*. The state is read again whenever the app becomes active, so a change made
  in System Settings shows up.
- **Single bundle signing and localization verification.** For ad-hoc builds, `Scripts/build-app.sh`
  performs a single `codesign` pass on `NotchHub.app` (falling back to signing nested Sparkle
  components only if `codesign --verify --deep --strict` fails). Before moving the staged `.app`
  into place, it verifies `Metadata.appintents`, confirms
  `com.apple.security.personal-information.calendars` is present in the signed entitlements, and
  checks that compiled `en.lproj` and `pl.lproj` `Localizable.strings` exist in
  `NotchHub_NotchCore.bundle`, `NotchHub_NotchHubApp.bundle`, and every module whose source
  `Localizable.xcstrings` has at least one entry.
- **Local CI gate and self-hosted workflow.** Because hosted GitHub Actions are currently blocked by
  account billing, `Scripts/verify-local-ci.sh` runs the 4-step gate locally (strict format lint,
  debug build with `-warnings-as-errors`, tests with `-warnings-as-errors`, and `.app` bundle
  signature + calendar entitlement verification). `.github/workflows/ci-self-hosted.yml` mirrors
  those checks as an opt-in workflow on `[self-hosted, macOS, ARM64]` (`workflow_dispatch` or
  `vars.ENABLE_SELF_HOSTED_CI == 'true'`).

## 26. Wave 6 and 7: Notifications, Lock Screen spike and public SDK

- **`PluginNotifications` (`#39`):** Pure-Swift queue, per-app allow/deny filter policy, Focus
  filter integration (`.communication` category), optional short-lived Live Activity (single
  sleeping task, zero idle polling) and `NotificationIngestor` contract defaulting to
  `NoOpNotificationIngestor`. It ships **disabled by default** (`isEnabledByDefault: false`), and
  `BuiltInPlugins.swift` wires `isFocusSuppressed` to
  `!hub.focusPolicy.allows(NotificationsPlugin.manifest)` so Focus policies suppress Live Activity
  publication. `NotificationItem` strips Unicode `Cc` controls and `Cf` format/bidi characters
  (preserving ZWJ only in display text), collapses whitespace, line and paragraph separators in
  display text and strips them from bundle IDs without inserting spaces. `NotificationsModel` tracks
  `lastAppliedSettings` so normalizing out-of-range values never skips `endLiveActivity()`. The spike
  report [`docs/spikes/notifications-inline-reply.md`](docs/spikes/notifications-inline-reply.md)
  records **NO-GO** for private Notification Center DB / Full Disk Access / default Accessibility
  scraping and third-party inline replies via public APIs, and **GO** for the ingestor-fed queue and
  a separate opt-in Slack Web API plugin (`PLG-COM-03`).
- **Lock Screen spike (`#42`):** [`docs/spikes/lock-screen-widgets.md`](docs/spikes/lock-screen-widgets.md)
  documents **NO-GO** for Lock Screen overlay widgets via public APIs on macOS 26/27 (no public
  API renders above `loginwindow`; `WidgetKit` `accessory*` families and `WidgetLocation` are
  unavailable on macOS). No dummy plugin was added.
- **Public `NotchPluginSDK 1.2.0` and external plugins (`#41`, `#70`, overhaul):**
  `NotchPluginSDKVersion` adds strict SemVer parsing and compatibility checks alongside DocC
  comments, keeping the SDK free of `NotchCore`, `PluginKeychain`, `Security` and plugin imports.
  PR #135 (`PLG-MEDIA-09`, `#70`) bumped `NotchPluginSDKVersion.current` from `1.0.0` to `1.1.0`
  additively (`AudioVisualizerSpec`, `AudioLevelSink`, `LiveActivity.Content.audioVisualizer`, and
  `PluginHost` channel methods with default no-op implementations). The overhaul bumped it to
  **`1.2.0`** additively (`NotchClock`, `PluginStrings`, `PluginTabGroup` presets with
  `showsMemberPicker`, and external-plugin declarative UI/settings messages); `1.0.0` and `1.1.0`
  external plugins remain compatible (`required.minor <= current.minor`), including legacy
  `setExpandedText`, and `.live(channelKey:)` channels are in-process only. Under
  `Sources/NotchCore/ExternalPlugins/`, `ExternalPluginManifest`, `ExternalPluginDiscovery`
  (`realpath` containment + built-in `reservedIDs` hijack protection), `ExternalPluginTrustStore`
  (untrusted and disabled by default, pinned to executable SHA-256; stale hash invalidates and
  disables trust), `ExternalPluginSHA256` (delegating to shared `NotchSHA256`),
  `ExternalPluginWireProtocol` (64 KiB NDJSON cap, priority clamped to `.timeSensitive`, Unicode
  bidi/format stripping, plus SDK `1.2.0` `setExpandedCard`, `registerSettings`, and host-to-plugin
  `updateSetting`) and `ExternalPluginSupervisor` manage isolated child processes.
  `setExpandedCard` renders structured `ExpandedCardPayload` cards (optional subtitle/body, up to
  16 rows, bounded progress bar, up to 8 actions). `registerSettings` declares up to 16 typed
  `SettingFieldPayload` fields (`toggle`, `text`, `choice`); values are validated, persisted under
  `external.<pluginID>.setting.<key>`, and pushed back via `updateSetting`. On macOS,
  `ExternalPluginProcessRunner` uses hardened `posix_spawn` via `ProcessSpawn` (own process group,
  clean minimal env, `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` + `fstat` + FD SHA-256 re-check before
  spawn, unconditional `killProcessGroup` pinned by `waitid(WNOWAIT)`, bounded FIFO
  `EventDispatcher` with a 500 lines/s cap).
- **Modular Settings UI (`Sources/NotchCore/macOS/Settings/`).** The former monolithic
  `SettingsView.swift` is split into 5 focused files: `SettingsView.swift` (tab container),
  `GeneralSettingsView.swift`, `PluginSettingsView.swift`, `ExternalPluginsSettingsSection.swift`
  (including the *Trust & Enable…* confirmation dialog with SDK version, sanitized path, permissions,
  and hash prefix, plus declarative external settings controls), and
  `CommunityCatalogSettingsSection.swift`. See [`docs/EXTERNAL_PLUGINS.md`](docs/EXTERNAL_PLUGINS.md)
  and `Examples/SampleExternalPlugin/`.
- **`PluginLauncher` (`#68`, `PLG-UTIL-08`, `PLG-UTIL-09`):** Standalone `.productivity` plugin
  (`isEnabledByDefault = true`, zero permissions declared, zero prompts or scans at `start()`)
  combining instant search over lazily loaded applications (`/Applications`, `/System/Applications`,
  `~/Applications`, `/System/Library/CoreServices/Applications`) (a symlink is followed only if its real path ends inside one of the system or user application roots, compared by whole path components, and an allow-list entry that is itself a link is not trusted, so Safari behind its Cryptex link is listed; PR #126), curated macOS 26/27 System
  Settings panes (`SystemSettingsCatalog`, strictly validated `x-apple.systempreferences:` URLs
  matched against the allowlist), and clipboard text snippets (`PLG-UTIL-08`, sanitized,
  length-capped, atomic JSON store in a `0700` directory / `0600` file with symlink refusal,
  regular-file and 8 MiB checks, and damaged-file quarantine as `snippets.damaged.json`). Local
  file search uses `NSMetadataQuery` (`NSMetadataQueryUserHomeScope`, filename predicate without
  custom content indexing, generation-guarded streaming results, synchronous teardown of query and
  notification observers in `stop()`). Opens targets via `NSWorkspace.shared.open` and copies
  snippets via `NSPasteboard.general` with zero Accessibility permission. Provides a `608×192 pt`
  expanded notch view (`ScrollView(.vertical)` with pinned header/footer), a floating keyboard-focus
  panel modeled on `QuickCalcInputPanel`, Command Palette actions (`Open Launcher`, `Add Snippet…`),
  and an optional opt-in Carbon global shortcut toggle (`⌥⇧L`, default OFF, distinct signature
  `"NHLN"` / `0x4E48_4C4E`, `Mutex`-guarded `CallbackBox`, `isolated deinit`).

## 27. P1 closing batch (`CORE-06`, `CORE-09`, `PLG-COM-01`, `PLG-TIME-02`)

PRs `#102`–`#110` closed the remaining P1 backlog items. Five live inline in their plugin sections
above (`PLG-DEV-05` in §11, `PLG-CAM-02` in §12, `PLG-DEV-08` in §14, `PLG-UTIL-03` in §19, and
`PLG-VOICE-04` in §22); the other four are summarized here:

- **`CORE-06` — Custom Live Activity priority order (PR `#107`).** `NotchSettings.Values.activityPriorityOrder`
  persists an ordered `[PluginID]` (normalized, deduplicated, capped at 128), edited under
  *Settings › General › Live Activities › Priority Order*. `LiveActivityCoordinator` uses it as key
  4 of 5 (after critical priority, Smart Context relevance, and priority level; before recency; §4).
- **`PLG-TIME-02` — Timers completion alerts and restart persistence (PR `#105`).** `PluginTimers`
  declares `.notifications` and keeps `notifyOnCompletion = false` (opt-in `UNUserNotificationCenter`
  alerts via `MacTimerNotifier`, gated on running inside an `.app` bundle so CLI/`swift test` runs
  never raise `NSInternalInconsistencyException`) and `playSoundOnCompletion = true` (local `Glass`
  `NSSound`, falling back to `NSSound.beep()`). Active sessions (`activeSession`) and stopwatches
  (`activeStopwatch`) persist in `UserDefaults`; overdue timers older than
  `staleCompletionThreshold` (3600 s) on restore do not emit stale alerts.
- **`PLG-COM-01` — Local API and `notchctl` CLI (PR `#109`).** `PluginLocalAPI`
  (`dev.notchhub.local-api`, `.communication`, `isEnabledByDefault = true`, zero permissions, zero
  network) hosts an event-driven same-UID `AF_UNIX` NDJSON server (`LocalAPISocketServer`) off the
  main actor at `~/Library/Application Support/NotchHub/api.sock` on macOS
  (`$XDG_RUNTIME_DIR/notchhub/api.sock` or `~/.local/share/notchhub/api.sock` on Linux; override via
  `NOTCH_API_SOCKET`). It creates/validates a `0700` parent dir, refuses symlinks/non-sockets/foreign
  owners via `lstat`, binds under temporary `umask(0o077)` + `chmod(0o600)`, checks peer UID with
  `getpeereid` (Darwin) / `SO_PEERCRED` (Linux), caps `8` concurrent clients / `5 s` deadline /
  `64 KiB` lines / `16` active activities / `80`-char title / `120`-char text / `1...86400 s` TTL,
  uses `shutdown(SHUT_WR)` and tears down synchronously in `stop()`. `LocalAPICoordinator` holds at
  most one sleeping task for TTL expiry. `Sources/NotchCTL/` builds the Linux-compatible `notchctl`
  executable (`ping`, `list`, `clear`, `end <key>`, `publish`).
- **`CORE-09` — Full English and Polish String Catalogs (PR `#110` + overhaul).** `Package.swift`
  sets `defaultLocalization: "en"`, processes `Resources/` only on macOS (`exclude: ["Resources"]`
  off macOS so Linux `swift:6.2` CI avoids `xcstringstool`), and processes `NotchHubApp/Resources`.
  All **51** `Localizable.xcstrings` catalogs (`NotchCore`, `NotchHubApp`, `PluginMediaCore`, and all
  48 built-in plugins — every `Plugin*` module except `PluginKeychain`) contain non-empty `en` and
  `pl` `translated` units with matching `printf` specifiers, enforced by `LocalizationCatalogTests`
  (`requireNonEmptyForAll = true`). `NotchStrings` and the SDK's `PluginStrings` check
  `Contents/Resources/NotchHub_<Module>.bundle` before `Bundle.module` (falling back to English
  keys off macOS), and `Scripts/build-app.sh` verifies compiled `en.lproj` and `pl.lproj`
  `Localizable.strings` inside every non-empty module bundle before replacing the output `.app`.

## 28. P2 closing batch

PRs `#112`–`#126` closed the P2 backlog items below. Everything ran against fakes, one real loopback
socket and the offscreen layout checks; nothing ran with a real account, device, microphone, screen
capture or Mac Focus (see §29 and the checklist in `docs/ORCHESTRATION_PLAN.md`).

### 28.1 OAuth loopback and PKCE (`PLG-MEDIA-03`, `PLG-UTIL-13`; PRs #118, #119)

Spotify and Cloud Upload sign in with Authorization Code + PKCE (S256) and the **user's own client
ID**: no client secret of ours exists and there is no shared app registration. The browser opens only
after the user presses *Sign in to Spotify*, *Connect Google Drive* or *Connect Dropbox*.

- **Redirect:** `http://127.0.0.1:<ephemeral port>/callback`, not a custom URL scheme. A scheme would
  need a `CFBundleURLTypes` entry and an app-delegate hook in `NotchCore`, and any other app could
  register it; a loopback port exists only for one sign-in attempt. The user registers
  `http://127.0.0.1/callback` (no port) in the provider's dashboard.
- **Shared module `OAuthLoopback`.** Spotify's listener came first (#118); Cloud Upload (#119) did
  not write a second one: the listener, request reader and answer page moved verbatim into the new
  library, and both plugins use it (`PluginSpotify` through typealiases, the "unavailable" error
  injected). It binds IPv4 loopback only, answers only `GET /callback` whose single `Host` header is
  exactly `127.0.0.1:<port>` (DNS-rebinding guard), caps the head at 8 KiB, reads for 5 s per
  connection, keeps at most four connections (the oldest idle one is evicted) and accepts exactly one
  request whose `state` matches (constant-time compare, exactly one `state`); anything else gets a
  static page and changes nothing. After the accepted request it stops listening; the page reflects
  nothing from the request. A timer closes it (Spotify 180 s, Cloud Upload 2 minutes); cancel and
  `stop()` close it synchronously. The reader, URL and state logic are pure and compile on Linux; the
  `Network.framework` listener is under `macOS/`.
- **Shared PKCE and SHA-256 (`OAuthLoopback` + `NotchSHA256`, PR `#142` + overhaul).**
  `Sources/OAuthLoopback/OAuthPKCE.swift` provides shared `OAuthPKCE`, `OAuthSHA256`, and
  `OAuthEncoding` used by both `PluginSpotify` and `PluginCloudUpload`, backed by the shared
  `NotchSHA256` module (removing the former duplicate SHA-256 implementations).
- **Hosts.** Spotify: `accounts.spotify.com` (token) and `api.spotify.com`; Google Drive:
  `accounts.google.com` (browser only), `oauth2.googleapis.com` (token, revoke), `www.googleapis.com`;
  Dropbox: `www.dropbox.com` (browser only), `api.dropboxapi.com` / `api.dropbox.com` (token, revoke),
  `content.dropboxapi.com`. HTTPS only, hosts pinned in the request and the response, no port or
  credentials, redirects refused, ephemeral `URLSession` (no cookies, cache or credentials).
- **Scopes.** Spotify `user-read-playback-state` and `user-read-currently-playing` only (queue is
  read-only, so tap-to-play would need `user-modify-playback-state`, which is not requested). Google
  `drive.file`; Dropbox `files.content.write` and `sharing.write`, and a granted `scope` missing one
  of them is refused.
- **Google "Desktop app" secret.** Google's token endpoint asks for a client secret even with PKCE.
  Cloud Upload's settings have an optional field; the user's own value lives only in the Keychain
  (`oauth-client-secret`) and goes only to Google's token endpoint. Dropbox needs none.
- **Open decisions** (§29): whether Spotify's dashboard accepts the portless loopback URI, whether
  Google completes without the secret, Dropbox's `sharing.read` for the `list_shared_links` fallback.

### 28.2 Tokens and refresh

- **Storage.** One JSON secret per provider in the Keychain through `PluginKeychain`, requested
  through `context.requestAccess(to: .keychain)`: Spotify `dev.notchhub.spotify` / `oauth-session`
  (access and refresh token, expiry, and the Client ID they belong to); Cloud Upload
  `dev.notchhub.cloudupload.gdrive` and `.dropbox` / `oauth-token-set` and `oauth-client-secret`,
  next to the manual `oauth-access-token`, which is never refreshed or migrated; Slack
  `dev.notchhub.slack` / `user-token`. Preferences hold only the public client ID and a "connected"
  flag, so `start()` never reads the Keychain.
- **Refresh.** `SpotifyAccount` (an actor) refreshes on demand, single-flight (Spotify may rotate the
  refresh token), and an epoch plus ordered disconnect stop a refresh in flight from bringing tokens
  back after Disconnect. Cloud Upload refreshes 120 s before expiry and once after a 401, with no
  retry loop. A revoked or dead refresh token (`invalid_grant`) deletes the tokens and asks the user
  to sign in again. Changing the Client ID ends the session. Disconnect deletes the tokens (and the
  Google secret), keeps a manually pasted token, and revokes best effort.
- **Hygiene.** Stored tokens are re-validated (printable ASCII, bounded) before they reach a header or
  form; errors are closed enums with fixed text (a server `error` is mapped to a case, never echoed);
  `SpotifyTokens`, `SpotifyAuthorization` and `CloudUploadCredential` print redacted; nothing is
  logged. Token responses are parsed strictly (bearer, `expires_in` bounds, a refresh token on the
  first exchange).
- **Known limits** (reviewers' low items): a refresh that finishes in the instant of a Disconnect could
  rewrite the Cloud Upload token item; an upload started while Disconnect waits on the Keychain skips
  the revoke; Dropbox's revoke uses the stored access token, usually expired, so the grant may stay
  valid there; if `stop()` lands while the listener is binding, the socket closes one main-actor hop
  later; a Disconnect interrupted by disabling the plugin leaves the Spotify Keychain item until the
  next Disconnect or sign-in.

### 28.3 Media queue, Slack, Disks, Meeting Status and Breaks

- **`MediaQueueProvider` and the Spotify queue.** `GET /v1/me/player/queue` fills
  `MediaSession.upNext` (at most 50 entries, text cleaned and bounded per entry). The list is read
  once when it appears; while a track plays again every 20 s and on every track or state change,
  never closer than 5 s apart (the players' notifications are distributed and any process can post
  them), honouring `Retry-After` and exponential back-off, and a non-recoverable error (403,
  malformed answer, Keychain) stops polling until the next appearance. `SpotifyPlugin.init` keeps its
  signature; the queue is enabled by an optional `services:` parameter. This is also
  `PLG-MEDIA-08`'s shared model: richer UI and other sources are not built.
- **`PluginSlack`** (`dev.notchhub.slack`, communication, `.keychain`; PR #123). A **user token the
  user creates** (`xoxp-`; bot and app-level tokens are refused before saving): no OAuth app of ours,
  no bot, no Events API server. Web API over HTTPS to `https://slack.com/api/` only, URLs built from a
  closed `Method` enum: `auth.test`, `search.messages` (`search:read`, two fixed searches per poll,
  `<@USERID>` and `to:me`, 20 results each; the ID is whitelisted to `[0-9A-Z]{1,32}`), `users.info`
  (`users:read`, cached, at most 5 per poll), `users.profile.set` (`users.profile:write`) and
  `users.setPresence` (`users:write`). The token is sent only as `Authorization: Bearer` in a POST.
  Every Slack string is stripped of control, format and bidi characters, collapsed to one line, its
  markup turned into plain text and bounded, and views use `Text(verbatim:)`; a permalink is a `Link`
  only for `https://slack.com` or `*.slack.com`. Polling: 30 s while the tab is visible, 2 minutes
  while mention alerts are on, otherwise none; at least 10 s from the last poll; 429 honours
  `Retry-After`; a rejected token, missing scope or workspace that forbids user tokens halts polling
  until a new token or *Refresh*. Messages live in memory; the only persisted values are settings,
  presets and a "read line" timestamp. An optional, off-by-default automation sets a preset while a
  call is on: `BuiltInPlugins.swift` hands `SlackPlugin` a closure that reads
  `MeetingStatusProviding.isInCall` of the Meeting Status plugin (plugins cannot import each other);
  it is read inside `withObservationTracking` (no timer), the previous status is not restored (no
  profile-read scope) and the preset's duration is the safety net. Not done: Focus-driven status (no
  Focus signal reaches a plugin), posting messages (`chat:write` not requested).
- **`PluginDisks`** (`dev.notchhub.disks`, system, no permission; PR #115). `NSWorkspace` didMount,
  willUnmount, didUnmount and didRenameVolume observers, registered in `start()` and removed in
  `stop()`; no polling (free space is read at start, on mount events and when the tab is shown, at
  most every 10 s). A short Live Activity ("<name> connected") ends after 6 s, at most two at once. The
  pure `DiskFilter` never lists system paths and skips internal fixed disks; network shares (whose
  capacity is not read unless the setting is on, because a stale share can block) and disk images
  (told apart through DiskArbitration metadata) are opt-in. Eject is `unmountAndEjectDevice(at:)`
  behind `DiskEjecting`, never forced; failure shows macOS's own error text on the row. The source
  reads `URL.resourceValues` only, never contents. Pure model, filter, formatting and eject-result
  mapping compile on Linux; AppKit and DiskArbitration are under `macOS/`.
- **`PluginMeetingStatus`** (`dev.notchhub.meeting-status`, communication, no permission; PR #120).
  Event-driven only: CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` on devices without
  output streams (a headset or AirPods turn that flag on for playback too, so duplex devices are
  covered by the per-process `kAudioProcessPropertyIsRunningInput` instead), listeners on the device
  and process lists, `AVCaptureDevice.isInUseByAnotherApplication` through KVO plus connect and
  disconnect, and `NSWorkspace` will-sleep and did-wake. It opens no audio stream or capture session,
  so neither TCC prompt can appear (argued from the headers and a Mac run of the CoreAudio reads; the
  camera read was not run). A signal must hold 3 s to become a call and a gap under 8 s does not end
  one; the only timer is one sleeping task while a debounce is pending. The call ends at will-sleep,
  and Notch Hub's own PID is excluded. Minutes per day for 7 days are in memory; the opt-in *Keep
  daily totals after restart* persists only `{"yyyy-MM-dd": seconds}`. `MeetingStatusProviding` (two
  read-only properties) is public in the plugin module and is what Slack reads through the app.
  `PluginMeetingStatus`, `PluginEqualizer`, and `PluginEyeBreak` now all use the shared
  `CallActivityCore` observer (`SystemCallActivitySource` on macOS, with own-PID exclusion and
  per-process input detection for duplex headsets/AirPods; camera observation is enabled only for
  `PluginMeetingStatus`). One finding from Meeting Status applies across CoreAudio: the input-scope
  `DeviceIsRunningSomewhere` flag is not truly scoped (an output-only device reports running while
  audio plays), so the duplex guard in `CallActivityCore` is what matters.
- **Breaks (movement reminders, `PLG-WELL-01`, PR #117).** `PluginEyeBreak` gained a movement
  section instead of a sibling plugin (the manifest id is stable, no permission): stand up, stretch,
  walk and drink water rotate round-robin (default 45 minutes, 15–120), optional same-day half-open
  working hours and weekdays (overnight windows are not supported), snooze 5 or 10 minutes, a
  reminder on screen ends after 2 minutes unanswered. A pure `EyeBreakEnvironment` turns lock, sleep
  and call events into pause reasons for both models, fed by one observer; a lock or sleep of 10
  minutes or more counts as having moved. Exactly one armed sleeping task serves the next deadline;
  `NSSystemClockDidChange` and `NSSystemTimeZoneDidChange` (`EyeBreakEnvironmentEvent.clockChanged`)
  re-fit it. `BreakCommandRegistry` publishes the union of both sections' commands because
  `PluginContext.setCommands` replaces them all. Nothing runs until *Start*; the schedule is in memory
  and only `movementConfiguration` is persisted. No system notification (the plugin declares no
  `.notifications`).

### 28.4 Focus filter and onboarding

The Focus-filter hiding is in §4 and the activation deferral in §2. Onboarding (`CORE-11`, PR #113):
the pure part is `NotchCore/Onboarding/` (`OnboardingPreset`, `OnboardingGroup`, `OnboardingCatalog`,
`OnboardingSelection`, `OnboardingPolicy`, `OnboardingController`) and the window is two thin files in
`macOS/` (`OnboardingView`, `OnboardingWindowController`). Presets are computed from manifests:
Default (what a fresh install enables), Essentials (default plugins whose permissions are only
Calendars, Reminders, Notifications, Bluetooth, Location, Downloads or Keychain), Minimal (default
plugins with no permission) and Everything; a hand-made mix shows as Custom. There is no second store:
the outcome is `NotchSettings.Values.onboardingStatus` (`completed` or `skipped`) in `core.settings`
and the choice goes through `PluginRegistry.setEnabled`, so it is the same `pluginOverrides` as
*Settings › Plugins* and only real changes are stored. `needsOnboarding` is true only when there is no
recorded outcome **and** no settings were stored before this launch (`hadStoredValues`), so an
upgrading user is not forced through it (one who never changed any setting still is, once). Closing
the window counts as *Skip*, so activation can never stay deferred. It can be reopened from *Settings ›
General › Welcome › Choose Plugins…*, where it applies live. `BuiltInPlugins.registerAll()` records
which plugins each `register*` group added and returns the map, so a plugin added to a group needs no
extra edit; one outside a group falls back to its manifest category.

### 28.5 Custom agent templates and the argument-injection rules (`PLG-DEV-07`, PR #116)

A `CustomAgentDefinition` (plugin settings, no secrets) holds a name, an absolute normalized
executable path, an argument **array** of templates and environment variable **names**. Placeholders:
`{ticket.key}`, `{ticket.title}`, `{ticket.description}`, `{prompt}`, `{worktree}`; `{{` and `}}` are
literal braces. Rendering is one left-to-right pass over the template and inserted text is never
re-read; each template yields exactly one argument, never split, quoted or evaluated, and there is
no shell. NUL is removed, each value is capped at 100 000 bytes (cut on a character boundary, marked),
and the total is checked against `ProcessCommand.maximumArgumentBytes` before anything is shown.

- **The rule that makes injection impossible by construction**, decided from the template and the
  Unicode scalars of the template (never from the ticket): a free-text placeholder (`{ticket.title}`,
  `{ticket.description}`, `{prompt}`) may start an argument only after a lone `--` argument. Before
  `--`, an option-looking argument must attach the value with `=` (`--prompt={prompt}`); `-p{prompt}`
  and `--{prompt}` are rejected. `{ticket.key}` (an `IssueKey` cannot start with a dash) and
  `{worktree}` (absolute) are safe anywhere. The editor explains it and tests use hostile text
  (leading dashes, newlines, NUL, `$()`, backticks, bidi, 1 M characters).
- **Validation** on save and again before each run: unique valid id (also against built-in runner
  ids), no control or bidi characters, no unknown placeholders, no empty arguments, bounded counts and
  lengths, POSIX environment names only with `DYLD_*`, `LD_*`, `NODE_OPTIONS`, `BASH_ENV`,
  `GIT_SSH_COMMAND` and similar refused. Existence of the program is checked when it runs.
- **Environment:** only `PATH HOME USER LOGNAME LANG LC_ALL LC_CTYPE TMPDIR`, the listed names and
  the caller's own variables (the git push guard, which wins). No stdin. Ticket text goes only to the
  program's arguments: not the environment, stdin or the log.
- **First-run approval.** A new or edited definition (signature = executable + arguments + environment
  names; a rename does not count) raises a critical approval in the notch (Approve or Deny, the
  existing machinery) with the exact command: executable, working directory, one JSON-quoted
  argument per line with control, bidi, combining and right-to-left characters written out, and the
  environment names; the template's own text is always shown in full. Deny, cancel or disabling the
  plugin starts nothing and confirms nothing; refusals happen before any record or prompt exists.
- **Not prevented on purpose:** a user may pick `/bin/sh` or an interpreter as executable (they write
  the command and see it); whether a given CLI honours `--` or `--opt=value` is their template
  choice. The apply stage has no ticket text, so title and description are empty there.
- `AgentTask` gained an optional `ticket: AgentTicket?` (`DevHubCore`); `WorkspaceModel` passes it.

### 28.6 Voice: insertion, summary and hand-off to agents

- **Dictate and insert (`PLG-VOICE-06`, PR #121).** A dictation is transcribed, not parsed; the text
  stays in memory (dropped after 120 s, on discard or `stop()`) and the user presses *Insert into
  Active App* (card, Live Activity action or palette command). The frontmost app is remembered when
  dictation starts (nothing activates Notch Hub); if it differs at insert time, or none was
  remembered, an explicit confirmation for that one app and attempt is required; Notch Hub's own
  windows are refused. The Accessibility route sets `kAXSelectedTextAttribute` of the target app's
  `kAXFocusedUIElementAttribute`, re-reading focus and role right before. The clipboard fallback is
  an opt-in setting (off), snapshots the whole pasteboard (an incomplete or over-32 MB snapshot blocks
  the paste), writes the text marked `org.nspasteboard.TransientType` and `ConcealedType`, posts Cmd+V
  with the key that types "v" on the ASCII-capable layout, and restores after 1 s only if
  `changeCount` is unchanged (`stop()` restores at once). Secure fields are refused on both routes
  (`AXSecureTextField`, a role or subrole containing "secure" or "password", an unreadable role, a
  focus read that timed out, Secure Event Input, or a focus owned by another process); a failed AX
  write falls back to the clipboard only for the three errors that mean the field cannot take text
  and only after the field is checked again. Accessibility is requested only after the first Insert
  press (the standard prompt once, then the System Settings link); the optional "insert
  automatically" setting never prompts. Pure policies are in `VoiceInsertTypes.swift`, the platform
  seams in `VoiceInsertProtocols.swift`, the coordinator is `VoiceInsertionModel`.
- **Record a note and summarize (`PLG-VOICE-05`, PR #122).** `voice.record` adds
  `VoiceCaptureMode.recording`: an editable transcript in memory (`VoiceTranscriptWorkspace`, at most
  the existing 30 s and 6000 characters), never parsed as a command. *Summarize* is a button, never
  automatic, through `VoiceSummarizer`: on-device Foundation Models (`@Generable` struct, output
  validated again) or, when the model is unavailable or the setting is off, the user's choice of the
  rule-based `RuleBasedVoiceSummarizer` (*Use Plain Summary*) or none. Action items go to Tasks &
  Planner through the existing dispatcher, one by one or *Add All*, only on a press.
- **Send to agent (`PLG-VOICE-07`).** The `VoiceAgentHandoff` protocol lives in `PluginVoiceCapture`
  (no dependency on the AI Agents plugin) and `DevHubVoiceAgentHandoff` in `VoiceCaptureWiring` calls
  `DevHub.agents` / `AgentService.run(AgentTask)`, the agents' existing entry point, so the
  first-run approval of custom agents and every tool approval stay. The transcript is untrusted and
  is only `AgentTask.prompt` (the `{prompt}` slot, §28.5); the prompt starts with a fixed header, the
  run title is the fixed "Voice note", and the working directory is validated (absolute, no
  `.`, `..` or control characters, not `/`, an existing folder). Voice hand-offs carry no push-guard
  environment (it is internal to `PluginWorktreeOpenSpec` and a voice task has no worktree), so the
  agents' own permission rules apply: built-in agents started with `--force`, `--mode auto` or
  `exec` run without notch approvals, and the *Send to Agent…* card says so. Stopping Voice Capture cancels the
  agent it started.
- **Privacy.** Nothing is logged; the Live Activity never shows the words of a note; a note is dropped
  by Discard, a new recording and `stop()`.

### 28.7 Hardening that closed review leftovers

PR #124 (Voice command keys, §22), PR #125 (File Converter limits, Notch Terminal drain cap,
`waitid` and `waitpid` retry rules, §20) and PR #126 (Launcher follows app symlinks that resolve inside
the system app roots, `CFBundleLocalizations`, one `AudioTapExclusionChannel` and one published
exclusion set for Per-App Audio and the Equalizer) closed the review leftovers named in `BACKLOG.md`. The
dispatcher test pattern (a real plugin on a real hub with fakes, a key-by-key contract test) is the
one to copy for any other string-keyed contract between plugins.

## 29. Known gaps

- Unit tests do not cover AppKit and SwiftUI code. CI compiles it on macOS 26 and 27.
- The shelf accepts files that exist on disk, not file promises such as photos dragged from Photos.
- On macOS 27, holding a drag at the top edge of the screen also opens Mission Control. The system
  does this without Notch Hub too. The files can still be dropped on the notch.
- The file-drop chooser (§5) and its tiles have not been tried with a real drag from Finder. That
  AppKit hands the drag from the window's drop view to the SwiftUI tiles, that the left mouse button
  stays pressed throughout an external drag, and how a folder's URL looks are all assumed.
- Hosted runners have no camera housing, so notch mode has to be checked on a real MacBook.
- `swift build` alone does not bundle App Intents metadata. `Scripts/build-app.sh` now extracts
  `Contents/Resources/Metadata.appintents` via `Scripts/extract-app-intents.sh` (validated to contain
  `NotchFocusFilterIntent`, `FocusPluginEntity`, `FocusFilterCategory`, `FocusFilterContext` and
  `FocusPluginQuery`) and seals it before signing; interactive verification of the Focus filter in
  System Settings › Focus on a Mac with a Focus is still open.
- No release has been published, so the `.dmg`, the cask and the Sparkle feed are untested end to end.
- The usage descriptions are in `Packaging/Info.plist.template`, and all 6 entitlements (Apple
  Events, audio input, Bluetooth, camera, calendars, and location) are in
  `Packaging/NotchHub.entitlements`, with `com.apple.security.personal-information.calendars`
  checked automatically by `Scripts/build-app.sh` and `Scripts/verify-local-ci.sh`. Ad-hoc builds do
  not use the hardened runtime, so the entitlements only matter for a Developer ID build
  (`DIST-02`). Whether the system audio tap needs another entitlement under the hardened runtime is
  not known yet.
- The configurable global shortcut for the Command Palette (`CORE-07`, Carbon
  `RegisterEventHotKey`, no Accessibility permission) is implemented and unit-tested with fakes;
  interactive verification on a real Mac (registration, conflict handling, recorder capture and
  toggle focus handoff) is still open.
- Camera Mirror and Mic Mute are verified with mocks only; a check with a real camera, with
  built-in, USB and Bluetooth microphones, and with Mic Mute's configurable global shortcut
  (`PLG-CAM-02`, `"NHMM"`, recommended `⌥⇧M`, PR `#103`) is still open.
- Timers completion alerts and restart persistence (`PLG-TIME-02`, PR `#105`) are unit-tested only;
  interactive notification/sound delivery across relaunch in the packaged `.app` is still open.
- Dev Hub's Codex CLI adapter (`PLG-DEV-05`, PR `#102`) and Pull Requests' GitLab REST API v4
  provider (`PLG-DEV-08`, PR `#104`) are tested against fixtures only; live Codex CLI runs and live
  GitHub/GitLab accounts/tokens remain unverified.
- Voice Capture's opt-in `whisper.cpp` GGML model manager (`PLG-VOICE-04`, PR `#108`) is tested with
  fakes only; a live Hugging Face download and real PL/EN dictation remain unverified.
- `PluginLocalAPI` and `notchctl` (`PLG-COM-01`, PR `#109`) are tested with loopback sockets;
  interactive script publishing against the running packaged `.app` remains unverified.
- Hosted GitHub Actions are blocked by account billing; local verification uses
  `Scripts/verify-local-ci.sh`, and `.github/workflows/ci-self-hosted.yml` is available as an opt-in
  self-hosted ARM64 runner workflow (`vars.ENABLE_SELF_HOSTED_CI == 'true'` or `workflow_dispatch`).
- `CORE-09` and the 51-catalog EN/PL localization overhaul: `LocalizationCatalogTests` enforces
  non-empty `en`/`pl` entries and matching placeholders across all 51 `Localizable.xcstrings`
  catalogs, and `Scripts/build-app.sh` verifies compiled `en.lproj`/`pl.lproj` `Localizable.strings`
  per bundle. Launching the signed `.app` with the system language switched to Polish and running
  the Linux `swift:6.2` build/test path remain open.
- Bluetooth Battery, Audio Waveform, Hardware Alerts and System Monitor's overload alerts were tested
  with fakes only. A check with real accessories, a real tap, a weak charger and a slow USB device is
  still open, and AI Quota has not met a real account.
- Downloads, Weather, Bookmarks and Tasks & Planner were tested with fakes only. No real browser
  download, Open-Meteo request, CoreLocation fix, browser tab, calendar or EventKit Reminders list
  (including interactive Calendar and Reminders TCC prompts for `PLG-UTIL-03`, PR `#106`) was
  involved, and the SwiftData store has not been opened by a second app version.
- The 15 plugins of Waves 4 and 5 were tested with fakes only (the list of what has to be tried on a
  real Mac is in [`docs/ORCHESTRATION_PLAN.md`](docs/ORCHESTRATION_PLAN.md#hardware-verification-checklist)).
  The three most likely to need a fix on first contact are the ones that act on the machine itself:
  the Cleaning Lock event tap, the Process Taps of Per-App Audio and the Equalizer, and Window
  Snapping through Accessibility.
- The architectural overhaul resolved the major duplicated infrastructure tracked after Wave 2 and
  the thermo-nuclear review (`NotchSHA256`, `NotchHTTP`, `NotchClock`, `MacInputPanelCore`,
  `CoreAudioTapCore`, `CallActivityCore`, `ProcessSpawn` + `ManagedSubprocess.swift`,
  `PluginMediaCore` public `ScriptRunner`/`Subprocess`/`ScrubBar`/`ArtworkView`, shared PKCE in
  `OAuthLoopback`, modular `Sources/NotchCore/macOS/Settings/`, SDK `1.2.0` declarative cards and
  settings, `NotificationsPlugin` default-off + Focus wiring, 12 curated defaults / 9 tabs,
  51-catalog EN/PL localization, and Item 9's explicit `Package.swift` + 6-target test split). A
  few smaller duplication items remain untouched:
  - `FileDragSource` (Downloads, File Shelf, File Converter) and `ValidatedQRURL` vs `BookmarkURL`
    (two independent validators of the same untrusted-URL rules);
  - the "publish a Live Activity, end it after N seconds, restart the timer when republished"
    registry (Local API, Notifications, LAN Share, Disks) and the EventKit change coalescer
    (Calendar, Tasks Planner, which has already drifted).
- On Darwin, `ExternalPluginProcessRunner` re-verifies the executable on an open `O_NOFOLLOW`
  descriptor immediately before calling `posix_spawn` by path, leaving the residual OS-level
  path-vs-FD swap window documented in `docs/EXTERNAL_PLUGINS.md`.
- `PluginNotifications` and the *Settings › Plugins › External Plugins* trust dialog have not been
  tried interactively in the running packaged `.app` bundle, and `release.yml`'s Developer ID path
  has not run against real Apple credentials.
- `PluginLauncher` (`#68`, `PLG-UTIL-08`/`PLG-UTIL-09`) is tested with fakes only; interactive
  verification on a real Mac (`NSMetadataQuery` streaming and protected-folder behavior, lazy app
  index scan, `x-apple.systempreferences:` pane handoff, clipboard snippet insertion, floating panel
  focus/Esc handling, and opt-in `⌥⇧L` Carbon hotkey registration/conflict handling) is still open.
- LAN Share's link is plain HTTP, and a link previewer that makes a GET can use up the single
  download. `LANShareLoopbackTests` covers loopback `GET`/`HEAD`, multi-chunk streaming and error
  paths on `127.0.0.1`. The review of each plugin lists more; they are in `BACKLOG.md`.
- **P2 batch, all unverified on real systems** (PRs #112–#126; the list of what to try is in
  `docs/ORCHESTRATION_PLAN.md`):
  - *Focus filter and onboarding.* Hiding plugins was tested with fakes and the App Intents metadata
    was only extracted; nobody chose plugins in *System Settings › Focus* or watched the system
    perform the intent. The onboarding window was only rendered once, over demo plugins, by the
    screenshot harness (`docs/screenshots/onboarding.png`); it was never seen in a real first launch,
    and window focus from a menu-bar app and the longer plugin rows are unchecked. `BuiltInPlugins`' group recording and the
    `AppDelegate` wiring are in the app target and have no test.
  - *Screen OCR.* No real ScreenCaptureKit capture, overlay, multi-display or mixed-scale run; that
    `sourceRect` takes a top-left origin in display points, and that the overlay sits above the
    notch panel, are assumed.
  - *Accounts.* No real Spotify, Google, Dropbox or Slack account, Client ID, token or consent page
    was used. Open provider questions: Spotify's dashboard may refuse the portless loopback
    redirect `http://127.0.0.1/callback` (a fixed-port setting would be the follow-up); Google's
    Desktop client may need the secret field; Dropbox's `list_shared_links` fallback needs
    `sharing.read`, which is not requested, so the rare case where a link already exists and the
    409 body lacks its URL ends in `forbidden`; Slack's `search.messages` query shape and a workspace
    that forbids user tokens are known only from documentation.
  - *Drives, calls and breaks.* No real drive, card, disk image or share was mounted or ejected (a
    network share that mounts while the setting is off still has its capacity read once; the tab does
    not refresh free space while it stays open). No real call, camera, headset or AirPods reached
    Meeting Status: a missed camera-off KVO event would leave *In a call* until the next event
    because nothing polls; the open small items are a stale app name when sleep arrives during the
    start debounce, an alphabetical (not foreground-first) choice between two apps that share the
    microphone, a new `DiscoverySession` per camera reading, and an opt-out that stores JSON `null`.
    Breaks never met a real lock, sleep, call or clock change.
  - *Voice.* No real Accessibility write into Notes, a browser, an Electron app or Terminal; some
    apps report success without applying the text. Cmd+V on Dvorak, Colemak and AZERTY, whether
    Universal Clipboard honours the transient markers, and a slow target that reads the pasteboard
    after the 1 s restore are open; an AX write that times out may still apply late and the fallback
    can then duplicate the text; the first press from the Command Palette may fail closed with
    "target no longer available". No live Foundation Models session or agent CLI ran.
  - *Agent templates.* No real custom CLI was launched; the editor and the approval view compile but
    were not exercised in the running app.
  - *Hardening 1 leftovers (#125).* ImageIO and AVFoundation still open the URL without
    `O_NOFOLLOW` and `O_EXCL` (mitigated by the 0700 session folder); the GIF to MP4 `Task.yield()`
    loop stays because a `requestMediaDataWhenReady` rewrite would need `nonisolated(unsafe)`;
    `-format_whitelist` was never tried with a real `ffmpeg`; the Glibc branches of `FFmpegRunner`
    and `LocalOutputWorkspace` have not been compiled on Linux; `pipe()` + `FD_CLOEXEC` is not atomic
    on Darwin (no `pipe2`), mitigated by `POSIX_SPAWN_CLOEXEC_DEFAULT` with a test in each runner; a
    surviving flooding orphan keeps the Notch Terminal reader's `poll` from timing out; the IDN host
    warning in Translate and Color Picker is informational only.
  - *Local-only claims.* The privacy statements in the README are read from the sources and reviewed,
    not measured with a traffic monitor.
- **Wave 1 (`#134`–`#136`) and post-P2 polish (`#128`–`#133`), unverified on real hardware:**
  PR `#128` replaced timing-sensitive settles and `kill(pid, 0)` polling with `TestClock.wait` and
  `ChildProcessEvents` (`kqueue` + renamed PID file). PRs `#129`–`#133` unified the `.music` tab,
  preserved `selectedPlugin` on `collapse()`, moved to single-contour `NotchShape` and asymmetric
  Dynamic Island springs, and added the clipped iOS search pill morph. PR `#134` (`PLG-SYS-02`) is a
  docs-only RFC (**NO-GO** for undocumented die temps / fan RPM; **Scoped GO** for
  `ProcessInfo.thermalState`). PR `#135` (`PLG-MEDIA-09`, `#70`) has not met a live Process Tap
  (`coreaudiod` overhead), sleep/screen-lock cycle, Reduce Motion toggle, or battery measurement.
  PR `#136` (`PLG-MEDIA-08`, `#69`) has not met a live Music.app library (shuffled vs unshuffled) or
  live YouTube Music DOM queue selectors and fallback transitions.
- **Open competitive spikes:** `#66` (`CORE-12` camera island geometry, waiting for hardware) and
  `#71` (`PLG-COM-08` iPhone/Android companion spike).
