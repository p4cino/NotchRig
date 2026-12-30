# NotchRig

A free, open-source hub that lives in the MacBook notch, or in a floating pill on displays without
one. No paywall, no account, no telemetry. Your data stays on your Mac; the few features that need
the network are listed in [What leaves your Mac](#what-leaves-your-mac).

> **Status:** early development. The core and 48 built-in plugins work: Timers, File Shelf, Calendar,
> Clipboard & OCR, Camera Mirror, Mic Mute, Downloads, Weather, Bookmarks, Tasks & Planner, File
> Converter, Quick Calc, Voice Capture, Cloud Upload, Color Picker & QR, Translate, Shortcuts, LAN
> Share, Teleprompter, Notifications, Launcher, Local API (`notchctl`), Meeting Status, Slack, the
> media plugins (Spotify, Apple Music, YouTube Music, Lyrics, Audio Output, Audio Waveform, Per-App
> Audio, Equalizer), the Dev Hub, Pull Requests (GitHub & GitLab), AI Quota, Notch Terminal, System
> HUD, Keep Awake, Battery, Bluetooth Battery, System Monitor, Hardware Alerts, Cleaning Lock,
> Breaks (formerly Eye Break), Window Snapping and Disks. A first-run window lets you choose which of
> them to turn on.
> The core and app UI are localized in English and Polish (`Localizable.xcstrings`). Community
> external `.notchplugin` bundles are also supported out of process via `NotchPluginSDK 1.1.0`
> (compatible with `1.0.0` plugins; disabled and untrusted by default). Most features were tested against fakes only, not on every
> kind of hardware (see [Needs real hardware](#needs-real-hardware)); there is no packaged release
> yet. Free software under the
> [GNU Affero General Public License v3.0](LICENSE). See [`BACKLOG.md`](BACKLOG.md) (in Polish) for the
> plan.

## Screenshots

<p align="center">
  <img src="docs/screenshots/compact-notch.png" width="520"
    alt="Compact notch with a meeting countdown, a Join button, and the cover of the playing track beside its remaining time">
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
| ![Expanded notch with live CPU, memory, GPU, network and disk graphs and a Thermal Pressure footer showing Fair](docs/screenshots/expanded-system-monitor.png) | ![Expanded notch with a warning that the charger cannot keep up and another that a USB device is connected at a lower speed, each with a Dismiss button](docs/screenshots/expanded-hardware-alerts.png) |
| **File Converter** | **Quick Calc** |
| ![Expanded notch with three photos staged for conversion, the JPG and WebP targets and a Convert to JPG button](docs/screenshots/expanded-converter.png) | ![Expanded notch with the Calculate button, a hint with examples of what to type and an offline unit converter](docs/screenshots/expanded-quick-calc.png) |
| **Voice Capture** | **Cloud Upload** |
| ![Expanded notch asking to confirm a calendar event heard by voice, with Confirm and Cancel buttons](docs/screenshots/expanded-voice.png) | ![Expanded notch with a PDF uploaded to Google Drive and its share link with Copy Link and Open buttons](docs/screenshots/expanded-cloud-upload.png) |
| **Color Picker** | **Translate** |
| ![Expanded notch with a picked color in HEX, its contrast against white and black, and the last four picked colors](docs/screenshots/expanded-color-picker.png) | ![Expanded notch with an English sentence translated to Polish and the session history](docs/screenshots/expanded-translate.png) |
| **Shortcuts** | **LAN Share** |
| ![Expanded notch with three pinned Apple Shortcuts as buttons and the list of all shortcuts with a pin and a play button each](docs/screenshots/expanded-shortcuts.png) | ![Expanded notch sharing a PDF on the local network, with a QR code, the link, a countdown and Copy URL and Stop buttons](docs/screenshots/expanded-lan-share.png) |
| **Teleprompter** | **Per-App Audio** |
| ![Expanded notch with a script right below the camera, playback controls, a speed slider and a font size](docs/screenshots/expanded-teleprompter.png) | ![Expanded notch with a volume slider and a mute button for each app that plays sound, Slack muted and Spotify at 45 percent](docs/screenshots/expanded-per-app-audio.png) |
| **Equalizer** | **Notch Terminal** |
| ![Expanded notch with five equalizer bands and the presets Flat, Bass Boost, Vocal, Podcast, Rock, Electronic and Custom](docs/screenshots/expanded-equalizer.png) | ![Expanded notch with the output of a finished git command and the list of recent commands](docs/screenshots/expanded-terminal.png) |
| **Cleaning Lock** | **Breaks (eye breaks)** |
| ![Expanded notch with the cleaning lock on, a countdown to the automatic unlock and an Unlock button](docs/screenshots/expanded-cleaning-lock.png) | ![Expanded notch with a countdown to the next eye break, Pause, Stop and Take Break Now buttons and the screen time of the day](docs/screenshots/expanded-eye-break.png) |
| **Window Snapping** | **Notifications** |
| ![Expanded notch with ten zones to snap the active window to and a Drag to top switch](docs/screenshots/expanded-window-snapping.png) | ![Expanded notch with a filtered queue of notifications from Mail, GitHub and Calendar](docs/screenshots/expanded-notifications.png) |
| **Disks** | **Meeting Status** |
| ![Expanded notch with three external volumes, their file system, used and free space, a usage bar and an Eject button each](docs/screenshots/expanded-disks.png) | ![Expanded notch with an In a call banner for Zoom with a timer, and a bar chart of the minutes of calls in the last seven days](docs/screenshots/expanded-meeting-status.png) |
| **Slack** | **Breaks (movement)** |
| ![Expanded notch with four Slack mentions and direct messages, three of them unread, and a Mentions and Status switch](docs/screenshots/expanded-slack.png) | ![Expanded notch on the Movement section with a Stand up reminder and Done, Snooze 5m and Snooze 10m buttons](docs/screenshots/expanded-breaks-movement.png) |
| **Spotify with Playing Next** | **Cloud Upload (not connected)** |
| ![Expanded notch with the track playing in Spotify and a Playing Next list with three upcoming tracks](docs/screenshots/expanded-spotify-queue.png) | ![Expanded notch with Cloud Upload asking to connect Google Drive in Settings before uploading](docs/screenshots/expanded-cloud-upload-connect.png) |
| **Voice Capture (dictation)** | **Recognize Text from Screen** |
| ![Expanded notch with a dictated sentence, a target app and the Insert into Active App and Discard buttons](docs/screenshots/expanded-voice-dictation.png) | ![Expanded notch with five lines of text recognized in a screen area, a Join lines switch and Copy and Select Again buttons](docs/screenshots/expanded-screen-ocr.png) |
| **Launcher** | **Reminders (Tasks & Planner)** |
| ![Expanded notch with the Launcher showing an app, a snippet, a System Settings pane and files that match the search for "not"](docs/screenshots/expanded-launcher.png) | ![Expanded notch with the task planner and a Reminders list with an overdue reminder next to the week and its meetings](docs/screenshots/expanded-tasks-reminders.png) |

| **Command Palette** | **Settings** | **Plugins** |
| --- | --- | --- |
| <img src="docs/screenshots/command-palette.png" width="420" alt="Command Palette with the results for &quot;app&quot;"> | <img src="docs/screenshots/settings-general.png" width="200" alt="General settings: the Choose Plugins button, launch at login, appearance with the Glass darkness slider, and display"> | <img src="docs/screenshots/settings-plugins.png" width="200" alt="Plugin settings: plugins grouped in collapsible categories with the number of enabled plugins, Collapse All, and External Plugins with its Community Catalog"> |

| **First-run onboarding** |
| --- |
| <img src="docs/screenshots/onboarding.png" width="420" alt="The welcome window with the presets Default, Essentials, Minimal and Everything and the plugins listed by group, each with what it may ask for later"> |

The app's own window with demo data, on a display that is told to have a camera housing. Everything
behind the demo (microphone, network, audio devices, window manager, keyboard, Keychain, drives,
screen capture, Slack and Spotify accounts) is a fake, so no
screenshot shows real data. The screenshots are made
by `swift test --filter ReadmeScreenshots` (see
[`ReadmeScreenshots.swift`](Tests/NotchCoreTests/Screenshots/ReadmeScreenshots.swift)) and shrunk
with [`Scripts/compress-screenshots.sh`](Scripts/compress-screenshots.sh).

## What works today

- **Notch and pill window** that follows the active display and works over full-screen apps, in
  native Liquid Glass (translucent like a macOS widget, with a *Glass darkness* slider in
  *Settings › General › Appearance* from clear to the near-black look it used to have) or Classic
  Black, with a single-contour notch outline, asymmetric Dynamic Island springs, selected-tab
  persistence across collapse, a unified *Music* tab grouping Spotify, Apple Music and YouTube Music,
  and a clipped Liquid Glass search pill morph into the Command Palette.
- **Simultaneous Live Activities**, ordered by critical priority, Smart Context, priority level,
  your own plugin tie-breaking order in *Settings › General › Live Activities › Priority Order*, and
  most recently started.
- **English and Polish UI** for the core and app chrome via String Catalogs (`Localizable.xcstrings`
  in `NotchCore` and `NotchRigApp`, falling back to English on Linux or missing keys).
- **Command Palette** for every action of every active plugin, with an optional configurable global
  shortcut (no Accessibility permission required).
- **Focus filter** that limits which activities appear during a macOS Focus, and can hide chosen
  plugins: their tab, their Command Palette commands and their non-critical activities. Nothing is
  turned off or saved, so everything is back when the Focus ends. A critical activity (a ringing
  timer, a call) still shows.\*
- **First-run onboarding**: a one-time welcome window lists the plugins by group, says what each may
  ask for later (or that it never asks), and offers the presets Default, Essentials, Minimal and
  Everything plus a switch per plugin. It never asks for a permission, and nothing starts before you
  press *Done* or *Skip*. You can reopen it in *Settings › General › Welcome › Choose Plugins…*.
  Someone who upgrades from an earlier version usually already has settings and does not see it (one who never changed any setting sees it once).
- **Settings** with *General* (display, notch trigger, launch at login), *Plugins* and *Updates*.
  Launch at login and updates work only in the packaged app.
- **Plugins** you can turn on and off in *Settings › Plugins*, grouped in collapsible categories
  that show how many of their plugins are on (for example `6/6`), with *Expand All* / *Collapse All*
  and a search that opens every category with a match. A disabled plugin is not even instantiated:
  no tasks, no observers, no permission prompts. *External Plugins* also holds a **Community
  Catalog** that is fetched only when you press *Refresh Catalog*
  ([`docs/COMMUNITY_CATALOG.md`](docs/COMMUNITY_CATALOG.md)).
- **Timers plugin**: focus timer, Pomodoro and stopwatch with laps, opt-in completion notifications
  (packaged app only), optional local `Glass` sound (on by default), and restart persistence for
  active sessions and stopwatches.
- **File Shelf plugin**: drop files on the notch, then drag them into another app, send them with
  AirDrop, or zip and unzip them. Folders you use often can be pinned. When more than one plugin
  can take the files you drag (for example the shelf and Clipboard & OCR for an image), the notch
  shows a tile for each and the files go to the one you drop them on.
- **Calendar plugin**: countdown to the next meeting, one-click **Join** (Google Meet, Zoom,
  Microsoft Teams, Webex, Whereby, Jitsi) and a day and week view. Asks for calendar access only when
  you click *Connect Calendar*.
- **Spotify and Apple Music plugins**: the current track with artwork and remaining time, playback
  controls, seeking, and switching between the players inside the unified *Music* tab. While a track
  plays, its cover also appears as a small rounded thumbnail (16 × 16 pt) in place of the player's
  icon in the compact notch and in the activity strip of the expanded notch; the icon stays until the
  cover has loaded and when there is none. Controls need
  the Automation permission, which macOS asks for when you press *Connect*. Spotify and YouTube Music covers are
  downloaded over HTTPS from the address the player gives.
  Spotify can also show a read-only **Playing Next** list. It needs your own Client ID from the
  [Spotify developer dashboard](https://developer.spotify.com/dashboard) (redirect URI
  `http://127.0.0.1/callback`) and signing in with the *Sign in to Spotify* button; the tokens are kept
  in the Keychain, and nothing is requested before you sign in.
  Apple Music also shows a **Playing Next** list (up to 50 tracks) with click-to-skip when shuffle
  is off; Music.app does not expose shuffled queue order, so shuffle enabled honestly shows an empty
  queue.
- **YouTube Music plugin**: the track playing in YouTube Music in Safari or Chrome, with its cover,
  progress, playback controls, seeking, a **Playing Next** list (up to 50 tracks, read from the same
  page query with zero extra polling) with click-to-skip, and an optional mini-player next to the
  Dock. Controls need the Automation permission, which macOS asks for when you press *Connect*. An
  optional fallback can read other Now Playing sources through
  [`mediaremote-adapter`](https://github.com/ungive/mediaremote-adapter) that you install yourself
  and point to in the plugin's settings; nothing is downloaded or run until you do (the queue is
  cleared and click-to-skip disabled while fallback playback is active).
- **Camera Mirror plugin**: a live, mirrored webcam preview to check how you look before a call. The
  camera is on only while you watch a running preview, and macOS asks for access when you press
  *Start Mirror*.
- **Microphone Mute plugin**: mute the system microphone with one click, from the Command Palette,
  or via an optional configurable global shortcut (recommended `⌥⇧M`, unset by default, no
  Accessibility permission required). A badge with an **Unmute** button shows in the notch while
  muted, and mutes done elsewhere are picked up. It needs no permission.
- **Clipboard & OCR plugin**: a local history of what you copy (text, links and images) with
  search, pinning and filters for passwords and other sensitive copies. Images get their text
  recognized offline with Apple's Vision framework. *Recognize Text from Screen* (a toolbar button
  and a Command Palette command) lets you drag a rectangle anywhere on the screen and shows the text in
  it, with *Copy* and a *Join lines* switch; the picture stays in memory and is never saved. It asks
  for Screen Recording when you first use it. Nothing leaves your Mac.
- **Lyrics plugin**: synchronized lyrics for the track that is playing, found on
  [LRCLIB](https://lrclib.net) over HTTPS. The current line can also show in the notch, and the
  lyrics open in a window of their own.
- **Dev Hub**: pick a Jira ticket and let Claude Code, Cursor, Antigravity or Codex CLI plan and
  implement it with OpenSpec in its own `git worktree`. Approve or deny Claude Code's actions from
  the notch. You can add your own agent CLI in *Settings › Plugins › AI Agents › Custom Agents* with
  an editable command template; its first run waits for your approval of the exact command. See
  [`docs/DEV_HUB.md`](docs/DEV_HUB.md).
- **Pull Requests plugin**: your open GitHub pull requests or GitLab merge requests (REST API v4,
  default `https://gitlab.com` or a validated self-hosted HTTPS host) with their CI status, and the
  reviews people asked you for. The notch shows failing checks and new review requests. Tokens are
  kept in the Keychain and nothing is requested until you save one. See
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
  look at it and uses public APIs only. A **Thermal Pressure** footer shows the macOS thermal state
  (Nominal, Fair, Serious or Critical), which the system announces itself, so nothing is polled. It is
  pressure only, never a temperature or a fan speed. An optional alert (off by default) puts Serious
  or Critical in the notch, with a *Dismiss* button.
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
- **Tasks & Planner plugin**: local tasks and quick notes, a week view where you drag a task onto
  a day next to that day's meetings, and optional Apple Reminders integration (read, create,
  complete, and store-change updates via EventKit). Tasks and notes stay on your Mac; Calendar and
  Reminders are accessed only after you press *Connect Calendar* or *Connect Reminders*.
- **Audio Output plugin**: lists the sound output devices and switches the default one with a click
  or from the Command Palette. It follows changes made elsewhere.
- **Audio Waveform plugin**: a live waveform of the system audio, captured with a Core Audio Process
  Tap only while it is on screen and something is playing. macOS asks for *System Audio Recording*
  access when you press *Connect*. An optional **Compact Visualizer** setting (default **Off**) can
  show compact notch bars while playback is active: either *Decorative* (render-server animation,
  not real audio levels) or *Live levels* (real tap levels at 20 Hz with an explicit battery note;
  silence shows flat bars).

- **File Converter plugin**: drop up to ten files on the notch and convert them offline: images (PNG,
  JPG, HEIC, WebP; HEIC and WebP only where macOS can encode them), video and audio (MP4, M4A, GIF,
  and MP3 with an `ffmpeg` that you install and point to yourself) and documents (PDF to TXT; TXT,
  Markdown and RTF to PDF; RTF to TXT). Results wait in a private temporary folder, from which you drag them out; *Clear* deletes
  them. It takes only the file types it can read, so a drop of anything else goes elsewhere.
- **Quick Calc plugin**: math, unit conversion (length, mass, temperature, volume, data size, time,
  speed, area) and currency in a small panel from the notch or the Command Palette, all offline.
  Currency uses bundled reference rates that you can edit; an optional *Refresh* button, off by
  default, fetches current ones once per press. A result that you submit from the panel is copied to
  the clipboard.
- **Voice Capture plugin**: say a command in Polish or English to add a task, a note or a reminder,
  create a calendar event, start a focus timer or Pomodoro, save the current browser tab, or keep the
  Mac awake. Speech is recognized on the Mac, by Apple's on-device recognizer or by a
  [`whisper.cpp`](https://github.com/ggml-org/whisper.cpp) that you install and point to. An opt-in
  model manager lets you download official `tiny`, `base`, or `small` GGML models from Hugging Face
  (SHA-256 verified, stored with `0700`/`0600` permissions) only when you press *Download*.
  Calendar events, bookmarks and Keep Awake always wait for your confirmation. The global shortcut
  ⌥ Space is optional and off by default. macOS asks for the microphone, speech recognition,
  Reminders and Calendar permissions only when you first use the matching command. Three more modes
  work on the same recording: *Dictate* transcribes and lets you press *Insert into Active App*
  (Accessibility route, with an optional clipboard fallback that is off by default; it refuses
  password fields), *Record Note* keeps an editable transcript that *Summarize* turns into a summary
  and action items with Apple's on-device Foundation Models (or a plain rule-based summary) that you
  can add to Tasks & Planner, and *Send to Agent…* hands a note to one of your AI agents.
- **Cloud Upload plugin**: drop one file to upload it to Google Drive or Dropbox and get a share
  link. *Connect Google Drive* and *Connect Dropbox* in the plugin's settings sign you in through
  your browser with your own OAuth client ID (PKCE, no client secret of ours); the tokens are kept in
  the Keychain and refreshed when they expire. A token that you paste yourself still works. Nothing
  is sent until you press Connect or drop a file. Limit: 100 MiB.
- **Color Picker & QR plugin**: pick any color on screen with the system eyedropper and copy it as
  HEX, RGB or HSL, with its contrast against white and black. *Scan QR on Screen* reads a QR code
  from a screenshot of your displays, offline; it never opens a link by itself, and macOS asks for
  the Screen Recording permission when you press it.
- **Translate plugin**: translation with Apple's on-device Translation framework and a dictionary
  lookup, from the notch, a small input window or the clipboard. It uses only language packs that are
  already installed and never starts a download; if one is missing it says where to install it.
- **Shortcuts plugin**: lists your Apple Shortcuts, runs them from the notch or the Command Palette
  and pins your favorites. A shortcut that you run may itself use the network; NotchRig only starts
  it.
- **LAN Share plugin** (off by default): drop one file to share it with a phone or another computer on
  the same Wi-Fi. The notch shows a QR code and a link to a temporary web server that NotchRig runs
  for the file only. It stops after the first download (a setting, on by default) or after a timeout
  that you choose from 1 to 60 minutes (5 by default). macOS asks for the Local Network permission the
  first time. See
  [What leaves your Mac](#what-leaves-your-mac) before you turn it on.
- **Teleprompter plugin**: a script that scrolls right below the camera, with play and pause, speed,
  font size, mirroring, opacity and pause on hover. An optional window under the camera is always
  hidden from screen capture; the script drawn inside the notch follows *Hide from screen capture* in
  Settings, which is off by default. You write the script in *Settings › Plugins*, and it is stored
  only on your Mac.
- **Per-App Audio plugin**: a volume slider and a mute button for each app that plays sound, using
  Core Audio Process Taps. An app is tapped only while its volume is below 100% or it is muted. It
  refuses to tap when the default output also has a microphone input (many headsets), so that it
  never turns that microphone on. macOS asks for *System Audio Recording* when you press *Connect*.
- **Equalizer plugin**: a five-band equalizer with presets for everything the Mac plays, which can
  follow the player (for example Bass Boost for Spotify and Flat for Apple Music) and steps aside
  during a call. It uses a Process Tap too and asks for *System Audio Recording* when you press
  *Connect*.
- **Notch Terminal plugin**: run a command from the notch and see its output. Commands run directly,
  without a shell, with a reduced environment; a shell is an opt-in setting with a warning. History
  is a local file of the last 50 commands, and their output is not saved unless you turn that on.
  Nothing runs until you press *Run Command…*.
- **Cleaning Lock plugin**: blocks the keyboard and mouse while you wipe the Mac. Press Esc five times
  within 5 seconds to unlock; it also unlocks by itself after a time you choose (60 seconds by default, never more
  than 5 minutes), and whenever the system sleeps, locks the screen or changes displays. macOS asks
  for the Accessibility permission when you press *Start Cleaning Lock*.
- **Breaks plugin** (called Eye Break before): the 20-20-20 reminder (every 20 minutes, look 20 feet
  away for 20 seconds), with today's screen time and breaks, and optional movement reminders (stand
  up, stretch, walk, drink water; every 45 minutes by default, with optional working hours,
  *Done* and *Snooze 5 / 10 min*). Both are paused automatically while the screen is locked, the Mac
  sleeps or a call is on, and neither starts until you press *Start*. It needs no permission; the
  schedule and the screen time live in memory only, and only the settings are saved.
- **Disks plugin**: a short notice when an external drive, card or (optionally) network share
  mounts, a list of the mounted external volumes with free space, and an *Eject* button that never
  forces. It reads only names, sizes and file system types, never contents, and needs no permission.
- **Meeting Status plugin**: tells you when a call is on, from the use of the microphone and the
  camera (by any app) and without recording or listening to anything. The notch shows *In a call*
  with a timer, named after the app that holds the microphone when macOS says which one, and a tab
  shows the minutes of the last seven days. They are kept in memory unless you turn on *Keep daily
  totals after restart*. It needs no permission. Any app that uses the microphone counts, including
  dictation and Voice Memos.
- **Slack plugin**: unread mentions and direct messages, and your Slack status and presence with
  presets (In a meeting, Focus, Lunch, In a call), using a user token that you create yourself
  (`xoxp-`, kept in the Keychain). Optionally it sets a status while Meeting Status sees a call.
  A workspace may forbid user tokens. See [What leaves your Mac](#what-leaves-your-mac).
- **Window Snapping plugin**: snap the active window to a half, a quarter, the center or the whole
  screen from the notch or the Command Palette. Dragging a window to the top edge can snap it too;
  that is off by default. macOS asks for the Accessibility permission the first time you snap.
- **Notifications plugin**: a bounded, dismissible queue with per-app allow/deny filters, Focus
  filter support and an optional short-lived Live Activity, fed through a public
  `NotificationIngestor` contract. macOS provides no public API to read third-party app
  notifications, so it uses zero private APIs, requests no Accessibility permission and ships with a
  no-op ingestor until a safe source is wired (see
  [`docs/spikes/notifications-inline-reply.md`](docs/spikes/notifications-inline-reply.md)).
- **Launcher plugin**: fast local search across applications, files (`NSMetadataQuery` over your
  home folder), curated System Settings panes, and clipboard text snippets (`0700`/`0600` JSON
  store), with an optional `⌥⇧L` global shortcut (off by default, no Accessibility permission
  required).
- **Local API plugin & `notchctl` CLI**: publish Live Activities from shell scripts over a
  same-UID `AF_UNIX` NDJSON socket (default `~/Library/Application Support/NotchRig/api.sock` on
  macOS, `$XDG_RUNTIME_DIR/notchrig/api.sock` or `~/.local/share/notchrig/api.sock` on Linux;
  override with `--socket <path>` or `NOTCH_API_SOCKET`). Local-only with zero network access. The
  `notchctl` executable (`swift build --product notchctl`) also builds on Linux and supports:

  ```bash
  notchctl [--socket <path>] ping | list | clear | end <key>
  notchctl [--socket <path>] publish --key <k> --title <t> [--icon <sym>] \
    (--text <str> | --progress <0..1> | --countdown <sec> | --elapsed) \
    [--priority <ambient|standard|timeSensitive>] [--ttl <sec>]
  ```
- **External plugins (`NotchPluginSDK 1.1.0`)**: third-party `.notchplugin` bundles run out of
  process over a bounded newline-delimited JSON protocol (`1.0.0` bundles remain compatible; live
  compact visualizer channels are in-process only) so a plugin crash cannot take down the
  notch. Every external bundle is untrusted and disabled by default, pinned to its executable
  SHA-256 hash, and re-verified before launch; changing the binary invalidates and disables trust
  until you approve it again in *Settings › Plugins*. See
  [`docs/EXTERNAL_PLUGINS.md`](docs/EXTERNAL_PLUGINS.md) and `Examples/SampleExternalPlugin/`.

\* Appears in System Settings only in the packaged app; see [Build the app](#build-the-app).

## What leaves your Mac

NotchRig has no account, no analytics and no crash reporting. Most plugins never touch the
network. The table lists those that do, and the plugins that handle something you might expect to
leave (your voice, your text, your files) with what actually happens:

| Feature | What it sends, and when | To |
| --- | --- | --- |
| Updates | A check for a new version, about once a day; Sparkle's system profile is off, so nothing about your Mac is sent. Packaged app only | the appcast on GitHub |
| Lyrics | The title, artist, album and length of the track that is playing, while the plugin is on | `lrclib.net` |
| Weather | Your coordinates rounded to two decimals, or the city you typed, only while the Weather tab is open | `api.open-meteo.com`, `geocoding-api.open-meteo.com` |
| Spotify, Apple Music and YouTube Music | Nothing about you; a cover is downloaded over HTTPS (no cookies, no cache, redirects only to HTTPS) from the address the player or the YouTube Music page gives, once per playing track, also while the Music tab is closed, because the compact notch shows it. Apple Music reads its cover locally and downloads nothing | the image servers Spotify or YouTube Music name (Spotify's CDN, Google/YouTube image hosts) |
| Spotify (Playing Next) | Only after you press *Sign in to Spotify*. Your browser opens the consent page; NotchRig then sends the authorization code and its PKCE verifier, later the refresh token, with your own Client ID (there is no client secret anywhere), and reads your playback queue with a Bearer token while the *Playing Next* list is on screen (once when it appears, then about every 20 s while a track plays). Nothing is sent before sign-in. Scopes: `user-read-playback-state`, `user-read-currently-playing`. During sign-in a listener on `127.0.0.1` (random port, one accepted request, closed after at most 180 s) receives the redirect; it is not reachable from outside the Mac | `accounts.spotify.com`, `api.spotify.com` |
| Pull Requests (GitHub) | Your GitHub token and the repositories you list, to read pull requests and checks, only after you save a token | `api.github.com` |
| Pull Requests (GitLab) | Your GitLab PAT (`PRIVATE-TOKEN` header) and the projects you list, via REST API v4 (`/api/v4/user`, `/api/v4/merge_requests`, `/api/v4/projects/:id/merge_requests`), redirects refused, only after you save a token | `gitlab.com` (default) or your configured HTTPS GitLab host |
| AI Quota | Your key, to read usage: GitHub Copilot billing and Claude API organization costs. Codex is read from local files and sends nothing | `api.github.com`, `api.anthropic.com` |
| Jira | Your token and your queries, to read tickets | your own Jira site |
| Dev Hub agents | The ticket text goes to the CLI you chose (Claude Code, Cursor, Antigravity, Codex), which runs on your Mac and talks to its own provider as it always does | that provider, not NotchRig |
| Custom agents | What your own command template puts into the program's arguments (ticket key, title, description, the prompt, the worktree path), only after you approved that exact command once. Nothing goes through a shell, stdin or the environment, and the program gets only `PATH`, `HOME` and a few other basic variables, the names you listed and the git push guard. What the program then sends is up to it | the program you chose, not NotchRig |
| Voice Capture (hand-off to agents) | Only when you press *Send to Agent…*: the transcript or summary of a note you recorded, as the prompt of the AI agent you picked (the working folder is the one you chose). It runs on your Mac and may talk to its own provider, with the approvals that agent has (a built-in agent started with `--force`, `--mode auto` or `exec` asks for none in the notch). Summaries themselves are made on the Mac | the agent CLI you chose, not NotchRig |
| Voice Capture (insert into the active app) | Nothing is sent by NotchRig. The text is written into the app that was in front, by Accessibility, or (only if you turned the fallback on) through the clipboard for about a second, marked transient and concealed so clipboard managers skip it (whether Universal Clipboard honours those marks is unverified) | nobody |
| Cloud Upload (sign-in) | Only after you press *Connect* in the plugin's settings. The browser opens the provider's consent page with your own client ID and a PKCE challenge; when you approve, NotchRig sends the authorization code, the PKCE verifier and the redirect address (and the client secret, if you entered your own Google one) to the token endpoint, later the refresh token, and on *Disconnect* the token to revoke it (best effort). Tokens are kept in the Keychain. A listener on `127.0.0.1` (random port, one accepted request, closed after at most 2 minutes) receives the redirect and is not reachable from outside the Mac. Dropbox may keep a grant valid after Disconnect, because the revoke uses an access token that has usually expired | the browser: `accounts.google.com`, `www.dropbox.com`; the app: `oauth2.googleapis.com`, `api.dropboxapi.com` |
| Cloud Upload (upload) | The file you drop (its name, type and contents; one file, up to 100 MiB) and your OAuth access token, immediately when you drop it, and only after you connected or saved a token for the provider you picked. For Dropbox it then asks for a share link for the uploaded file, which gets your account's default link settings. For Google Drive it creates no sharing permission | `www.googleapis.com` (Google Drive), or `content.dropboxapi.com` and `api.dropboxapi.com` (Dropbox) |
| Slack | Opt-in, needs a user token you create. Requests carrying the token, only to `https://slack.com/api/`: `auth.test`, `search.messages`, `users.info`, `users.profile.set`, `users.setPresence`. They run while the Slack tab is open (about every 30 s), every 2 minutes if you turn on mention alerts, and when you set a status or presence (or, if you turn it on, when a call starts or ends). The searches contain only your Slack user ID and `to:me`; a status request contains the status you chose. Message text is kept in memory and never written to disk; the token is only in the Keychain | `slack.com` |
| LAN Share | The file you drop, to whoever opens the link while the share is on. The link is plain HTTP on a private (RFC 1918) address of one of your network interfaces (such as 192.168.x.x on `en0`, then other private ones; non-private addresses are never used) and contains a random 256-bit token; anyone who can reach that address and sees the link, or the traffic, can download the file. NotchRig sends nothing to the internet or to any server of ours. Off by default; the server exists only during a share, which ends after the first download (a setting, on by default), after a timeout of 1 to 60 minutes (5 by default) or when you press *Stop* | devices on your local network |
| Quick Calc | A request for euro exchange rates (the base currency and the currency codes, nothing else), only when you press *Refresh* after turning manual refresh on in the plugin's settings. Off by default | `api.frankfurter.dev` |
| Translate | Nothing. Text is translated on the Mac with language packs that are already installed, and the plugin never starts a language download. The clipboard is read only when you press *Translate Clipboard*; results are kept in memory and cleared when the plugin stops | nobody |
| Voice Capture (transcription) | Nothing. The microphone is read only while you capture; Apple's recognizer is forced to on-device recognition and refuses to run without its on-device model, and a `whisper.cpp` that you chose runs as a local process. The recording is not kept (a `whisper.cpp` run writes a temporary file that is deleted when it ends). What you confirm is written to Reminders or Calendar, which sync the way those apps do (for example with iCloud) | nobody (Reminders and Calendar are Apple's own sync) |
| Voice Capture (model downloads) | Only when you press *Download* in the plugin's settings: fetches the selected `ggerganov/whisper.cpp` GGML model (`tiny`, `base`, or `small`) over HTTPS (port 443 only, pinned SHA-256 and exact byte size). Nothing is downloaded automatically | `huggingface.co` (redirect allowlist: `*.hf.co`, `cdn-lfs*.huggingface.co`) |
| Recognize Text from Screen (Clipboard & OCR) | Nothing. The selected area is captured and read on the Mac with Vision, kept only in memory and never saved; the text goes to the clipboard only when you press *Copy* | nobody |
| Meeting Status, Disks, Breaks | Nothing. They have no network code. Meeting Status only reads whether a microphone or camera is in use (never any audio, video or content) and keeps minutes in memory unless you opt in to saving daily totals. Disks reads names, sizes and file system types of mounted volumes. Breaks keeps its schedule in memory | nobody |
| Teleprompter | Nothing. The script is a local file. Whether a screen-sharing app can see it is a separate question; see the Teleprompter bullet above | nobody |
| Local API / `notchctl` | Local-only same-UID `AF_UNIX` socket (`0700` dir, `0600` socket). Zero network traffic | nobody (local machine only) |
| Community Catalog | Opt-in manual fetch of `Catalog/plugins.json` only when you click *Refresh Catalog* inside *Settings › Plugins › External Plugins › Community Catalog*. Never auto-fetches or auto-trusts | `raw.githubusercontent.com` |

Tokens and keys are kept in the Keychain, and a plugin that needs one makes no request until you
save it or sign in. Things you start yourself can use the network without NotchRig's help: a Shortcut you run,
a command you type into Notch Terminal, or an `ffmpeg` you point File Converter to (File Converter
passes it a local file only). Everything else (timers and completion alerts/persistence, shelf,
calendar, Reminders via on-device EventKit, clipboard and OCR, camera, microphone and its global
shortcut, downloads, bookmarks, tasks, audio, battery, Bluetooth, system monitor, hardware alerts,
converter, color picker, window snapping, cleaning lock, breaks, disks, meeting status,
notifications, Launcher, the first-run onboarding, the Focus filter, custom priority order, and
English/Polish localization) works offline — Calendar and Reminders sync only
if you enable macOS/iCloud sync. External plugins you explicitly trust and enable run as separate
executables that you chose to install.

## Permissions

NotchRig asks macOS for nothing when it starts, and the first-run window never asks either. Each
permission below is requested only when you press the button or run the command that needs it, and
only by a plugin that is turned on:

| macOS permission | Plugins | Asked when |
| --- | --- | --- |
| Automation | Spotify, Apple Music, YouTube Music, Bookmarks | you press *Connect* (Bookmarks: first save) |
| Calendars, Reminders | Calendar; Tasks & Planner; Voice Capture | *Connect Calendar* / *Connect Reminders*, or the first matching voice command |
| Camera | Camera Mirror | *Start Mirror* |
| Microphone, Speech Recognition | Voice Capture | the first recording |
| Accessibility | Cleaning Lock, Window Snapping, Voice Capture | *Start Cleaning Lock*, the first snap, the first *Insert into Active App* press |
| Screen Recording | Color Picker & QR, Clipboard & OCR | *Scan QR on Screen*, *Recognize Text from Screen* |
| System Audio Recording | Audio Waveform, Per-App Audio, Equalizer | *Connect* |
| Bluetooth, Downloads folder | Bluetooth Battery, Downloads | *Connect* |
| Local Network | LAN Share | the first share |
| Location | Weather | *Use my location* (a typed city needs none) |
| Notifications | Timers | you turn on completion notifications (packaged app only) |

Plugins that need only a token or key (Slack, Spotify's queue, Cloud Upload, Jira, Pull Requests, AI
Quota) store it in the Keychain, which may show the system's own Keychain prompt, and ask for no other macOS permission. Disks, Meeting Status, Breaks, Launcher,
Notifications and the others not listed declare no permission. Meeting Status opens no audio stream
and no capture session, so neither the microphone nor the camera prompt can appear; that is argued
from the headers and one run on a Mac without a camera, not seen on every kind of hardware.

## Needs real hardware

All plugins are covered by unit tests that replace the outside world with fakes, and the screenshots
above are made with the same fakes. These have therefore never met the real thing, and the first
run on a Mac may show a bug:

- **Audio:** Audio Waveform, Per-App Audio and the Equalizer have not run against a real Core Audio
  Process Tap, speakers, headsets or a call. The opt-in compact music visualizer has not been checked
  with a live Process Tap (reactivity, smoothness, sleep/screen-lock pause, Reduce Motion static
  state, or battery draw).
- **Media queues:** Apple Music's *Playing Next* queue (shuffled vs unshuffled and click-to-skip)
  and YouTube Music's live DOM queue selectors and fallback transition have not run against live
  Music.app or browser sessions.
- **Voice and text:** Voice Capture has not heard a real microphone, Apple's on-device models, a
  `whisper.cpp` binary, a live Hugging Face model download, Reminders, Calendar or the ⌥ Space
  shortcut. Inserting a dictation has not met Notes, a browser, an Electron app or Terminal, and
  summaries have not met a live Foundation Models session or a real agent CLI. Translate has not met
  installed language packs, and Quick Calc has not made its one request.
- **Permissions and prompts:** Local Network and firewall for LAN Share, Accessibility for Cleaning
  Lock, Window Snapping and inserting a dictation, Screen Recording for the QR scanner and for
  *Recognize Text from Screen*, the first-run onboarding window, the Focus filter in System Settings, EventKit Reminders & Calendar TCC
  prompts in Tasks & Planner, notifications across relaunch for Timers, and Automation, Bluetooth,
  camera and location prompts of the earlier plugins.
- **Input and windows:** the Cleaning Lock keyboard and mouse block and its Esc exit, snapping real
  windows (also across displays), the Mic Mute configurable global shortcut (`⌥⇧M`), the Launcher
  (`NSMetadataQuery`, floating panel, `⌥⇧L`), and the Teleprompter on a Mac with a notch, over
  screen sharing, with hover in windows that are not key.
- **Accounts and the network:** the sign-in and token refresh of Cloud Upload with a real Google
  Drive or Dropbox account, of the Spotify *Playing Next* queue with a real Client ID (whether
  Spotify's dashboard accepts the redirect `http://127.0.0.1/callback` without a port is unconfirmed),
  and of Slack with a real token, LAN Share with a phone scanning the QR code, Weather, Lyrics,
  GitHub/GitLab Pull Requests, Codex CLI live runs, and the AI quota providers.
- **Devices and calls:** Disks with a real drive, card, disk image and network share, and Meeting
  Status with a real call (the camera signal, and a headset or AirPods).
- **Files and processes:** the file-drop chooser with a real drag from Finder, File Converter with a
  real `ffmpeg` and real HEIC and WebP encoders, Shortcuts with your own shortcuts, `notchctl` talking
  to the packaged app's Local API socket, and Notch Terminal with real commands.

The checklist with the exact things to try is in
[`docs/ORCHESTRATION_PLAN.md`](docs/ORCHESTRATION_PLAN.md#hardware-verification-checklist).

## Requirements

- Apple silicon (M1 or later)
- macOS 26 (Tahoe) or macOS 27 (Golden Gate)
- Xcode 26 or later to build

Intel Macs and earlier versions of macOS are not supported.

## Build and run

```bash
swift build
swift test
swift run NotchRigApp
```

Look for the icon in the menu bar: it opens the Command Palette and Settings, and quits the app.
Hover over the notch or pill to expand it, and swipe horizontally to switch plugins.

The SDK, the core logic and the plugins' logic are plain Swift, so `swift build` and `swift test`
also work on Linux with Swift 6.2 or later and the `zip` and `unzip` packages. The app itself is built only on macOS.

## Build the app

`swift run` is enough to try the notch, but the Focus filter, *Launch at login* and updates need an
`.app` bundle:

```bash
Scripts/build-app.sh --version 0.1.0     # dist/NotchRig.app
Scripts/build-dmg.sh --app dist/NotchRig.app --version 0.1.0
```

Pushing a tag `v*` runs the release workflow, which publishes the `.dmg`, a `.sha256` checksum, a
Homebrew cask (for stable releases) and the Sparkle feed; see
[`Packaging/Homebrew/README.md`](Packaging/Homebrew/README.md). There is no release yet.

### First launch (unsigned / ad-hoc builds)

Unless the release workflow is configured with Apple Developer ID secrets (below), builds are
ad-hoc signed and not notarized. On macOS 26 (Tahoe) and macOS 27 (Golden Gate), Gatekeeper will
block the first launch of a downloaded unsigned app.

1. Verify the checksum before opening the disk image:

   ```bash
   shasum -a 256 -c NotchRig-<version>-arm64.dmg.sha256
   ```

2. Drag **NotchRig.app** into `/Applications` and try to open it once. Dismiss the Gatekeeper
   warning.
3. Open **System Settings › Privacy & Security**, scroll to **Security**, click **Open Anyway**
   next to the notice for NotchRig, and confirm with Touch ID or your password. (On macOS 26/27,
   right-clicking the app and choosing **Open** no longer bypasses Gatekeeper for unnotarized
   builds.)
4. *Optional CLI alternative:* after verifying the `.sha256` checksum against the GitHub Release,
   you can remove the quarantine attribute from the installed app bundle:

   ```bash
   xattr -dr com.apple.quarantine /Applications/NotchRig.app
   ```

   Only run this for a build you verified or built yourself, because removing quarantine disables
   Gatekeeper checks for that app.

### Optional signed & notarized releases (GitHub Actions secrets)

The release workflow supports optional Apple Developer ID signing (Hardened Runtime with secure
timestamp) and notarization via an App Store Connect **Team API Key**:

| Secret | Description |
| --- | --- |
| `APPLE_DEVELOPER_ID_CERT_P12_BASE64` | Base64-encoded `.p12` containing the Developer ID Application certificate and private key |
| `APPLE_DEVELOPER_ID_CERT_PASSWORD` | Password used to export the `.p12` file |
| `APPLE_SIGNING_IDENTITY` | Signing identity (e.g. `Developer ID Application: Your Name (TEAMID)`) |
| `APPLE_NOTARY_KEY_BASE64` | Base64-encoded App Store Connect Team API key (`.p8`) |
| `APPLE_NOTARY_KEY_ID` | App Store Connect API Key ID |
| `APPLE_NOTARY_ISSUER_ID` | App Store Connect API Issuer ID (UUID) |

- **0 of 6 set:** builds and publishes an ad-hoc signed `.dmg` with its `.sha256` checksum.
- **6 of 6 set:** imports the certificate into an ephemeral keychain, signs `NotchRig.app` and the
  `.dmg`, submits to `xcrun notarytool`, staples and validates the ticket, checks `spctl`, then
  recomputes `.sha256`, the Sparkle EdDSA signature/appcast, and the Homebrew cask SHA-256 against
  the final stapled `.dmg`.
- **1–5 of 6 set:** the workflow fails fast and lists only the missing secret names so a
  misconfiguration never silently ships an unsigned release.

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/NotchPluginSDK` | The `NotchPlugin` protocol and everything a plugin may use |
| `Sources/NotchCore` | Plugin registry, Live Activities, Command Palette, settings, window, `Resources/Localizable.xcstrings` (`en`/`pl`) |
| `Sources/PluginTimers` | Timers plugin and reference implementation |
| `Sources/PluginFileShelf` | File Shelf plugin |
| `Sources/PluginCalendar` | Calendar plugin; one of the modules that use EventKit (with Tasks & Planner and Voice Capture) |
| `Sources/PluginCameraMirror` | Camera Mirror plugin; the only one that opens a camera capture session (Meeting Status only reads a device flag) |
| `Sources/PluginMicMute` | Microphone Mute plugin; the one that changes the default input device's mute state through CoreAudio |
| `Sources/PluginClipboardOCR` | Clipboard & OCR plugin, including *Recognize Text from Screen*; it and `PluginColorPickerQR` (QR codes) are the modules that use Vision |
| `Sources/PluginMediaCore` | Playback model, coordinator and player UI shared by the media plugins |
| `Sources/PluginSpotify`, `Sources/PluginAppleMusic` | One plugin per player; Spotify also does OAuth PKCE for its *Playing Next* queue |
| `Sources/PluginYouTubeMusic`, `Sources/PluginLyrics` | YouTube Music and Lyrics plugins |
| `Sources/PluginAudioOutput`, `Sources/PluginAudioWaveform` | Audio plugins; the waveform has its own Core Audio Process Tap |
| `Sources/PluginDownloadsActivity`, `Sources/PluginWeather` | Download progress and the forecast |
| `Sources/PluginBookmarks`, `Sources/PluginTasksPlanner` | Browser tabs and tasks; Tasks & Planner is the only module that uses SwiftData |
| `Sources/PluginFileConverter`, `Sources/PluginCloudUpload`, `Sources/PluginLANShare` | The three plugins that take dropped files besides the shelf: convert, upload, share on the local network |
| `Sources/PluginQuickCalc`, `Sources/PluginTranslate`, `Sources/PluginColorPickerQR`, `Sources/PluginShortcuts` | Calculator, translation, color picker with QR scan, Apple Shortcuts |
| `Sources/PluginVoiceCapture`, `Sources/PluginTeleprompter`, `Sources/PluginNotifications` | Voice commands and opt-in `whisper.cpp` model manager; the script under the camera; filtered notification queue (no private APIs) |
| `Sources/PluginLauncher` | Local app, file (`NSMetadataQuery`), System Settings and snippet launcher |
| `Sources/PluginLocalAPI`, `Sources/NotchCTL` | Same-UID `AF_UNIX` NDJSON Live Activity API plugin and Linux-compatible `notchctl` CLI |
| `Sources/PluginPerAppAudio`, `Sources/PluginEqualizer` | Per-app volume and the equalizer; each owns a Core Audio Process Tap |
| `Sources/PluginNotchTerminal` | Commands from the notch |
| `Sources/PluginCleaningLock`, `Sources/PluginEyeBreak`, `Sources/PluginWindowSnapping` | Wellbeing and window plugins (`PluginEyeBreak` is shown as *Breaks*); Cleaning Lock and Window Snapping use Accessibility |
| `Sources/PluginDisks` | Drive connect notice and safe eject (`NSWorkspace`, DiskArbitration for metadata) |
| `Sources/PluginMeetingStatus`, `Sources/PluginSlack` | Call detection from microphone and camera use (CoreAudio, AVFoundation flags); Slack mentions and status |
| `Sources/PluginSystemHUD`, `Sources/PluginKeepAwake`, `Sources/PluginBattery` | System plugins |
| `Sources/PluginBluetoothBattery`, `Sources/PluginSystemMonitor`, `Sources/PluginHardwareAlerts` | Accessories, load and hardware warnings |
| `Sources/PluginKeychain` | Keychain access that every plugin may use; Cloud Upload, Spotify and Slack keep their tokens there |
| `Sources/OAuthLoopback` | The `127.0.0.1` redirect listener and shared `OAuthPKCE` / FIPS 180-4 `OAuthSHA256` / `OAuthEncoding` (`OAuthPKCE.swift`) that OAuth sign-ins share (Spotify, Cloud Upload); not a plugin |
| `Sources/ProcessSpawn` | Shared `ProcessGroupSpawn.swift` helper used by all five `posix_spawn` process-group runners; not a plugin |
| `Sources/VoiceCaptureWiring` | Not a plugin: the Voice Capture dispatcher and the route table from a spoken command to the command key of Timers, Bookmarks and Keep Awake, plus the hand-off of a note to the AI agents, all testable |
| `Sources/DevHubCore` | Contracts, process runner and Keychain access shared by the Dev Hub plugins |
| `Sources/PluginJira`, `Sources/PluginWorktreeOpenSpec`, `Sources/PluginAIAgents` | Dev Hub plugins |
| `Sources/PluginGitPRMonitor` | Pull Requests plugin: GitHub PRs and GitLab MRs (REST API v4), CI status and review requests |
| `Sources/PluginAIQuota` | AI Quota plugin: usage of Copilot, Claude API organizations and Codex |
| `Sources/NotchRigApp` | App entry point and `Resources/Localizable.xcstrings` (`en`/`pl`); `BuiltInPlugins.swift` is the only place that knows which built-in plugins exist |
| `Examples/SampleExternalPlugin` | Standalone SwiftPM template for building a `.notchplugin` bundle |
| `docs/EXTERNAL_PLUGINS.md` | Public `NotchPluginSDK 1.1.0` (`1.0.0`-compatible) versioning, wire protocol and external plugin guide |
| `docs/spikes` | Go / No-Go spike reports: `#39` (notifications / inline reply), `#42` (Lock Screen), `#66` (camera island), `#70` (compact music visualizer), and `PLG-SYS-02` (Apple Silicon thermals & fans) |
| `Tests/NotchCoreTests` | Unit tests |
| `LICENSE` | GNU Affero General Public License v3.0 |
| `NOTICE` | Copyright line and the short AGPL notice for NotchRig |
| `THIRD_PARTY_NOTICES.md` | License of the bundled Sparkle framework |

## Write a plugin

1. Add a directory `Sources/Plugin<Name>` that depends only on `NotchPluginSDK`. `Package.swift`
   finds it by itself; it needs an entry only for a dependency beyond the SDK.
2. Implement `NotchPlugin`; `Sources/PluginTimers` is a complete example.
3. Register it in `Sources/NotchRigApp/BuiltInPlugins.swift`, at the end of the group of its kind.
4. To take dropped files, adopt `FileDropReceiver` and declare a `FileDropOffer` that is as narrow as
   what the plugin can read. The notch offers it a drop only if it takes every file, and lets the
   user choose when several plugins qualify (or when the offer sets `requiresChooser`, as Cloud
   Upload and LAN Share do).
5. A plugin that sends the user's files or data off the Mac sets `isEnabledByDefault = false`, or does
   nothing until the user has configured it, and is listed in
   [What leaves your Mac](#what-leaves-your-mac).

The rules a plugin must follow are in [`ARCHITECTURE.md`](ARCHITECTURE.md). External plugins are
documented in [`docs/EXTERNAL_PLUGINS.md`](docs/EXTERNAL_PLUGINS.md).

## License

NotchRig is free software under the [GNU Affero General Public License v3.0](LICENSE) only
(`AGPL-3.0-only`). [`NOTICE`](NOTICE) carries the copyright line and the short notice, and
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) the license of the bundled Sparkle framework.

- **Allowed:** use, study, modify, and redistribute NotchRig or a fork, privately or publicly,
  including for a fee, as long as every distributed version stays under the AGPL and its notices
  are kept. A business, a school, or a paid product built on top of it needs no separate permission.
- **Required:** if you distribute the app, or run a modified version as a network service, you must
  publish the complete corresponding source of that version under the AGPL. A fork cannot be closed.
- **App Store:** the App Store terms add restrictions the AGPL does not allow, so NotchRig is not
  distributed there. Distributing a build through a store with those terms is a use the license
  does not grant.

This is an OSI-approved open-source license, and GitHub shows it as `AGPL-3.0` in the repository
sidebar, so the repository is searchable by license type. External plugins link
`NotchPluginSDK` as a library; a plugin that only does so can keep its own license. See
[`docs/EXTERNAL_PLUGINS.md`](docs/EXTERNAL_PLUGINS.md) for the SDK surface. For a different
licensing arrangement, contact the author through the GitHub profile of
[@p4cino](https://github.com/p4cino).
