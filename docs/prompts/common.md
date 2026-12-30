# Common block for plugin threads

Paste this block, then the task of the issue (for example from [`wave-3.md`](wave-3.md)), into one
fresh thread per issue. One issue is one worktree from `origin/main`; never retarget a thread to
another issue.

It is rewritten after each wave with what the wave taught. Last updated after Wave 2 (PRs #138–#145).

```text
You implement one GitHub issue of NotchRig, an open-source macOS notch utility rig (Swift 6, SwiftPM,
arm64, macOS 26+). The issue is authoritative: run `gh issue view <N> --comments` first. Legacy
`PLG-*` IDs in BACKLOG.md can differ from the issue.

READ FIRST
- ARCHITECTURE.md (modules, plugin lifecycle §2, concurrency §3, permissions §6) and
  docs/ORCHESTRATION_PLAN.md.
- One finished plugin that is close to yours, for the conventions: PluginTimers (reference),
  PluginAIQuota (settings, Keychain, polling), PluginBluetoothBattery (permission, system source),
  PluginHardwareAlerts (IOKit observers), PluginAudioWaveform (a resource that must be released).

WHAT YOU MAY TOUCH
- `Sources/Plugin<Name>/` and `Tests/NotchCoreTests/<Name>/`.
- ONE line in the right group of `Sources/NotchRigApp/BuiltInPlugins.swift` (registration order is
  tab order; add yours at the end of its group: everyday, media, developer, system) and its
  `import`.
- `Package.swift` finds `Sources/Plugin*` by itself. Edit it only for a dependency beyond
  `NotchPluginSDK`, as one line in `pluginDependencies`.
- `BuiltInPlugins.swift` and `pluginDependencies` are where parallel branches still conflict (nine
  merges in Waves 4 and 5). When you merge `origin/main`, keep every line from both sides, then build:
  a dropped `import` or dependency fails to compile, and a dropped registration silently removes a
  plugin. Run the three commands again after the last merge.
- `Packaging/Info.plist.template` or `Packaging/NotchRig.entitlements` only if the plugin needs a
  usage description or entitlement that is not there yet (check first), and say so in the PR.
- Do NOT edit README.md, BACKLOG.md, ARCHITECTURE.md, docs/ORCHESTRATION_PLAN.md,
  `Tests/NotchCoreTests/Screenshots/` or `docs/screenshots/`. The orchestrator updates them once,
  when the wave closes, and takes the screenshots. Do NOT add a screenshot test or PNGs of your own.
  Put what the docs should say, and how the demo should construct your plugin (the internal
  initializer with fakes), at the end of the PR description under "For the orchestrator".

RULES OF THE CODEBASE
- Own SPM module that depends only on `NotchPluginSDK` (plus `PluginKeychain` for secrets,
  `PluginMediaCore` for media, `DevHubCore` for Dev Hub). It never imports `NotchCore` or another
  plugin. `isEnabledByDefault = true`; the manifest declares every permission it may ever ask for.
- Decisions are plain Swift that compiles on Linux. Anything that imports AppKit, SwiftUI or a
  platform framework (SwiftData, EventKit, CoreLocation, IOKit, ...) lives under `macOS/` inside
  `#if os(macOS)`, behind a protocol the tests replace with a fake. A fake clock replaces every
  sleep and date.
- Swift 6 strict concurrency, `ExistentialAny`, warnings are errors, no `@unchecked Sendable`, no
  `#available` fallbacks, no private API, no private frameworks.
- `start()` prompts for nothing and does no work that the user did not ask for. A permission is
  requested through `context.requestAccess` after the user pressed a button. A disabled plugin is not
  even instantiated: no task, observer, request or prompt.
- Zero idle polling. Use events and one sleeping task; an armed timer is the exception only when
  the feature needs it, and it is documented.
- `stop()` is synchronous and releases every observer, watcher, task, timer, command and Live
  Activity; nothing arrives afterwards (guard late callbacks with a generation or `isStopped`).
- The compact notch shows at most `visibleActivityLimit` activities (1 to 3, two by default) and the
  strip of the expanded notch shows all of them but clips beyond about 4 to 5. Publish one only while there is something to
  look at, and let it end by itself.
- A plugin that takes dropped files adopts `FileDropReceiver` and declares a `FileDropOffer` as narrow
  as its real input (the extensions it can read, the most files it takes). The core offers it a drop
  only if it takes every file, and lets the user pick when several plugins qualify. `.anything` is
  for a shelf, not for a converter or an uploader. Any plugin that uploads, serves, or sends files
  off the Mac MUST set `requiresChooser: true` so that even an open-tab or sole-match drop requires
  an explicit chooser-tile drop. Say in the PR which tiles a PNG and a PDF produce.
- Privacy: no telemetry, nothing leaves the Mac unless the feature is the network call and the user
  configured it. Secrets only in the Keychain. Never log secrets or personal data. A plugin that sends
  the user's files out of the Mac or serves them (an uploader, a local server) is
  `isEnabledByDefault = false`, or at least does nothing until the user has configured it. Say in the
  PR exactly what leaves, when, and to which host: the README table *What leaves your Mac* is
  written from it.
- A usage description or entitlement that another plugin already declared now has to name you too
  (for example `NSAudioCaptureUsageDescription` mentions only the waveform, although two more plugins
  use it). It is one of the files you may touch: fix it in your PR, not in the orchestrator's.
- Adding a `Sources/Plugin<Name>/` folder: SwiftPM caches the manifest by its content, so the new
  target stays invisible (`unable to resolve module dependency`, or undefined `Plugin<Name>`
  symbols). Run `rm -rf ~/Library/Caches/org.swift.swiftpm/manifests` once, then build again.
- Test helper types share one namespace (the single `NotchCoreTests` target). Give yours a prefix
  of the plugin (`WeatherOpenedURLs`, not `OpenedURLs`). `#require` cannot be nested.
- `DispatchSource` handlers created inside a `@MainActor` initializer trap on their background
  queue. Build them in a `nonisolated static` function.
- A child process (a converter, a shortcut, a shell, a speech model) is started with `posix_spawn` in
  its own process group, never through a shell, and reaped in this order: `waitid(P_PID, ..., WEXITED |
  WNOWAIT)`, then the signal to the group under the lock, then `waitpid`. Three first reviews of
  Waves 4 and 5 found a defect in this code (PID reuse, a pipe drain, a surviving grandchild), so reuse
  the shared `Sources/ProcessSpawn/ProcessGroupSpawn.swift` module (PR `#145`) instead of writing a new one.
- For OAuth PKCE, FIPS 180-4 SHA-256, and URL-safe encoding, reuse
  `Sources/OAuthLoopback/OAuthPKCE.swift` (`OAuthPKCE`, `OAuthSHA256`, `OAuthEncoding`; PR `#142`)
  instead of re-implementing cryptographic helpers per plugin.
- The expanded notch content area is fixed (`608 × 192 pt` on the built-in 16" notch display) and does
  not scroll your view automatically. Keep headers/action rows pinned at top and footers pinned at
  bottom, wrap scrollable content in `ScrollView(.vertical)`, constrain long text/URL rows with
  `minWidth: 0`, and check fit with `Tests/NotchCoreTests/NotchLayoutBoundsTests.swift`.
- `Network.framework` (`NWConnection.send`): on macOS 27, sending headers or intermediate chunks with
  `.defaultMessage, isComplete: false` before a `.finalMessage, isComplete: true` send silently
  stalls the send queue after headers. Pass `isComplete: true` per send, using `.finalMessage` only
  on the final chunk.
- Swift `6.4.4` `@preconcurrency` actor-isolation diagnostics (`#ActorIsolatedCall`) print as
  warnings without failing `-warnings-as-errors`; inspect build stderr on both debug and release
  builds and fix any pure helpers by marking them `nonisolated`.
- Shared code between two plugins: when a second plugin needs what the first one already has (the
  `127.0.0.1` OAuth redirect listener of Spotify, needed by Cloud Upload), move it *verbatim* into a
  library target that is not named `Plugin*` (`Sources/OAuthLoopback`), keep the first plugin's tests
  unchanged as the proof of the move, and have the *second* PR do it. A library like this must not
  import `NotchCore` or a plugin. Do the same when wiring that lives in the app target needs tests
  (`Sources/VoiceCaptureWiring`).
- A contract between plugins held in strings (command keys) belongs to the target plugin as public
  constants. Add a test that starts the real target plugin on a real `NotchRig` and asks for the key
  (`VoiceCommandRoutesTests`), and check it by mutation.
- OAuth, loopback listeners and anything that builds a command line from untrusted text needed three
  to seven review rounds in the P2 batch (custom agent templates: three; Slack: seven; insertion into
  the active app: four). Plan for them: give the reviewer the diff and the rules, not your conclusions,
  and put the invariants (host pinning, one accepted request, no token in any error text, the `--`
  rule) in tests that fail by mutation.
- The screenshot demo reuses your test fakes, so keep them `internal` (not `private`), named with
  your plugin's prefix, and free of real I/O. Tell the orchestrator in "For the orchestrator" which
  state looks best and fits the expanded notch.
- `NotchPluginSDK 1.1.0` ranking gotcha: in `LiveActivityCoordinator`, `isRelevant` (key 2) outranks
  `priority.rawValue` (key 3), so ambient compact activities (like `.audioVisualizer`) must publish
  with `priority: .ambient` and `relevantContexts: []` or they outrank `.standard`/`.timeSensitive`
  activities from other apps when their context is frontmost.
- Deterministic timing tests (PR #128): wait on `TestClock.wait` / `waitForSleepers` instead of
  yield/settle sleeps, and use `ChildProcessEvents` (`kqueue` + renamed PID file, not a FIFO or
  `kill(pid, 0)` polling) for real child-process tests.
- Four agents building and testing on one Mac overload it (load average above 60) and produce timing
  failures in suites nobody touched. Run at most two heavy threads at a time, never two gates in one
  worktree, rerun a failing test alone first, and never add a test that waits on real time.
- Merging a batch in sequence conflicts only in `Sources/NotchRigApp/BuiltInPlugins.swift` and
  `Package.swift` (`pluginDependencies`, the test target's dependency list), always additively: keep
  both sides and build.
- Tests: state logic, lifecycle (start/stop leaves nothing behind), disabled behavior, permission
  denied, edge cases and failure paths, all with fakes and manual clocks (no real hardware, network,
  Keychain or sleep). New tests go in `Tests/NotchCoreTests/<Name>/` and must not be flaky: run
  the whole suite at least three times.
- Multi-module issue: write the contracts and module scaffolding first, give each module to one
  subagent in its own worktree, then integrate and verify in your own thread.

PLAN, THEN CODE
1. Write a short plan (modules, protocols, lifecycle, permissions, test list, risks).
2. Have a fresh agent critique the plan before you code, given only the issue and the plan.
   Fix what it finds.

VERIFY LOCALLY (GitHub Actions do not start because of an account billing block, so there is no CI)
- `swift format lint --strict --recursive Sources Tests Package.swift`
- `swift build -Xswiftc -warnings-as-errors`
- `swift test -Xswiftc -warnings-as-errors`
- Merge `origin/main` into your branch and run the three commands again before opening the PR.
- Have a fresh agent, given only the issue and the code, review it for correctness, lifecycle and
  security. Fix its findings and ask again until it says `VERDICT: PASS`. Put the verdict in the PR.

PULL REQUEST (title and body in English)
- `Closes #<N>`; what it does; design decisions; permissions and Info.plist keys; the exact
  verification output above; the review verdicts.
- "What could NOT be verified": say plainly what ran only against fakes (real hardware, accounts,
  browsers, prompts).
- "For the orchestrator": README/BACKLOG/ARCHITECTURE notes and how to build the plugin for the demo.
- End the body with `**Author:** @p4cino` and the line
  `🤖 Generated with [Claude Code](https://claude.com/claude-code)`. Commits end with the
  Co-Authored-By line of your tool.
- Do not merge it yourself and do not wait for CI.
```
