# Wave 3: productivity and daily workflow

Four independent plugins, one thread each. Start every thread with the block of
[`common.md`](common.md), then the task below. They touch different files and can run in parallel.
All four add one line at the end of the everyday group in `BuiltInPlugins.swift`, so every PR after
the first needs a trivial merge of that file: keep all the lines. Nothing else is shared.

Order of merging does not matter. After the wave, the orchestrator closes it: demo data,
screenshots and the docs.

---

## #27 Tasks and Weekly Planner (`PluginTasksPlanner`)

```text
TASK: GitHub issue #27, PluginTasksPlanner.

Local tasks and quick notes stored with SwiftData, and an expandable weekly planner that shows the
EventKit events of each day next to the task inbox. Tasks are scheduled by dragging them onto a day.
Quick-add works from the expanded notch and from the Command Palette. This plugin is a target of the
later voice-capture plugin (#33), so give it a small, public-in-module "add task / add note" entry
point (a protocol with plain value parameters) that another plugin can later call through a command;
do not build the voice side.

Decisions to make in the plan and defend:
- Persistence: SwiftData behind a `TaskStore` protocol, store in the app's Application Support
  folder, 100% local, no iCloud/CloudKit configuration. The model types and the store live under
  `macOS/`; the logic (inbox, scheduling to a day, ordering, completion, notes) is plain Swift over the
  protocol and tested with an in-memory fake. Include a migration/versioning note, and a test that data
  survives creating a new store over the same location.
- EventKit: events are read-only context. Reuse the pattern of `PluginCalendar` (a source protocol, a
  mock source in tests), but do not import another plugin. Ask for calendar access only after the user
  pressed a connect button in the planner; with access refused or not yet asked, the planner still
  works with tasks alone. Never request EventKit access when the plugin is off or at `start()`.
  Do not write to the user's calendar or reminders.
- Time: week boundaries and "today" come from an injected calendar and clock (first weekday, time
  zone and daylight-saving changes are test cases).
- Live Activity: none by default; if you add a "due today" activity, it must be short-lived and
  optional.
- Drag and drop: scheduling by drag onto a day. Keep it within the plugin's own view; it must not
  interfere with the file-drop routing of the notch (`FileDropReceiver`); this plugin does not accept
  files.

Permissions: calendars (declared, requested lazily). `NSCalendarsFullAccessUsageDescription` is
already in `Packaging/Info.plist.template`.
Tests: CRUD, scheduling and rescheduling across days and weeks, notes, persistence across store
re-creation, week math (DST, first weekday), command palette quick-add, lifecycle, no EventKit access
when disabled or before Connect, access denied.
```

---

## #26 Bookmarks (`PluginBookmarks`)

```text
TASK: GitHub issue #26, PluginBookmarks.

Save the active browser tab (Safari, Chrome, Arc, Brave) to the notch with one action, organize it
with folders, tags and an optional note, and search it instantly from the notch and from the Command
Palette. A bookmark opens with one click. This plugin is a target of the later voice-capture plugin
(#33): expose a small "save current tab / search" entry point as commands, nothing more.

Decisions to make in the plan and defend:
- Capture: a static AppleScript per browser (the four scripts are constants in the source; no value
  from outside is ever interpolated into script text). The browser's answer is parsed as data
  (URL and title), and its URL scheme is validated (http and https only; refuse `javascript:`,
  `file:` and the like). Add a test that a title with quotes, newlines or AppleScript syntax cannot
  change what runs, and that a malicious URL is refused. Look at `PluginYouTubeMusic` for the
  Automation permission pattern (`context.requestAccess`, the Connect button, "no Automation
  granted" state) and `Packaging/NotchRig.entitlements` (apple-events is there). Only a browser
  that is running is asked; never launch a browser.
- Which browser: the frontmost supported browser, or the one the user picked in the plugin's
  settings. Say what happens with none running and with a browser that has no open window.
- Storage: local, in Application Support, behind a `BookmarkStore` protocol (a JSON file written
  atomically is enough; SwiftData is not required here). Folders, tags and notes; duplicates of
  the same URL are merged, not repeated. Search is plain Swift, case- and diacritic-insensitive,
  over title, URL, tags and note.
- Command Palette: one command to save the current tab and one per saved bookmark that matches (cap
  the number); opening goes through the app's opener protocol in the plugin's environment, so tests
  do not open anything.
- No favicons or page fetching: the plugin makes no network request.
- Global shortcut: there is none in the product yet (CORE-07); do not add one. "One shortcut" in the
  issue means one action reachable from the palette; say so in the PR.

Permissions: automation (declared, requested only on Connect). Nothing at `start()`.
Tests: the four capture scripts and their parsing (with a fake script runner), rejection of unsafe
URLs, folder/tag/note CRUD, duplicate merge, search, persistence, palette commands, lifecycle,
Automation denied, browser not running.
```

---

## #31 Downloads Activity (`PluginDownloadsActivity`)

```text
TASK: GitHub issue #31, PluginDownloadsActivity.

Show downloads that are in progress in the user's Downloads folder as a Live Activity with a
progress bar, and let the user drag the finished file out of the notch into any app, or reveal it in
Finder. The activity ends by itself a configurable number of seconds after the download finished.

Decisions to make in the plan and defend:
- Detection: watch the Downloads folder with `DispatchSource` file-system events or FSEvents (the
  watcher is behind a protocol; tests drive a fake that emits events). Partial files are
  `.download` (Safari; it is a bundle, so read its size and the `Info.plist` expected size),
  `.crdownload` (Chrome, Brave, Arc, Edge), `.part` (Firefox) and `.partial`. Progress needs a
  total: use the expected size where the browser exposes it (Safari's plist), otherwise show an
  indeterminate bar with the size so far. Do not invent a percentage.
- Rate: no polling loop while nothing is downloading. While at least one download is in progress, one
  sleeping task re-reads sizes about once a second; it stops when the last one ends. Say so in the
  plan; this is the documented exception to "no idle polling".
- Completion: the partial file is renamed to the final name; match the rename to the download that
  ended (by the stem of the name) and treat a partial file that disappears without a final file as
  cancelled, with no "finished" activity. Handle a name that changes (`name (1).pdf`).
- Live Activities: at most 2 download activities at once (the expanded strip clips beyond about 4 to 5); more
  downloads are summarized in one ("3 downloads"). One finished activity per file, ended after the
  delay (default 8 s, configurable).
- Drag out: the finished file is a `NSItemProvider` / file URL drag source in the expanded view. Check
  that it exists before offering it. Reveal in Finder is a button.
- Permission: the Downloads folder is protected. Use `PluginPermission.downloadsFolder`, declare it,
  and never touch the folder at `start()` before the user enabled the feature and pressed Connect (the
  first access is what makes macOS prompt). Add `NSDownloadsFolderUsageDescription` to
  `Packaging/Info.plist.template` if it is missing, and say so in the PR. When access is denied, show an
  explanation and an Open Settings button.
- Never read file contents, never send names anywhere. Only names and sizes in memory; nothing stored.

Tests: watcher events to activities, each browser's partial format, rename to completion, cancelled
download, name collision, many simultaneous downloads (summary), auto-dismiss with a manual clock,
`stop()` closes the watcher and cancels timers, access denied, not touching the folder before Connect.
```

---

## #34 Compact Weather (`PluginWeather`)

```text
TASK: GitHub issue #34, PluginWeather.

A compact weather widget in the expanded notch: current temperature, a condition icon and a short
forecast, from a keyless public source (use Open-Meteo), for a city the user types or, optionally,
for the current location.

Decisions to make in the plan and defend:
- Source: Open-Meteo forecast API and its geocoding API over HTTPS, no key and no account. Parse
  with `Codable` into your own small types; unknown or missing fields must not crash. Map WMO weather
  codes to a condition and an SF Symbol (day/night aware); an unknown code gets a neutral icon. Units
  (Celsius/Fahrenheit) follow the locale, with a setting.
- Privacy: the request carries only coordinates (rounded, for example to two decimals) and nothing
  that identifies the user or the Mac; use a generic `User-Agent`. Say in the plugin's settings what is
  sent. The HTTP client is behind a protocol (see `QuotaHTTPClient` in `PluginAIQuota`): HTTPS only,
  exact hosts, no redirects off those hosts, a response size cap, a timeout.
- Cache and refresh: keep the last good answer with its time, refresh at most every 30 minutes, and
  only while the plugin is enabled and its view is visible or a refresh is due when it becomes visible
  (no polling while hidden). Show the cached value with its age when offline; show an error state,
  not a stale value presented as fresh. Back off after failures.
- Location: the default is a manual city (geocoding search with a result list to pick from, stored
  locally). CoreLocation is optional and lazy: only after the user pressed "Use my location",
  through `context.requestAccess(to: .location)`, one fix, then the manager is released. Nothing is
  requested at `start()` or while disabled. `NSLocationWhenInUseUsageDescription` is already in the
  Info.plist template. CoreLocation lives under `macOS/` behind a protocol; tests use a fake.
- Live Activity: none by default. If you add a severe-weather or rain-soon activity, it is off by
  default and must not need extra requests.
- Zero network and zero location prompts when the plugin is disabled.

Permissions: location (declared, requested lazily). Network access needs none.
Tests: parsing of real-shaped fixtures (including missing fields and an unknown weather code), code
to icon mapping, units, cache freshness with a manual clock, offline and error states, backoff,
geocoding picker, manual city persistence, location denied, lifecycle (no request when disabled, none
while hidden), `stop()` cancels the in-flight request and drops a late answer.
```
