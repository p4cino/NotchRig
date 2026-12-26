# Notch Hub

A free, open-source hub that lives in the MacBook notch, or in a floating pill on displays without
one. No paywall, no account, no telemetry: everything stays on your Mac.

> **Status:** early development. The core, Timers, File Shelf, Calendar, Camera Mirror, Mic Mute, media
> plugins (Spotify, Apple Music, YouTube Music) and the Dev Hub work; there is no packaged release yet. See [`BACKLOG.md`](BACKLOG.md) (in Polish) for the
> plan.

## Screenshots

<p align="center">
  <img src="docs/screenshots/compact-notch.png" width="520"
    alt="Compact notch with a meeting countdown, a Join button and a running Pomodoro">
</p>

| Timers | Now Playing |
| --- | --- |
| ![Expanded notch with a Pomodoro and a stopwatch](docs/screenshots/expanded-timers.png) | ![Expanded notch with the current track, its artwork and playback controls](docs/screenshots/expanded-media.png) |
| **Dev Hub** | **Command Palette** |
| ![Expanded notch with Jira tickets, one of them being implemented by an agent](docs/screenshots/expanded-devhub.png) | ![Command Palette with the results for "app"](docs/screenshots/command-palette.png) |
| **YouTube Music** | |
| ![Expanded notch with the track playing in YouTube Music, its cover and playback controls](docs/screenshots/expanded-youtube-music.png) | |

The app's own window on macOS 26 with demo data, on a display without a physical notch.

## What works today

- **Notch and pill window** that follows the active display and works over full-screen apps, in
  native Liquid Glass or Classic Black.
- **Simultaneous Live Activities**, ordered by priority and by what you are doing (Smart Context).
- **Command Palette** for every action of every active plugin.
- **Focus filter** that limits which activities appear during a macOS Focus.\*
- **Plugins** you can turn on and off in *Settings › Plugins*. A disabled plugin is not even
  instantiated: no tasks, no observers, no permission prompts.
- **Timers plugin**: focus timer, Pomodoro and stopwatch with laps.
- **File Shelf plugin**: drop files on the notch, then drag them into another app, send them with
  AirDrop, or zip and unzip them. Folders you use often can be pinned.
- **Calendar plugin**: countdown to the next meeting, one-click **Join** (Google Meet, Zoom,
  Microsoft Teams, Webex, Whereby, Jitsi) and a day and week view. Asks for calendar access only when
  you click *Connect Calendar*.
- **Spotify and Apple Music plugins**: the current track with artwork and remaining time, playback
  controls, seeking, and switching between the two players. Controls need the Automation permission,
  which macOS asks for when you press *Connect*. Spotify covers are downloaded from Spotify.
- **YouTube Music plugin**: the track playing in YouTube Music in Safari or Chrome, with its cover,
  progress, playback controls and seeking, and an optional mini-player next to the Dock. Controls
  need the Automation permission, which macOS asks for when you press *Connect*. An optional
  fallback can read other Now Playing sources through
  [`mediaremote-adapter`](https://github.com/ungive/mediaremote-adapter) that you install yourself
  and point to in the plugin's settings; nothing is downloaded or run until you do.
- **Camera Mirror plugin**: a live, mirrored webcam preview to check how you look before a call. The
  camera is on only while you watch a running preview, and macOS asks for access when you press
  *Start Mirror*.
- **Microphone Mute plugin**: mute the system microphone with one click or from the Command Palette.
  A badge with an **Unmute** button shows in the notch while muted, and mutes done elsewhere are
  picked up. It needs no permission.
- **Dev Hub**: pick a Jira ticket and let Claude Code, Cursor or Antigravity plan and implement it with
  OpenSpec in its own `git worktree`. Approve or deny Claude Code's actions from the notch. See
  [`docs/DEV_HUB.md`](docs/DEV_HUB.md).
- **Pull Requests plugin**: your open GitHub pull requests with their CI status, and the reviews
  people asked you for. The notch shows failing checks and new review requests. The token is kept
  in the Keychain and nothing is requested until you save one. See
  [`docs/PR_MONITOR.md`](docs/PR_MONITOR.md).

\* Appears in System Settings only once the app is packaged as an `.app` bundle.

## Requirements

- Apple silicon (M1 or later)
- macOS 26 (Tahoe) or macOS 27 (Golden Gate)
- Xcode 26 or later to build

Intel Macs and earlier versions of macOS are not supported.

## Build and run

```bash
swift build
swift test
swift run NotchHubApp
```

Look for the icon in the menu bar: it opens the Command Palette and Settings, and quits the app.
Hover over the notch or pill to expand it, and swipe horizontally to switch plugins.

The SDK, the core logic and the plugins' logic are plain Swift, so `swift build` and `swift test`
also work on Linux with Swift 6.2 or later and the `zip` and `unzip` packages. The app itself is built only on macOS.

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/NotchPluginSDK` | The `NotchPlugin` protocol and everything a plugin may use |
| `Sources/NotchCore` | Plugin registry, Live Activities, Command Palette, settings, window |
| `Sources/PluginTimers` | Timers plugin and reference implementation |
| `Sources/PluginFileShelf` | File Shelf plugin |
| `Sources/PluginCalendar` | Calendar plugin; the only module that uses EventKit |
| `Sources/PluginCameraMirror` | Camera Mirror plugin; the only module that uses AVFoundation |
| `Sources/PluginMicMute` | Microphone Mute plugin; the only module that uses CoreAudio |
| `Sources/PluginMediaCore` | Playback model, coordinator and player UI shared by the media plugins |
| `Sources/PluginSpotify`, `Sources/PluginAppleMusic` | One plugin per player |
| `Sources/DevHubCore` | Contracts, process runner and Keychain access shared by the Dev Hub plugins |
| `Sources/PluginJira`, `Sources/PluginWorktreeOpenSpec`, `Sources/PluginAIAgents` | Dev Hub plugins |
| `Sources/PluginGitPRMonitor` | Pull Requests plugin: GitHub PRs, CI status and review requests |
| `Sources/NotchHubApp` | App entry point; the only place that knows which plugins exist |
| `Tests/NotchCoreTests` | Unit tests |

## Write a plugin

1. Add an SPM target that depends only on `NotchPluginSDK`.
2. Implement `NotchPlugin`; `Sources/PluginTimers` is a complete example.
3. Register it in `AppDelegate.registerPlugins()`.

The rules a plugin must follow are in [`ARCHITECTURE.md`](ARCHITECTURE.md).
