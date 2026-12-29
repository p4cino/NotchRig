# External Plugins & `NotchPluginSDK` Guide

Notch Hub exposes `NotchPluginSDK` as a standalone Swift package library and supports community
external plugins packaged as `.notchplugin` bundles running in isolated child processes.

---

## 1. `NotchPluginSDK` Public API

`NotchPluginSDK` has zero internal dependencies (`NotchCore`, `PluginKeychain`, `Security`, and
built-in `Plugin*` modules are strictly excluded).

Core types:

- **`NotchPlugin`**: Main-actor lifecycle contract (`manifest`, `start(context:)`, `stop()`, and
  optional macOS SwiftUI `makeExpandedView()` / `makeSettingsView()`).
- **`PluginManifest` / `PluginID` / `PluginCategory` / `PluginPermission`**: Static plugin
  metadata readable without instantiating the plugin.
- **`PluginContext` / `PluginHost` / `PluginContextError`**: Scoped access to Live Activities,
  Command Palette actions, `context.run(_:)` structured tasks, declared permission prompts, and
  namespaced preferences. Becomes permanently inert after disable.
- **`LiveActivity` / `LiveActivityPriority` / `SmartContext`**: Ongoing notch status items using
  static text, progress, or system-animated `.countdown` / `.elapsed` dates.
- **`PluginCommand`**: Actions registered in the Command Palette and optionally referenced by
  `LiveActivity.Action`.
- **`FileDropReceiver` / `FileDropOffer`**: Optional drag-and-drop capability for in-process
  plugins (including `requiresChooser` for irreversible or network-egress actions).
- **`KeyValueStore`**: Minimal persistence protocol for small non-secret preferences.
- **`NotchPluginSDKVersion`**: Semantic versioning value (`current == 1.2.0`), strict parser, and
  compatibility check.

---

## 2. Semantic Versioning Policy

`NotchPluginSDKVersion` enforces strict `MAJOR.MINOR.PATCH` strings (no `v` prefix, whitespace,
pre-release suffixes, negative values, or leading zeros on multi-digit components).

Compatibility rules (`current.isCompatible(with: required)`):

- Major versions must match (`current.major == required.major`).
- For pre-1.0 versions (`major == 0`), minor versions must match exactly (`0.2.x` only accepts
  `0.2.y`).
- For 1.0 and later (`major >= 1`), the host supports any required minor version less than or equal
  to its own (`1.2.0` accepts `1.0.0`, `1.1.0`, and `1.2.0`, but rejects `1.3.0` and `2.0.0`).

---

## 3. `.notchplugin` Bundle Layout & `manifest.json`

External plugins live in:

```text
~/Library/Application Support/NotchHub/ExternalPlugins/
```

Each plugin is a directory ending in `.notchplugin`:

```text
SampleExternalPlugin.notchplugin/
├── manifest.json
└── SampleExternalPlugin   # executable (chmod 755)
```

Example `manifest.json`:

```json
{
  "id": "com.example.notchhub.sample",
  "name": "Sample External Plugin",
  "shortName": "Sample",
  "summary": "Demonstrates an isolated out-of-process Notch Hub plugin using NDJSON IPC.",
  "category": "productivity",
  "systemImage": "sparkles",
  "version": "1.0.0",
  "sdkVersion": "1.0.0",
  "executable": "SampleExternalPlugin",
  "permissions": []
}
```

### Validation Rules

| Field | Rule |
| --- | --- |
| File size | Maximum 64 KiB |
| `id` | Reverse-DNS identifier, 3–128 chars, ≥ 2 dot-separated segments (`[A-Za-z0-9_-]`, starting alphanumeric) |
| `name` | 1–64 chars (control characters stripped) |
| `shortName` | Optional, 1–24 chars (defaults to `name`) |
| `summary` | 1–240 chars (control characters stripped) |
| `category` | One of `communication`, `developer`, `media`, `productivity`, `system` |
| `systemImage` | SF Symbol name, 1–64 chars (`[A-Za-z0-9._-]`) |
| `version` | Strict `MAJOR.MINOR.PATCH` |
| `sdkVersion` | Strict `MAJOR.MINOR.PATCH`, compatible with `NotchPluginSDKVersion.current` |
| `executable` | Relative path (1–256 chars); no leading/trailing `/`, no `\`, no `..` or `.`, no control characters |
| `permissions` | Optional array of valid `PluginPermission` raw values |

Discovery also enforces:

- Bundle, `manifest.json`, and executable canonical paths (via POSIX `realpath`) must stay strictly
  contained inside their parent directories — symlinks escaping the root or bundle are rejected.
- Executable must be a regular file with execute permission (`+x`).
- Duplicate plugin IDs are rejected deterministically.
- Errors are reported per bundle in *Settings › Plugins › External Plugins* without blocking other
  valid plugins.

---

## 4. NDJSON Wire Protocol (stdin / stdout)

External plugins communicate with Notch Hub using **newline-delimited UTF-8 JSON (NDJSON)** over
`stdin` (host → plugin) and `stdout` (plugin → host). Every line must be **≤ 64 KiB** (`65536`
bytes). `stderr` is drained and discarded so verbose diagnostics never stall the pipe.

### Lifecycle

1. Notch Hub spawns the executable directly (zero shell) and starts a handshake timer (default
   5 seconds).
2. The plugin MUST emit `ready` as its first message with a compatible `sdkVersion`.
3. Notch Hub cancels the handshake timer, marks the plugin `running`, and sends `start`.
4. The plugin publishes Live Activities, commands, and optional expanded card text in response to
   events (zero idle polling).
5. On disable or quit, Notch Hub sends `stop` (best-effort) and synchronously terminates the
   plugin's process group.

### Host → Plugin Messages

| Message | JSON |
| --- | --- |
| Start | `{"type":"start"}` |
| Stop | `{"type":"stop"}` |
| Perform command | `{"type":"performCommand","key":"ping"}` |
| Update setting (`1.2.0+`) | `{"type":"updateSetting","key":"showProgress","value":true}` |

### Plugin → Host Messages

| Message | JSON |
| --- | --- |
| Handshake | `{"type":"ready","sdkVersion":"1.2.0"}` |
| Publish activity | `{"type":"publishActivity","id":"status","title":"Sample","contentText":"Ready","systemImage":"sparkles","priority":1}` |
| Clear activity | `{"type":"clearActivity","id":"status"}` |
| Register commands | `{"type":"registerCommands","commands":[{"key":"ping","title":"Ping","keywords":["sample"],"systemImage":"sparkles"}]}` |
| Clear commands | `{"type":"clearCommands"}` |
| Expanded text (`1.0.0+`) | `{"type":"setExpandedText","title":"Sample Plugin","body":"Line 1\nLine 2"}` |
| Expanded card (`1.2.0+`) | `{"type":"setExpandedCard","title":"Sample Plugin","subtitle":"Ready","body":"Details","rows":[{"label":"Count","value":"1","systemImage":"number"}],"progress":{"label":"Progress","value":0.5,"detail":"50%"},"actions":[{"title":"Increment","commandKey":"ping","systemImage":"plus","style":"prominent"}]}` |
| Register settings (`1.2.0+`) | `{"type":"registerSettings","fields":[{"key":"showProgress","title":"Show progress","summary":"Display bar","kind":{"type":"toggle","defaultValue":true}}]}` |
| Log | `{"type":"log","level":"info","message":"Hello"}` |

Plugins targeting `1.0.0` or `1.1.0` continue to run unchanged on a `1.2.0` host: `setExpandedText`
remains fully supported alongside the richer declarative `setExpandedCard`, and `registerSettings`
is optional. When a plugin sends `registerSettings`, the host validates the schema, restores any
persisted values from `KeyValueStore` (under `external.<pluginID>.setting.<key>`), falls back to
each field's default, and immediately pushes `updateSetting` frames for each field. Supported
`SettingFieldKind` values are:

- `toggle`: `{"type":"toggle","defaultValue":true}`
- `text`: `{"type":"text","defaultValue":"","placeholder":"Optional"}`
- `choice`: `{"type":"choice","options":["Compact","Detailed"],"defaultValue":"Compact"}`

`updateSetting` encodes `value` as a JSON boolean, finite number, or string.

`priority` maps to `LiveActivityPriority.rawValue`: `0` (`ambient`), `1` (`standard`), `2`
(`timeSensitive`). Values above `2` (such as `3` / `critical`) are clamped to `timeSensitive` so
external plugins cannot bypass macOS Focus filters.

### Wire Limits

| Limit | Maximum |
| --- | --- |
| Frame line length | 64 KiB (`65536` bytes) |
| Concurrent Live Activities per plugin | 16 |
| Commands per plugin (`registerCommands`) | 64 (unique `key` required) |
| Keywords per command (`maxKeywordsPerCommand`) | 16 |
| Identifier / command / setting key (`maxIdentifierLength`) | 128 chars |
| Title / row label / action title (`maxTitleLength`) | 80 chars |
| Activity `contentText` / card subtitle / row value / progress detail (`maxContentTextLength`) | 120 chars |
| Expanded card body (`maxExpandedBodyLength`) | 4096 chars (rendered in a scrollable card) |
| Declarative card rows (`maxCardRows`) | 16 |
| Declarative card actions (`maxCardActions`) | 8 |
| Declarative setting fields (`maxSettingsFields`) | 16 (unique `key` required) |
| Choice setting options (`maxChoiceOptions`) | 16 (non-empty, unique, default must match) |
| Setting string value (`maxSettingStringLength`) | 1024 chars |
| Setting placeholder (`maxSettingPlaceholderLength`) | 120 chars |
| Setting summary (`maxSettingSummaryLength`) | 240 chars |
| Log message (`maxLogMessageLength`) | 1024 chars |
| Stdout event rate | 500 lines/second (bounded FIFO queue of 256 events) |

Display strings strip ASCII/Unicode control characters, bidi override/isolate controls, format
characters (preserving `U+200D` ZWJ only in display text), and `U+2028`/`U+2029` line/paragraph
separators.

---

## 5. Security & Crash-Isolation Model

- **Disabled & untrusted by default:** Discovering a `.notchplugin` bundle never executes it.
  Explicit approval in *Settings › Plugins › External Plugins › Trust & Enable…* is required.
- **SHA-256 trust pinning:** Approval records the executable's SHA-256 digest captured when the
  confirmation dialog opened. Confirming rejects stale approvals if the binary changed while the
  dialog was open. If the binary on disk later changes, trust is automatically invalidated
  (`trustInvalidated`), `isEnabled` is persisted as `false`, and the plugin will not run until
  explicitly re-approved.
- **Built-in ID reservation:** External plugins whose `id` matches any built-in plugin are rejected
  during discovery and defensively refused at launch and message dispatch.
- **Pre-spawn verification & process isolation:** Immediately prior to `posix_spawn`, the runner
  re-checks `realpath` containment inside `ExternalPlugins/` and the bundle, opens the binary with
  `O_RDONLY | O_NOFOLLOW | O_CLOEXEC`, verifies regular file + execute bit via `fstat`, and
  re-computes SHA-256 directly from that open descriptor. (Residual OS limitation: Darwin's
  `posix_spawn` takes a path rather than a file descriptor like `fexecve`, so a tiny OS-level race
  window remains between descriptor verification and kernel exec by another process running as the
  same user.) Launched directly (no `/bin/sh -c`) in its own process group (`POSIX_SPAWN_SETPGROUP`,
  `pgroup = 0`) with `POSIX_SPAWN_CLOEXEC_DEFAULT` and a minimal environment (`LC_ALL=C.UTF-8`,
  `PATH`, `HOME`, `TMPDIR` only). Host stdin sets `F_SETNOSIGPIPE` and `O_NONBLOCK` so a dead or
  stalled child can never crash or block Notch Hub.
- **Crash, flood & protocol safety:** Events flow through a single bounded FIFO `AsyncStream` (256
  events) with a 500 lines/s stdout rate limit so a flooding plugin cannot exhaust `@MainActor`
  tasks or reorder messages. On exit/crash, the runner unconditionally kills the process group after
  `waitid(WNOWAIT)` and before `waitpid`, preventing orphaned grandchildren holding stdout/stderr
  open from hanging the host. Any exit, timeout, malformed JSON, duplicate command key, or oversized
  frame clears all activities, commands, and expanded card, records the error in Settings, and never
  auto-loops restarts.
- **Focus Filters:** Running external plugins respect the active Focus filter policy just like
  built-in plugins.

> **Note:** Out-of-process isolation prevents plugin crashes from taking down Notch Hub and limits
> accidental descriptor/environment leakage, but external executables still run as the current user.
> Only trust plugins from authors you verify.

---

## 6. Building & Installing `SampleExternalPlugin`

A standalone starter template lives in `Examples/SampleExternalPlugin/`.

```bash
cd Examples/SampleExternalPlugin
./build.sh
```

Then install the assembled bundle:

```bash
INSTALL_DIR="$HOME/Library/Application Support/NotchHub/ExternalPlugins"
mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/SampleExternalPlugin.notchplugin"
cp -R SampleExternalPlugin.notchplugin "$INSTALL_DIR/"
```

Finally:

1. Open Notch Hub › **Settings › Plugins › External Plugins**.
2. Click **Rescan**.
3. Click **Trust & Enable…** on *Sample External Plugin* and confirm the SHA-256 digest.
4. Expand the notch to view the *Sample* tab, or open the Command Palette and run
   *Sample Plugin: Increment Counter*.

---

## 7. Community Catalog

The opt-in, serverless Git-based community plugin catalog (`Catalog/plugins.json`, manual-only
refresh in *Settings › Plugins › External Plugins › Community Catalog*) is documented in
[`docs/COMMUNITY_CATALOG.md`](COMMUNITY_CATALOG.md).
