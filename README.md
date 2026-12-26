# Notch Hub

A free, open-source hub that lives in the MacBook notch, or in a floating pill on displays without
one. No paywall, no account, no telemetry. Your data stays on your Mac; the few features that need
the network are listed in [What leaves your Mac](#what-leaves-your-mac).

> **Status:** early development. The core and 27 plugins work: Timers, File Shelf, Calendar,
> Clipboard & OCR, Camera Mirror, Mic Mute, Downloads, Weather, Bookmarks, Tasks & Planner, the
> media plugins (Spotify, Apple Music, YouTube Music, Lyrics, Audio Output, Audio Waveform), the Dev
> Hub, Pull Requests, AI Quota, System HUD, Keep Awake, Battery, Bluetooth Battery, System Monitor
> and Hardware Alerts. Most of them were tested
> against fakes only, not on every kind of hardware; there is no packaged release yet. See
> [`BACKLOG.md`](BACKLOG.md) (in Polish) for the plan.

## Screenshots

<p align="center">
  <img src="docs/screenshots/compact-notch.png" width="520"
    alt="Compact notch with a meeting countdown, a Join button and a running Pomodoro">
</p>

| Timers | Now Playing |
| --- | --- |
| ![Expanded notch with a Pomodoro and a stopwatch](docs/screenshots/expanded-timers.png) | ![Expanded notch with the current track, its artwork and playback controls](docs/screenshots/expanded-media.png) |
| **YouTube Music** | **Lyrics** |
| ![Expanded notch with the track playing in YouTube Music, its cover and playback controls](docs/screenshots/expanded-youtube-music.png) | ![Expanded notch with the synchronized lyrics of the current track and the active line highlighted](docs/screenshots/expanded-lyrics.png) |
| **File Shelf** | **Calendar** |
| ![Expanded notch with four files on the shelf and the AirDrop, Zip and Clear buttons](docs/screenshots/expanded-shelf.png) | ![Expanded notch with the next meeting, its Join button and the day's schedule](docs/screenshots/expanded-calendar.png) |
| **Clipboard & OCR** | **Camera Mirror** |
| ![Expanded notch with the clipboard history: text, a link, a screenshot with recognized text and a pinned note](docs/screenshots/expanded-clipboard.png) | ![Expanded notch with the camera turned off and a Start Mirror button](docs/screenshots/expanded-camera.png) |
| **Microphone Mute** | **Pull Requests** |
| ![Expanded notch with the microphone muted and an Unmute button; the notch shows a Muted badge](docs/screenshots/expanded-mic-mute.png) | ![Expanded notch with your pull requests and their CI status, and the reviews people asked you for](docs/screenshots/expanded-pull-requests.png) |
| **Dev Hub** | **System HUD** |
| ![Expanded notch with Jira tickets, one of them being implemented by an agent](docs/screenshots/expanded-devhub.png) | ![Expanded notch with the volume, brightness and keyboard backlight levels](docs/screenshots/expanded-system-hud.png) |
| **Keep Awake** | **Battery** |
| ![Expanded notch with a one hour Keep Awake countdown and its presets](docs/screenshots/expanded-keep-awake.png) | ![Expanded notch with the battery at 78 percent, the power source and the time remaining](docs/screenshots/expanded-battery.png) |
| **Audio Output** | **Audio Waveform** |
| ![Expanded notch with the sound output devices, their connection type and the default one marked](docs/screenshots/expanded-audio-output.png) | ![Expanded notch with a live waveform of the system audio](docs/screenshots/expanded-audio-waveform.png) |
| **AI Quota** | **Bluetooth Battery** |
| ![Expanded notch with the usage of GitHub Copilot, Claude and Codex and a warning for the one near its limit](docs/screenshots/expanded-ai-quota.png) | ![Expanded notch with the battery levels of a mouse, a keyboard, a trackpad and AirPods, and a Low marker on the keyboard](docs/screenshots/expanded-bluetooth.png) |
| **Downloads** | **Weather** |
| ![Expanded notch with two downloads in progress, one with a progress bar, and a finished file that can be dragged out](docs/screenshots/expanded-downloads.png) | ![Expanded notch with the current temperature, the condition and the forecast of the next days](docs/screenshots/expanded-weather.png) |
| **Bookmarks** | **Tasks & Planner** |
| ![Expanded notch with saved browser tabs, their folders and tags, and a Save Current Tab button](docs/screenshots/expanded-bookmarks.png) | ![Expanded notch with a task inbox, a week of days with their tasks and the meetings of the selected day](docs/screenshots/expanded-tasks.png) |
| **System Monitor** | **Hardware Alerts** |
| ![Expanded notch with live CPU, memory, GPU, network and disk graphs](docs/screenshots/expanded-system-monitor.png) | ![Expanded notch with a warning that the charger cannot keep up and another that a USB device is connected at a lower speed, each with a Dismiss button](docs/screenshots/expanded-hardware-alerts.png) |

| **Command Palette** | **Settings** | **Plugins** |
| --- | --- | --- |
| <img src="docs/screenshots/command-palette.png" width="420" alt="Command Palette with the results for &quot;app&quot;"> | <img src="docs/screenshots/settings-general.png" width="200" alt="General settings: launch at login, appearance, display and notch trigger"> | <img src="docs/screenshots/settings-plugins.png" width="200" alt="Plugin settings: every plugin can be turned off, with the permissions it may ask for"> |

The app's own window with demo data, on a display without a physical notch. The screenshots are made
by `swift test --filter ReadmeScreenshots` (see
[`ReadmeScreenshots.swift`](Tests/NotchCoreTests/Screenshots/ReadmeScreenshots.swift)) and shrunk
with [`Scripts/compress-screenshots.sh`](Scripts/compress-screenshots.sh).

## What works today

- **Notch and pill window** that follows the active display and works over full-screen apps, in
  native Liquid Glass or Classic Black.
- **Simultaneous Live Activities**, ordered by priority and by what you are doing (Smart Context).
- **Command Palette** for every action of every active plugin.
- **Focus filter** that limits which activities appear during a macOS Focus.\*
- **Settings** with *General* (display, notch trigger, launch at login), *Plugins* and *Updates*.
  Launch at login and updates work only in the packaged app.
- **Plugins** you can turn on and off in *Settings › Plugins*. A disabled plugin is not even
  instantiated: no tasks, no observers, no permission prompts.
- **Timers plugin**: focus timer, Pomodoro and stopwatch with laps.
- **File Shelf plugin**: drop files on the notch, then drag them into another app, send them with
  AirDrop, or zip and unzip them. Folders you use often can be pinned. When more than one plugin
  can take the files you drag (for example the shelf and Clipboard & OCR for an image), the notch
  shows a tile for each and the files go to the one you drop them on.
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
- **Clipboard & OCR plugin**: a local history of what you copy (text, links and images) with
  search, pinning and filters for passwords and other sensitive copies. Images get their text
  recognized offline with Apple's Vision framework. Nothing leaves your Mac.
- **Lyrics plugin**: synchronized lyrics for the track that is playing, found on
  [LRCLIB](https://lrclib.net) over HTTPS. The current line can also show in the notch, and the
  lyrics open in a window of their own.
- **Dev Hub**: pick a Jira ticket and let Claude Code, Cursor or Antigravity plan and implement it with
  OpenSpec in its own `git worktree`. Approve or deny Claude Code's actions from the notch. See
  [`docs/DEV_HUB.md`](docs/DEV_HUB.md).
- **Pull Requests plugin**: your open GitHub pull requests with their CI status, and the reviews
  people asked you for. The notch shows failing checks and new review requests. The token is kept
  in the Keychain and nothing is requested until you save one. See
  [`docs/PR_MONITOR.md`](docs/PR_MONITOR.md).

- **System HUD plugin**: volume, display brightness and keyboard backlight as an overlay in the
  notch when they change, with buttons to adjust them where macOS allows it.
- **Keep Awake plugin**: keeps the Mac from sleeping for 15 minutes, 30 minutes, an hour or until you
  turn it off, with the display on or without it. The countdown shows in the notch.
- **Battery plugin**: charge level, power source, time remaining and Low Power Mode, in the notch
  always or only while charging or low.
- **Bluetooth Battery plugin**: a short notice when headphones, a mouse, a keyboard, a trackpad or a
  game controller connect, the battery level of each, and a one-time alert when one drops below a
  threshold (20% by default). Levels come from public APIs, so accessories that publish none, such
  as AirPods, show *Battery unavailable*. macOS asks for Bluetooth access when you press *Connect
  Bluetooth*.
- **AI Quota plugin**: how much of your limits you have used, with a warning in the notch near the
  threshold. It supports GitHub Copilot and Claude API organizations (with a key you save in the
  Keychain) and Codex (read from the session logs in a folder you choose). Cursor and Gemini are not
  supported: they have no legitimate source for an individual user.
- **System Monitor plugin**: CPU, memory, GPU, network and disk as live graphs, and an optional alert
  when one stays above a threshold (CPU is on by default). It samples every second only while you
  look at it and uses public APIs only.
- **Hardware Alerts plugin**: tells you when the charger cannot keep up with what the Mac draws, or
  when a USB device connects at a lower speed than the same model did before. It cannot judge a
  device it has never seen at full speed.
- **Downloads plugin**: shows the downloads that are running in your Downloads folder as Live
  Activities, with a real progress bar for Safari and the size so far for Chrome, Brave, Arc, Edge
  and Firefox. A finished file can be dragged out of the notch into any app or revealed in Finder.
  It reads only names and sizes, never contents, and touches the folder only after you press
  *Connect*.
- **Weather plugin**: the current temperature, the condition and a forecast of the next days from
  [Open-Meteo](https://open-meteo.com), with no account or key. You pick a city in the plugin's
  settings; *Use my location* is optional and asks only when you press it. It refreshes at most every
  30 minutes and only while the tab is open. Open-Meteo is free for non-commercial use.
- **Bookmarks plugin**: saves the active tab of Safari, Chrome, Arc or Brave with one click or from
  the Command Palette, sorts it into folders and tags, and finds it again with instant search. The
  library is a local file and nothing is fetched from the network. macOS asks for the Automation
  permission of a browser when you press *Connect*.
- **Tasks & Planner plugin**: local tasks and quick notes, and a week view where you drag a task onto
  a day, next to that day's meetings. Everything is stored on your Mac; the calendar is read only
  after you press *Connect Calendar*, and never written to.
- **Audio Output plugin**: lists the sound output devices and switches the default one with a click
  or from the Command Palette. It follows changes made elsewhere.
- **Audio Waveform plugin**: a live waveform of the system audio, captured with a Core Audio Process
  Tap only while it is on screen and something is playing. macOS asks for *System Audio Recording*
  access when you press *Connect*.

\* Appears in System Settings only in the packaged app; see [Build the app](#build-the-app).

## What leaves your Mac

Notch Hub has no account, no analytics and no crash reporting. Most plugins never touch the
network. These do, and only for the reason given:

| Feature | What it sends, and when | To |
| --- | --- | --- |
| Updates | A check for a new version, about once a day; Sparkle's system profile is off, so nothing about your Mac is sent. Packaged app only | the appcast on GitHub |
| Lyrics | The title, artist, album and length of the track that is playing, while the plugin is on | `lrclib.net` |
| Weather | Your coordinates rounded to two decimals, or the city you typed, only while the Weather tab is open | `api.open-meteo.com`, `geocoding-api.open-meteo.com` |
| Spotify and Apple Music | Nothing about you; the cover is downloaded from the address the player gives (Spotify only) | Spotify's image servers |
| Pull Requests | Your GitHub token and the repositories you list, to read pull requests and checks | `api.github.com` |
| AI Quota | Your key, to read usage: GitHub Copilot billing and Claude API organization costs. Codex is read from local files and sends nothing | `api.github.com`, `api.anthropic.com` |
| Jira | Your token and your queries, to read tickets | your own Jira site |
| Dev Hub agents | The ticket text goes to the CLI you chose (Claude Code, Cursor, Antigravity, Codex), which runs on your Mac and talks to its own provider as it always does | that provider, not Notch Hub |

Tokens and keys are kept in the Keychain, and a plugin that needs one makes no request until you
save it. Everything else (timers, shelf, calendar, clipboard and OCR, camera, microphone, downloads,
bookmarks, tasks, audio, battery, Bluetooth, system monitor and hardware alerts) works offline.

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

## Build the app

`swift run` is enough to try the notch, but the Focus filter, *Launch at login* and updates need an
`.app` bundle:

```bash
Scripts/build-app.sh --version 0.1.0     # dist/NotchHub.app
Scripts/build-dmg.sh --app dist/NotchHub.app --version 0.1.0
```

Builds are signed ad-hoc and not notarized, so macOS asks before the first launch: open the app with
a right click and *Open*, or use *Open Anyway* in *System Settings › Privacy & Security*. Pushing a
tag `v*` runs the release workflow, which publishes the `.dmg`, a Homebrew cask and the Sparkle
feed; see [`Packaging/Homebrew/README.md`](Packaging/Homebrew/README.md). There is no release yet.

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
| `Sources/PluginClipboardOCR` | Clipboard & OCR plugin; the only module that uses Vision |
| `Sources/PluginMediaCore` | Playback model, coordinator and player UI shared by the media plugins |
| `Sources/PluginSpotify`, `Sources/PluginAppleMusic` | One plugin per player |
| `Sources/PluginYouTubeMusic`, `Sources/PluginLyrics` | YouTube Music and Lyrics plugins |
| `Sources/PluginAudioOutput`, `Sources/PluginAudioWaveform` | Audio plugins; the waveform owns the Core Audio Process Tap |
| `Sources/PluginDownloadsActivity`, `Sources/PluginWeather` | Download progress and the forecast |
| `Sources/PluginBookmarks`, `Sources/PluginTasksPlanner` | Browser tabs and tasks; Tasks & Planner is the only module that uses SwiftData |
| `Sources/PluginSystemHUD`, `Sources/PluginKeepAwake`, `Sources/PluginBattery` | System plugins |
| `Sources/PluginBluetoothBattery`, `Sources/PluginSystemMonitor`, `Sources/PluginHardwareAlerts` | Accessories, load and hardware warnings |
| `Sources/PluginKeychain` | Keychain access that every plugin may use |
| `Sources/DevHubCore` | Contracts, process runner and Keychain access shared by the Dev Hub plugins |
| `Sources/PluginJira`, `Sources/PluginWorktreeOpenSpec`, `Sources/PluginAIAgents` | Dev Hub plugins |
| `Sources/PluginGitPRMonitor` | Pull Requests plugin: GitHub PRs, CI status and review requests |
| `Sources/PluginAIQuota` | AI Quota plugin: usage of Copilot, Claude API organizations and Codex |
| `Sources/NotchHubApp` | App entry point; `BuiltInPlugins.swift` is the only place that knows which plugins exist |
| `Tests/NotchCoreTests` | Unit tests |

## Write a plugin

1. Add a directory `Sources/Plugin<Name>` that depends only on `NotchPluginSDK`. `Package.swift`
   finds it by itself; it needs an entry only for a dependency beyond the SDK.
2. Implement `NotchPlugin`; `Sources/PluginTimers` is a complete example.
3. Register it in `Sources/NotchHubApp/BuiltInPlugins.swift`, at the end of the group of its kind.
4. To take dropped files, adopt `FileDropReceiver` and declare a `FileDropOffer` that is as narrow as
   what the plugin can read. The notch offers it a drop only if it takes every file, and lets the
   user choose when several plugins qualify.

The rules a plugin must follow are in [`ARCHITECTURE.md`](ARCHITECTURE.md).
