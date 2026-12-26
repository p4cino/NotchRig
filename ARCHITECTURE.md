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
  App --> Calendar[PluginCalendar]
  App -.-> Future[Other Plugin* modules]
  Core --> SDK[NotchPluginSDK]
  Timers --> SDK
  Calendar --> SDK
  Future -.-> SDK
```

| Module | Owns | Must not |
| --- | --- | --- |
| `NotchPluginSDK` | `NotchPlugin`, `PluginContext`, value types | Depend on any other module |
| `NotchCore` | Window host, `PluginRegistry`, `LiveActivityCoordinator`, `CommandPaletteRegistry`, settings, Focus filter | Import a plugin, or link a privacy-sensitive framework |
| `Plugin*` | One feature each | Import `NotchCore` or another plugin |
| `NotchHubApp` | Startup and the list of built-in plugins | Contain feature logic |

SPM enforces the arrows: a forbidden import does not compile.

**Platform split.** Decisions live in plain Swift that compiles on Linux. Files under `macOS/` are
wrapped in `#if os(macOS)` and only translate between those decisions and AppKit or SwiftUI. For
example, `NotchPresentation` computes the window's frame, material and corner radius, and
`NotchWindowController` applies them. The manifest omits `NotchHubApp` on other platforms.

**Tools version.** `Package.swift` declares tools version 6.2 because `.macOS(.v26)` does not exist
in earlier manifest APIs. The language mode is still Swift 6.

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
  timer or a stopwatch has none.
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

**Appearance.** Liquid Glass is a native `NSGlassEffectView`; Classic Black is a plain layer. A
compact notch is black in both themes, because glass would reveal the outline of the camera housing.

**Screen capture.** The privacy toggle sets `sharingType = .none`. It hid the window from
`screencapture` on macOS 26.7.3 and 27.0.1. Still treat it as best effort: the window was
[reported as visible](https://github.com/tauri-apps/tauri/issues/14200) to ScreenCaptureKit on
macOS 15, and Accessibility clients can read its text. Never promise that it hides secrets.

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
such as the file shelf or clipboard history. Each owns its `ModelContainer`, created in `start()`.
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

## 9. Planned extension points

These are designs, not code. They live in plugins or shared plugin libraries, never in the core.

### `MediaProvider` ([#6](https://github.com/p4cino/cmw-ai-apple/issues/6))

```swift
@MainActor
protocol MediaProvider: AnyObject {
  var source: MediaSource { get }
  /// Finishes when the surrounding task is cancelled.
  func snapshots() -> AsyncStream<PlaybackSnapshot>
  func send(_ command: PlaybackCommand) async throws
}
```

- `PlaybackSnapshot` holds the track, state, and *position at a date*, so progress is animated
  without polling.
- `PluginSpotify` and `PluginAppleMusic` stay separate plugins on top of a shared `MediaKit` library.
- Changes come from the players' distributed notifications; AppleScript is used for commands and the
  initial state. It needs the Automation permission, requested on first use.
- The private MediaRemote framework is not a foundation: Apple restricted it in macOS 15.4. An
  adapter may be offered later as a separate, clearly marked plugin.

### `AgentRunner` ([#3](https://github.com/p4cino/cmw-ai-apple/issues/3))

```swift
protocol AgentRunner: Sendable {
  var id: AgentID { get }
  func events(for run: AgentRun) -> AsyncThrowingStream<AgentEvent, any Error>
}

enum AgentEvent: Sendable {
  case started(sessionID: String)
  case message(String)
  case toolUse(name: String, summary: String)
  case approvalRequested(ApprovalRequest)
  case usage(TokenUsage)
  case finished(AgentResult)
}
```

All runners emit newline-delimited JSON, but neither the flags nor the event schemas are the same:

| Agent | Invocation |
| --- | --- |
| Claude Code | `claude -p … --output-format stream-json` |
| Cursor CLI | `agent -p --output-format stream-json …` |
| Antigravity CLI | `agy -p … --output-format stream-json` |
| Codex CLI | `codex exec --json …` (has no `--output-format`) |

So each agent gets an adapter that maps its events to `AgentEvent`, tested against recorded output.
Unknown events are skipped, not fatal.

Rules for running agents:

- Launch the executable with an argument array, never through a shell. Ticket text is untrusted
  input: it is one argument and is never interpolated into a command.
- User-defined command templates are split into arguments *before* placeholders are filled in.
- Each run gets its own `git worktree`. No push and no Jira transition without explicit opt-in.
- Cancelling the task interrupts the process, then terminates it after a grace period. `stop()` must
  not leave orphans.
- **Propose** runs OpenSpec's `/openspec-propose` and waits for review. **Propose + Apply** continues
  with `/openspec-apply-change`.

## 10. Known gaps

- Unit tests do not cover AppKit and SwiftUI code. CI compiles it on macOS 26 and 27.
- Hosted runners have no camera housing, so notch mode has to be checked on a real MacBook.
- `swift build` does not extract App Intents metadata. The Focus filter shows up in System Settings
  only after packaging (epic E8).
- There is no global shortcut for the Command Palette yet (`CORE-07`).
