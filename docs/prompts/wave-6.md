# Wave 6 & Wave 7: high-risk spikes, signing, and public SDK

Start every thread with the block of [`common.md`](common.md), then the task below. Run at most
3–4 threads in parallel (each in its own fresh worktree from `origin/main`). Wave 6 issues (`#39`,
`#42`) are spike-first: establish verified public-API boundaries and a Go / No-Go recommendation
before writing speculative UI or hacks.

Order of merging: `#42` and `#43` are independent of plugin registration. `#39` (if it ships
`PluginNotifications`) and `#41` (if it edits `NotchPluginSDK`) should be coordinated carefully; merge
one at a time and re-run the quality gate on `main` after each merge.

---

## Wave 6 — High-Risk Spikes (Go / No-Go RFCs)

### #39 Notifications & Inline Reply Spike (`PluginNotifications`, `PLG-COMM-02`)

```text
TASK: GitHub issue #39, PluginNotifications (PLG-COMM-02 Mirroring & PLG-COMM-02b Inline Reply Spike).

First read `gh issue view 39 --comments`, BACKLOG.md (E6 decision rule), and `NotchCore` Focus Filter
policy (`CORE-06`).

Hard rule from BACKLOG.md: no private APIs, no Full Disk Access in default plugins, and no fragile
Accessibility hacks shipped silently. Document exact public-API boundaries on macOS 26/27 first.

Deliverables:
1. Written spike report in `docs/spikes/notifications-inline-reply.md`:
   - Evaluate what public APIs exist on macOS 26/27 for reading/mirroring third-party notifications
     (Notification Center has no general public read API; note Accessibility/TCC boundaries, risk,
     and breakage across macOS updates).
   - Spike `PLG-COMM-02b`: evaluate feasibility and public-API boundaries for inline replies in
     iMessage, WhatsApp, and Slack on macOS 26/27 without private APIs.
   - Give an explicit Go / No-Go recommendation for each capability (local/script-fed mirroring vs
     third-party mirroring vs inline replies).
2. `PluginNotifications` SPM module (`Sources/PluginNotifications/`, `isEnabledByDefault = true`
   only if it uses zero unsolicited permissions and zero private APIs):
   - Clean per-app allow/deny filter engine and dismissible notification queue behind a
     `NotificationIngestor` protocol (so tests and future safe sources such as local API/CLI or
     explicitly opted-in sources plug in cleanly without coupling to private APIs).
   - Respects macOS Focus Filters (`CORE-06` / `FocusPolicy`) and clears/stops cleanly in `stop()`
     with zero overhead when disabled.
   - Plain Swift core logic compiling on Linux; macOS views under `macOS/` respecting the
     `608 × 192 pt` expanded-notch layout budget (`ScrollView(.vertical)` with pinned header/footer).
   - Expanded view states clearly that macOS does not grant public third-party notification read
     access (no misleading mock feed or silent Accessibility prompt).

Permissions: none requested at `start()` (do NOT add Accessibility prompts without an explicit
user-triggered opt-in decision reviewed in the spike report).
Tests: per-app allow/deny filtering, queue ordering/cap/dismissal, Focus Filter suppression,
`stop()` teardown leaving zero tasks/observers/activities, disabled plugin zero overhead, and
Swift 6 strict concurrency (`ExistentialAny`, `-Xswiftc -warnings-as-errors`).
```

---

### #42 Lock Screen Widgets Spike (`PLG-COMM-05`)

```text
TASK: GitHub issue #42, PluginLockScreen (Spike / High-Risk).

First read `gh issue view 42 --comments`. This is a technical Go / No-Go spike on macOS 26/27
Apple Silicon. Do NOT weaken SIP, do NOT call private WindowServer/SkyLight APIs, and do NOT force
production UI where public APIs cannot safely operate.

Deliverables:
1. Written spike report in `docs/spikes/lock-screen-widgets.md`:
   - Document supported vs restricted macOS 26/27 `NSWindow.Level` / `CGWindowLevel` values and
     Lock Screen / `loginwindow` / `ScreenSaverEngine` session isolation on Apple Silicon.
   - Verify what public APIs allow (e.g., session lock/unlock notifications via
     `DistributedNotificationCenter` / `NSWorkspace`, WidgetKit limits on Lock Screen vs Desktop,
     pre-lock/post-unlock state) vs what requires private APIs or SIP weakening.
   - Document exact technical findings, security/stability tradeoffs, reproducible probe evidence
     (without modifying user lock-screen state dangerously), and a clear **Go / No-Go** verdict.
2. Branch cleanly on the verdict:
   - If **Go** via public APIs: add a minimal, opt-in/toggleable `PluginLockScreen` prototype with
     zero overhead when disabled and full unit tests.
   - If **No-Go** without private APIs: ship the RFC report cleanly with no production hack, update
     no `BuiltInPlugins.swift` registration, and recommend closing `#42` as deferred / won't-build
     via public APIs.

Permissions: none.
Tests: if a prototype module is added, include lifecycle/teardown tests and run the full quality
gate. If docs-only No-Go, still run `swift format lint --strict --recursive Sources Tests Package.swift`.
```

---

## Wave 7 — Distribution & Public SDK

### #43 Optional Developer ID Signing & Notarization (`DIST-02`)

```text
TASK: GitHub issue #43, Apple Developer ID Signing & Notarization (Optional).

First read `gh issue view 43 --comments`, `.github/workflows/release.yml`, `Scripts/build-app.sh`,
`Scripts/build-dmg.sh`, `Packaging/Homebrew/README.md`, and `README.md`.

Note: `Scripts/build-app.sh` already supports `--sign-identity`, and `release.yml` produces an
ad-hoc signed `.app` + `.dmg` + `.sha256` with zero signing secrets.

Deliverables:
1. Conditional signing & notarization steps in `.github/workflows/release.yml` (and minimal helper
   script changes only if needed):
   - Activated ONLY when Developer ID signing & notarization secrets are configured (e.g.,
     certificate `.p12`, certificate password, Team ID / Apple ID / app-specific password or App
     Store Connect API key).
   - Import certificate into a temporary ephemeral keychain (always deleted in an `if: always()`
     cleanup step), sign with Hardened Runtime + timestamp (`codesign`), submit `.dmg` with
     `xcrun notarytool submit --wait`, staple with `xcrun stapler staple`, and verify with
     `spctl -a -t open --context context:primary-signature -v` / `codesign --verify --deep --strict`.
   - When secrets are absent, skip signing/notarization cleanly and still publish the ad-hoc signed
     `.dmg` + `.sha256` checksum without failing.
   - Zero secrets printed in logs, command lines, or artifacts.
2. Clear unsigned/ad-hoc first-launch instructions in `README.md`:
   - Explain macOS 26/27 Gatekeeper behavior on ad-hoc signed open-source builds and safe first-launch
     steps (System Settings › Privacy & Security › Open Anyway, or `xattr -dr com.apple.quarantine`
     caveat) matching `Packaging/Homebrew/README.md`.
3. Security & workflow audit: independent second-model review (`VERDICT: PASS`) covering keychain
   hygiene, secret handling, YAML injection prevention (env vars, never raw `${{ }}` inside shell
   scripts), and both signed and unsigned paths.

Note: GitHub Actions billing may block remote CI runs; validate YAML syntax locally (e.g., Python
YAML parser / `actionlint` if installed) and dry-run shell logic safely without real certificates.
```

---

### #41 Public `NotchPluginSDK` & External Plugins (`DIST-03`)

```text
TASK: GitHub issue #41, Public NotchPluginSDK for Community External Plugins.

First read `gh issue view 41 --comments`, `Package.swift`, `Sources/NotchPluginSDK/`,
`Sources/NotchCore/Plugin/`, and `ARCHITECTURE.md` (§1–§6).

Deliverables:
1. Stabilize & document `NotchPluginSDK`:
   - Audit every public type/protocol (`NotchPlugin`, `PluginManifest`, `PluginContext`,
     `PluginPermission`, `LiveActivity`, `FileDropOffer` incl. `requiresChooser`, Command Palette
     registration, lifecycle contract, semantic versioning policy).
   - Add clear DocC comments and a concise SDK versioning & authoring guide in `docs/` (keeping
     `NotchPluginSDK` free of `NotchCore`, `PluginKeychain`, `Security`, and plugin imports).
2. Safe external plugin discovery & isolated loading boundary (`.notchplugin` / XPC):
   - External plugins live in a dedicated user folder (e.g., Application Support), are **disabled
     by default**, and require explicit user trust/enable confirmation in *Settings › Plugins*
     showing manifest metadata and declared permissions.
   - Validate bundle structure, manifest JSON/metadata, ABI/SDK version compatibility, code-signing
     / symlink containment (reject path traversal and symlinks escaping the plugin folder).
   - Isolate execution out-of-process (XPC service / separate helper process boundary) so an external
     plugin crash or hang cannot crash the notch shell; implement timeout/teardown cleanly in
     `stop()`.
3. Starter template / example plugin & developer documentation showing how a third-party developer
   builds and installs a `.notchplugin` without editing core app sources.
4. Tests: discovery, manifest validation, SDK version mismatch rejection, symlink/traversal
   rejection, default-disabled & explicit trust gating, out-of-process crash isolation (or pure
   Swift supervisor protocol tests + macOS XPC integration tests), and full teardown on `stop()`.
```

---

## Optional Backlog Candidates (`#66`–`#71`)

Outside Waves 6–7 (from the competitive review). Check dependencies before scheduling:

| Issue | Title | Kind / Dependency |
| --- | --- | --- |
| `#66` | `[CORE-12]` Camera island on new MacBook Pro | Spike (Go / No-Go; verify hardware & public API first) |
| `#67` | `[CORE-13]` Settings per display | Standalone feature (display picker, stable display IDs) |
| `#68` | `[PLG-UTIL-09]` `PluginLauncher` | Blocked on `CORE-07` (global shortcut without Accessibility) |
| `#69` | `[PLG-MEDIA-08]` "Playing Next" queue | Depends on `PLG-MEDIA-03` (Spotify OAuth PKCE + Keychain) |
| `#70` | `[PLG-MEDIA-09]` Compact notch music visualizer | Spike (SDK decision + CPU budget) |
| `#71` | `[PLG-COM-08]` iPhone & Android companion apps | Spike (unblocked; `#40` LAN Share is merged) |
