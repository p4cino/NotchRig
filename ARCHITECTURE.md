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
  App --> Clip[PluginClipboardOCR]
  App --> Dev[PluginJira, PluginWorktreeOpenSpec, PluginAIAgents]
  App --> PRs[PluginGitPRMonitor]
  App --> Sys[PluginSystemHUD, PluginKeepAwake, PluginBattery]
  App --> HW[PluginBluetoothBattery, PluginSystemMonitor, PluginHardwareAlerts]
  App --> Audio[PluginAudioOutput, PluginAudioWaveform]
  App --> Quota[PluginAIQuota]
  App --> Daily[PluginDownloadsActivity, PluginWeather, PluginBookmarks, PluginTasksPlanner]
  App -.-> Future[Other Plugin* modules]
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
  Future -.-> SDK
  Future -.-> Keychain
```

| Module | Owns | Must not |
| --- | --- | --- |
| `NotchPluginSDK` | `NotchPlugin`, `PluginContext`, value types | Depend on any other module |
| `NotchCore` | Window host, `PluginRegistry`, `LiveActivityCoordinator`, `CommandPaletteRegistry`, settings, Focus filter | Import a plugin, or link a privacy-sensitive framework |
| `Plugin*` | One feature each | Import `NotchCore` or another plugin |
| `PluginMediaCore` | Playback model, `MediaProvider`, `MediaCoordinator` and the player UI shared by the media plugins | Import `NotchCore` or a plugin |
| `PluginKeychain` | Shared `KeychainStore`, `KeychainItem`, `KeychainError` and `SystemKeychain` | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `DevHubCore` | What the Dev Hub plugins share: contracts, `ProcessRunner` (depends only on `PluginKeychain`) | Import `NotchCore`, `NotchPluginSDK`, or a plugin |
| `NotchHubApp` | Startup, the list of built-in plugins (`BuiltInPlugins.swift`) and the Sparkle updater with its *Updates* settings tab | Contain feature logic |

SPM enforces the arrows: a forbidden import does not compile.

**Platform split.** Decisions live in plain Swift that compiles on Linux. Files under `macOS/` are
wrapped in `#if os(macOS)` and only translate between those decisions and AppKit or SwiftUI. For
example, `NotchPresentation` computes the window's frame, material and corner radius, and
`NotchWindowController` applies them. The manifest omits `NotchHubApp` on other platforms.

**Adding a plugin touches no shared line.** `Package.swift` makes a target of every folder
`Sources/Plugin<Name>` that is not a shared library (`PluginKeychain`, `PluginMediaCore`) and links
it into the app. Only a dependency beyond `NotchPluginSDK` is listed, in `pluginDependencies`.
`BuiltInPlugins.swift` registers the plugins in four groups (everyday, media, developer, system); the
order of registration is the order of the tabs, and a new plugin goes at the end of its group.
Parallel branches that each add a plugin therefore do not conflict.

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
  configured (Pull Requests, AI Quota, never faster than minutes), the Bluetooth battery read
  while an accessory is connected, the size of a download in progress (Downloads, once a second, only
  while one runs) and the forecast (Weather, at most every 30 minutes, only while its view is open). A plugin with nothing armed or configured has no task.
- `PresentationObserver` uses `withObservationTracking`, not `Observations`. Swift 6.3 (Xcode 26)
  miscompiles main-actor closures passed to `Observations`: it crashes the compiler or the app.

## 4. Live Activities and Smart Context

The coordinator sorts by these keys, most significant first:

1. critical priority,
2. relevance to the current Smart Context,
3. priority,
4. most recently started.

The top one to three activities (user setting, two by default) appear side by side. Expanding the
notch opens the plugin that owns the top activity, unless the user picks another tab. Updating an
activity never changes its place, so refreshes do not reshuffle the notch.

Smart Context comes from the frontmost app's bundle identifier, which needs no permission. A Focus
filter can override it and hide activities below a chosen priority. Critical activities always pass.

An activity can carry one button (`LiveActivity.Action`). It names a command of the same plugin
rather than holding a closure, so activities stay comparable values and the button dies with the
command. Because hovering expands the notch, the button is also shown in the expanded header.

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

**Appearance.** Liquid Glass is SwiftUI's `glassEffect` under a black gradient that is opaque beside
the camera housing and clears towards the bottom; Classic Black is a plain fill. A compact notch is
black in both themes, because glass would reveal the outline of the camera housing. Plugins get
`NotchButtonStyle` by default and `notchCard()` for grouping from the SDK. System button styles are
avoided because they turn gray in a window that is not key.

**Screen capture.** The privacy toggle sets `sharingType = .none`. It hid the window from
`screencapture` on macOS 26.7.3 and 27.0.1. Still treat it as best effort: the window was
[reported as visible](https://github.com/tauri-apps/tauri/issues/14200) to ScreenCaptureKit on
macOS 15, and Accessibility clients can read its text. Never promise that it hides secrets.

**File drops.** A plugin that adopts `FileDropReceiver` accepts files dropped anywhere on the notch,
and says which ones through `fileDropOffer`: a title and an icon for its tile, the name extensions it
takes (or anything), and the most files it takes at once. By default it takes anything. Dragging
files over the notch asks the pure `FileDropRouter` where they go. A plugin qualifies only if it
takes **every** file of the drag, so a mixed drop goes only to a plugin that takes anything. Then:

- no plugin qualifies: the drag is refused and nothing expands;
- the plugin whose tab is open qualifies: it keeps the drop, as before;
- exactly one qualifies: the notch opens on it and it gets the files;
- several qualify: the notch shows a tile for each (`host.fileDropChoices`), the one used last
  first, and the files go to the tile they are dropped on. A drop that is not on a tile is refused,
  because some receivers send files out of the Mac, and `receiveDroppedFiles(_:into:)` checks the
  offer again before it hands anything over.

The tiles are SwiftUI drop targets that only ever answer "copy". The chooser disappears when the
drag ends, the notch collapses or the Command Palette opens. The core reads the URLs of a drag but no
file, and knows nothing else about them. It never answers a drag with "move", because the source
might then delete the original.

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
Built-in plugins share the app's process, so this boundary is enforced by API design and review, not
by a sandbox. Untrusted external plugins need process isolation (epic E8).

## 7. Persistence

Preferences are small `Codable` values in `UserDefaults`, namespaced per plugin. Unknown or damaged
values fall back to defaults one by one. SwiftData is reserved for plugins with real collections,
such as clipboard history. Each owns its `ModelContainer`, created in `start()`.
Credentials go only to the Keychain.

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
- **Artwork** is loaded only when it is shown. Spotify supplies an HTTPS URL, and the
  cover is downloaded from it. This is the only network request; Music exports the cover locally.

`PluginSpotify` also defines the parts of a future queue (`PLG-MEDIA-03`): the PKCE request, the
`SpotifyQueue` protocol and `SpotifyTokenStore`, whose implementation must use the Keychain. No
sign-in exists yet. The Client ID is a preference because it is public in the PKCE flow.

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
malformed line becomes a diagnostic. Codex (`codex exec --json`) has no decoder yet.

```swift
protocol AgentRunner: Sendable {
  func events(for run: AgentRun) -> AsyncThrowingStream<AgentEvent, any Error>
}
```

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
  button shows in the compact notch.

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
- **The token** is only in the Keychain (`dev.notchhub.gitprmonitor`) and in the provider's memory.
  It goes into the `Authorization` header only, error messages are stripped of it, and redirects are
  refused so it cannot reach another host.
- **Links are untrusted input.** Only `https://github.com/…` URLs without credentials or a port are
  parsed, and the model checks again before opening one.

GitLab needs another `PullRequestProvider` and a way to choose it; nothing else changes.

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
  an alert is raised and is never published per sample.
- **`PluginHardwareAlerts`.** Two checks, each with an observer that exists only while the check is
  on: a charger that cannot keep up (`AppleSmartBattery` power telemetry against the adapter's rated
  watts, confirmed by three re-reads) and a USB device connected slower than the best link seen
  before for the same vendor and product id (a baseline learned locally, no serial stored). It does
  not judge a device it has never seen at full speed, because the public registry cannot tell a slow
  cable from a slow device, and it does not read Thunderbolt links. `AlertCenter` allows one alert per
  kind and device per connection, with a cooldown across replugs.

Every bridge to IOKit or IOBluetooth is released synchronously in `stop()`; late callbacks are
dropped.

## 17. Audio

- **`PluginAudioOutput`** lists the output devices with their transport and marks the default one; a
  click, or a Command Palette action, sets the default and system output. CoreAudio property
  listeners report changes made elsewhere, so there is no polling, no task and no Live Activity. The
  waveform's own private aggregate device is never listed.
- **`PluginAudioWaveform`** (permission `.audioCapture`) draws the system audio with a Core Audio
  Process Tap. `start()` creates nothing. The *System Audio Recording* prompt appears only after the
  user presses *Connect*; macOS has no public API for the answer, so *Connect* records an opt-in, and
  if a player is playing but only exact zeros arrive for about 3 s the view says so and offers *Open
  Settings*. Capture runs only while the plugin is connected, its view is visible and a player is
  playing (or none is attached); a pause has a 1.5 s grace and hiding the view tears the tap down.

The tap is built to be reused: `ProcessTap.swift` holds the backend protocol and
`ProcessTapSession`, which always runs `stopIO`, `destroyAggregateDevice` and `destroyTap`, in that
order, on `stop()`, on a failed start and in `deinit`; `SampleRing.swift` is the hand-over from the
real-time thread; `macOS/CoreAudioProcessTap.swift` is the only file that calls Core Audio. The IO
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
- **`PluginTasksPlanner`** (permission `.calendars`). Tasks and notes live in SwiftData in the app's
  Application Support folder, with CloudKit off and a versioned schema with a migration plan, behind
  a `TaskStore` protocol; the planning logic is plain Swift over that protocol. Calendar events are
  read-only context behind a `PlannerEventSource`, and calendar access is requested only after
  *Connect Calendar*; without it the planner still works with tasks alone. Week boundaries come from
  an injected calendar and clock. Quick-add works from the Command Palette and from a small panel
  hidden from screen capture. `TaskCapture` is the small entry point through which the planned voice
  plugin can add a task or a note by command, without importing this plugin.

## 20. Packaging and updates

`Scripts/build-app.sh` builds `NotchHub.app` for `arm64` from `Packaging/Info.plist.template`, which
holds every usage description (camera, microphone, Apple Events, calendars, Bluetooth, system audio
recording, location and others), the App Intents metadata and the Sparkle feed. `Scripts/build-dmg.sh` wraps it in a
`.dmg`. The release workflow (tag `v*`) runs the same quality gate as development, then builds,
signs the update with Sparkle's EdDSA key and publishes the `.dmg`, a checksum, a ready Homebrew cask
(stable releases only) and a rolling appcast.

- **Sparkle lives only in `NotchHubApp`.** `NotchCore` shows the settings tab through a view the app
  passes in, so the core still imports no updater. Profiling is off, and there are two channels,
  Stable and Beta, chosen in *Settings › Updates*.
- **Signing is ad-hoc.** There is no Developer ID signature or notarization yet (`DIST-02`), so
  Gatekeeper asks on the first launch. A build signed with an identity gets the hardened runtime.
- **Launch at login** uses `SMAppService.mainApp` behind a `LaunchAtLoginService` protocol, so the
  logic is tested on Linux. It works only from an installed app bundle, and macOS may ask for
  approval in *Login Items*. The state is read again whenever the app becomes active, so a change made
  in System Settings shows up.

## 21. Known gaps

- Unit tests do not cover AppKit and SwiftUI code. CI compiles it on macOS 26 and 27.
- The shelf accepts files that exist on disk, not file promises such as photos dragged from Photos.
- On macOS 27, holding a drag at the top edge of the screen also opens Mission Control. The system
  does this without Notch Hub too. The files can still be dropped on the notch.
- The file-drop chooser (§5) and its tiles have not been tried with a real drag from Finder. That
  AppKit hands the drag from the window's drop view to the SwiftUI tiles, that the left mouse button
  stays pressed throughout an external drag, and how a folder's URL looks are all assumed.
- Hosted runners have no camera housing, so notch mode has to be checked on a real MacBook.
- `swift build` does not extract App Intents metadata. The Focus filter shows up in System Settings
  only in a packaged app (`Scripts/build-app.sh`), and the packaged app has not been tried on a Mac
  with a Focus yet.
- No release has been published, so the `.dmg`, the cask and the Sparkle feed are untested end to end.
- The usage descriptions are in `Packaging/Info.plist.template`, and the entitlements for Apple Events
  the camera, Bluetooth and location are in `Packaging/NotchHub.entitlements`. Ad-hoc builds do not use the
  hardened runtime, so the entitlements only matter for a Developer ID build (`DIST-02`). Whether the
  system audio tap needs another one under the hardened runtime is not known yet.
- There is no global shortcut for the Command Palette yet (`CORE-07`).
- Camera Mirror and Mic Mute are verified with mocks only; a check with a real camera and with
  built-in, USB and Bluetooth microphones is still open. Mic Mute has no global shortcut yet
  (`CORE-07`).
- Bluetooth Battery, Audio Waveform, Hardware Alerts and System Monitor's overload alerts were tested
  with fakes only. A check with real accessories, a real tap, a weak charger and a slow USB device is
  still open, and AI Quota has not met a real account.
- Downloads, Weather, Bookmarks and Tasks & Planner were tested with fakes only. No real browser
  download, Open-Meteo request, CoreLocation fix, browser tab or calendar was involved, and the
  SwiftData store has not been opened by a second app version.
