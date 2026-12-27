# Technical Spike: Music Visualizer in the Compact Notch (`#70`, `PLG-MEDIA-09`)

- **Issue:** `#70` — `[PLG-MEDIA-09] Spike: music visualizer in the compact notch`
- **Date:** 2026-12-27
- **Status:** Complete — **Verdict: Scoped GO** (Option 2, mandatory `CALayer` renderer; zero production code in this PR)
- **Measured Environment:**
  - Hardware: `Mac17,8` (Apple M5 Pro, 20-core GPU), Built-in Liquid Retina XDR Display (`3456×2234` physical pixels, `1728×1117 pt` logical)
  - OS: `macOS 27.3.1` (`BuildVersion 26C91`), `arm64`
  - Toolchain: `Xcode 27.3` (`Build version 27C47`), `Apple Swift 6.4.4` (`swiftlang-6.4.4.3.6`)
  - SDK: `MacOSX.sdk 27.3` (`26C57`)
  - Project SDK version: `NotchPluginSDK 1.0.0` (`Sources/NotchPluginSDK/NotchPluginSDKVersion.swift:18`)
  - Live `NSScreen.main?.displayMetrics` used by the benchmark host:
    `id: 1`, `frame: (0.0, 0.0, 1728.0, 1117.0)`, `safeAreaTop: 32.0`, `auxiliaryLeftWidth: 771.5`, `auxiliaryRightWidth: 771.5`, `menuBarHeight: 33.0`, `isBuiltIn: true`, `obscuredWidth: 185.0`, `obscuredHeight: 32.0`, `compact=(675.5, 1085.0, 377.0, 32.0)`, `expanded=(544.0, 829.0, 640.0, 288.0)`

---

## 1. Executive Summary & Verdict

### Verdict: **SCOPED GO — Option 2 (`CALayer` renderer mandated; SwiftUI `TimelineView` / `Canvas` / `HStack` rejected)**

A compact 5-bar music visualizer is **feasible well inside Notch Hub's CPU budget**, but **only** if `NotchCore` renders the bars directly with **Core Animation (`CALayer`)** rather than SwiftUI's `TimelineView` / `Canvas` / `HStack`.

Two Release-mode benchmark passes inside the real `NotchWindowController` / `NotchPanel` / `NotchHostView` on `Mac17,8` (`macOS 27.3.1`) established:

1. **Rejected — SwiftUI `TimelineView`-driven renderers (`3.972%–9.517%` of 1 core):**
   - `TimelineView(.animation(minimumInterval:))` with `Canvas` (with or without `.drawingGroup()`) burned `5.335%–9.517%` — indistinguishable from or worse than the per-frame `publish()` anti-pattern (`S1`, `5.737%`).
   - `TimelineView(.animation)` with an `HStack` of 5 `Capsule`s burned `4.632%`.
   - Switching to `TimelineView(.periodic(from: .now, by: 0.05))` (`S10`, `3.972%`) removed `~1.45%` of `.animation` display-link overhead but still left `~3.45%` of `TimelineView` + `Canvas` redraw overhead inside `NSHostingView`.
2. **Mandated — Core Animation `CALayer` renderer (`0.007%` decorative; `0.523%–0.901%` live at 20 Hz):**
   - **Live real levels (`20 Hz`):** `DispatchSourceTimer` updating 5 `CALayer` bar transforms inside `CATransaction.setDisableActions(true)` read from a lock-free `InlineArray<8, Atomic<UInt32>>` sink measured **`0.523%`** (`S8b`, **10.4× lower** than `S2` `Canvas` at 20 Hz and **11.0× lower** than `S1`).
   - **End-to-end 48 kHz audio pipeline + live `CALayer` (`20 Hz`):** Simulated Process Tap IO (`512` mono `Float` frames / `10.667 ms`) → `SampleRing` → `SampleRingReader` + 5-bar `LevelMeter` → atomic sink → `CALayer` measured **`0.901%`** (`S9a`, **6.3× lower** than `S6` `Canvas`, `dropped=0`) and **`0.728%`** at 30 Hz (`S9b`, **9.1× lower** than `S6`, `dropped=0`).
   - **Decorative mode (`CABasicAnimation`):** Render-server-driven repeating `transform.scale.y` animation measured **`0.007%`** (`S5`, indistinguishable from Pass 1 static baseline `S0a` `0.011%`).
3. **Preserves all repository invariants:**
   - **Option 2** (core-owned `LiveActivity.Content.audioVisualizer(AudioVisualizerSpec)` + lock-free `AudioLevelSink`) keeps `LiveActivity: Hashable, Sendable`, preserves Linux compilation, avoids UI/SwiftUI leaks into `NotchPluginSDK`, keeps host ownership of visibility/eviction, and leaves the **"no per-frame publishing" rule (`ARCHITECTURE.md` §3) 100% intact**.
   - **Zero production code** is included in this PR. Implementation belongs in a follow-up PR bumping `NotchPluginSDK` from `1.0.0` to `1.1.0`.

### Recommended Defaults & CPU Budget Targets (Implementation PR)

- **Default state on upgrade/install:** Both live real-level compact visualizer and decorative animation **default OFF**.
- **Recommended live FPS cap:** **20 Hz** (well-matched to `LevelMeter`'s `30 ms` attack / `200 ms` release envelope).
- **Target CPU budget (`getrusage`, `% of 1 CPU core` on Apple Silicon Release build):**
  - Live 20 Hz `CALayer` end-to-end (app process, excluding `coreaudiod` HAL overhead): **`≤ 1.5%`** (measured `0.901%`).
  - Decorative `CABasicAnimation`: **`≤ 0.05%`** (measured `0.007%`).
  - Hidden / evicted / collapsed-icon / expanded (zero visualizer frames): **`≤ 0.2%`**, verified on a quiet desktop (see Pass-2 noise caveat in Section 4.4).

---

## 2. Architecture Options: Option 1 vs Option 2

Issue `#70` framed two candidate approaches:

| Criterion | Option 1: SDK-owned animated view carried inside `LiveActivity` | Option 2: Core-owned `.audioVisualizer` content + lock-free pull channel (**Recommended**) |
| --- | --- | --- |
| `LiveActivity: Hashable, Sendable` (`LiveActivity.swift:33`) | **Broken or awkward:** embedding a SwiftUI view/type-erased view closure or reference object breaks value equality and `Hashable`; workarounds require proxy IDs anyway. | **Preserved verbatim:** `AudioVisualizerSpec` is a small `Hashable, Sendable` value describing source (`.live(channelKey:)` or `.decorative`) and bar count (`3...8`). |
| Linux pure-Swift compilation | **At risk:** requires `#if os(macOS)` around SwiftUI view payload types inside `NotchPluginSDK` models used by Linux unit tests. | **Preserved cleanly:** `NotchPluginSDK` exports only `Synchronization`-backed `AudioLevelSink` and plain value types; `CALayer` lives strictly under `Sources/NotchCore/macOS/`. |
| Host renderer mandate (`CALayer` vs SwiftUI) | **Hard to enforce:** plugins naturally reach for `TimelineView` / `Canvas`, risking the measured `3.97%–9.52%` CPU regression. | **Enforced centrally:** `NotchCore` owns the single `CALayer` host renderer for every visualizer activity. |
| Visibility, eviction, Focus & sleep lifecycle | **Plugin must guess** whether it holds a visible wing slot, is collapsed to an icon, is evicted, or is hidden by Focus. | **Host-owned:** `NotchCore` drives `onVisibilityChanged(Bool)` from the exact compact rendering state (plus synchronous `false` in `PluginRegistry.release(_:)` / `PluginContext.invalidate()`). |
| Per-frame publishing rule | Avoids per-frame `publish()` if backed by a side channel. | **Strictly zero per-frame `publish()` calls:** the plugin publishes the activity descriptor once (like `.countdown` / `.elapsed`) and writes floats into `AudioLevelSink`. |
| External `.notchplugin` compatibility | Complex cross-process view serialization (infeasible over NDJSON). | Clean: `.live` channels are in-process only; `NotchPluginSDK 1.0.0` external plugins remain compatible (`required.minor <= current.minor`). |

**Conclusion:** **Option 2** strictly dominates Option 1 across correctness, concurrency, cross-platform builds, CPU enforcement, and lifecycle safety.

---

## 3. Source of Levels Analysis

Two opt-in level sources are supported by `AudioVisualizerSpec.Source`, with clear user consent and honest labeling:

| Source | Permission | Default | Real audio levels? | CPU (app process) | Caveats & Honesty Rules |
| --- | --- | --- | --- | ---: | --- |
| **Primary: `PluginAudioWaveform` Process Tap (`.live(channelKey:)`)** | `.audioCapture` (*System Audio Recording*, already requested only on *Connect*) | **Off** (separate toggle, even when *Connect* is already enabled) | **Yes** | `0.901%` measured w/ simulated 48 kHz ring (`coreaudiod` HAL unmeasured) | **Battery note:** Keeping the Process Tap running while playback continues with the notch collapsed keeps the `coreaudiod` aggregate IO active for the whole track. Settings must state this explicitly. Retains the **duplex headset refusal rule** (`ARCHITECTURE.md` §17 — no aggregate clock sub-device with input streams, preventing AirPods/USB headset mic activation). **Zero fake fallback:** silence or missing grant shows flat/zero bars (never synthesized motion). |
| **Secondary: Decorative pulse (`.decorative`)** | None | **Off** (separate toggle) | **No** | `0.007%` (`CABasicAnimation` on render server) | Driven solely by active playback state (`isPlaying == true`). Must be explicitly labeled in Settings as **"Decorative visualizer (not real audio levels)"** and expose an honest Accessibility label (`"Playing, decorative animation"`). |

---

## 4. Empirical Release-Mode Benchmark Results

All measurements ran inside the real `NotchWindowController` / `NotchPanel` / `NotchHostView` using an ephemeral `InMemoryStore`, physical-notch `NSScreen.main?.displayMetrics`, zero fullscreen backdrop, zero TCC prompts, and zero `@unchecked Sendable`.

- **Build command note:** On `Xcode 27.3` / `Swift 6.4.4`, `swift build -c release --build-tests` uses the default `swiftbuild` engine without `-enable-testing` on dependent modules, causing `@testable import` resolution errors in `NotchCoreTests`. Compiling and running with `swift test -c release --enable-testable-imports --filter CompactVisualizerSpikeBenchmark` succeeded with zero warnings under `-warnings-as-errors` and `ExistentialAny`.
- **Methodology:** `getrusage(RUSAGE_SELF, &ru)` measuring `(Δuser + Δsys) / Δwall × 100` (`% of 1 CPU core`), 1.0 s warmup + 5.0 s steady window, **2 passes per scenario**. `ps -p $(pgrep -x WindowServer) -o %cpu=` and `sysctl -n vm.loadavg` were sampled outside the 5.0 s window as context.
- **Rendered geometry:** 5 bars (`2.5 pt` wide, `2 pt` gap, `3...14 pt` height = `20.5×14 pt`) in the right wing beside a primary media activity in the left wing (`compact=(675.5, 1085.0, 377.0, 32.0)`).

### 4.1 Pass 1 — SwiftUI Renderers vs Anti-Pattern vs Decorative `CALayer` vs Idle

Raw output saved in scratch log `spike70_bench.txt` (`SYSTEM_BEFORE loadavg={ 6.94 9.86 8.54 }`, `WINDOWSERVER_BEFORE cpu=15.7%`, `SYSTEM_AFTER loadavg={ 2.49 6.49 7.40 }`, `WINDOWSERVER_AFTER cpu=30.6%`, `TOTAL_SAMPLES=32`, passed in `207.051 s`).

| Scenario | Pass 1 Total | Pass 2 Total | Mean Total | Mean User | Mean Sys | Mean FPS | `ws_cpu` | Loadavg (1m 5m 15m) | Notes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| `S0a_static_text` | `0.016%` | `0.006%` | **`0.011%`** | `0.006%` | `0.004%` | `0.00` | `10.7%` | `5.84 9.47 8.42` | `visible=1`, `wall=5.026/5.011s` |
| `S0b_countdown` | `0.184%` | `0.136%` | **`0.160%`** | `0.152%` | `0.008%` | `0.00` | `22.6%` | `6.35 9.47 8.43` | `visible=1`, `wall=5.051/5.001s` |
| `S1_antipattern_publish_30Hz` | `5.173%` | `6.300%` | **`5.737%`** | `5.332%` | `0.405%` | `0.00` | `12.5%` | `6.77 9.42 8.44` | `publishes=171/172`, `wall=5.001/5.000s` |
| `S2_canvas_no_dg_15Hz` | `5.108%` | `5.562%` | **`5.335%`** | `4.298%` | `1.037%` | `15.18` | `18.8%` | `5.95 9.16 8.35` | `frames=76/76`, `visible=2` |
| `S2_canvas_no_dg_20Hz` | `4.868%` | `5.981%` | **`5.424%`** | `4.256%` | `1.168%` | `20.04` | `19.1%` | `5.50 8.91 8.28` | `frames=101/100`, `visible=2` |
| `S2_canvas_no_dg_30Hz` | `6.713%` | `5.294%` | **`6.003%`** | `4.604%` | `1.400%` | `30.12` | `18.8%` | `4.79 8.58 8.17` | `frames=151/151`, `visible=2` |
| `S2_canvas_no_dg_60Hz` | `9.677%` | `9.357%` | **`9.517%`** | `7.148%` | `2.369%` | `60.00` | `19.3%` | `4.36 8.37 8.10` | `frames=300/300`, `visible=2` |
| `S3_canvas_dg_20Hz` | `5.112%` | `5.722%` | **`5.417%`** | `4.286%` | `1.131%` | `20.07` | `21.9%` | `4.73 8.26 8.07` | `frames=101/100`, `.drawingGroup()` |
| `S3_canvas_dg_30Hz` | `6.146%` | `6.440%` | **`6.293%`** | `4.811%` | `1.483%` | `30.05` | `16.5%` | `4.31 8.06 8.00` | `frames=151/150`, `.drawingGroup()` |
| `S4_hstack_capsules_20Hz` | `5.212%` | `4.052%` | **`4.632%`** | `4.137%` | `0.495%` | `20.00` | `37.7%` | `3.72 7.74 7.89` | `frames=101/100`, `visible=2` |
| **`S5_calayer_decorative`** | `0.008%` | `0.006%` | **`0.007%`** | `0.003%` | `0.004%` | `0.00` | `40.9%` | `3.61 7.59 7.83` | `render_server_driven=true` |
| `S6_pipeline_canvas_20Hz` | `5.239%` | `6.201%` | **`5.720%`** | `4.416%` | `1.304%` | `19.90` | `17.4%` | `3.35 7.33 7.73` | `frames=99/100`, `written=288256`, `io_cb=563`, `cons_ticks=121`, `dropped=0` |
| `S6_pipeline_canvas_30Hz` | `7.014%` | `6.227%` | **`6.621%`** | `4.967%` | `1.654%` | `30.18` | `16.7%` | `3.21 7.10 7.64` | `frames=151/151`, `written=288768`, `io_cb=564`, `cons_ticks=181`, `dropped=0` |
| `S7a_idle_evicted` | `0.015%` | `0.014%` | **`0.015%`** | `0.007%` | `0.007%` | `0.00` | `12.3%` | `3.02 6.93 7.58` | `visible=2`, `viz_visible=false` |
| `S7b_idle_expanded` | `0.036%` | `0.021%` | **`0.028%`** | `0.017%` | `0.012%` | `0.00` | `17.4%` | `2.49 6.62 7.46` | `frames=0`, `mode=compact` caveat (§4.4) |
| `S7c_idle_collapsed_icon` | `0.012%` | `0.014%` | **`0.013%`** | `0.006%` | `0.008%` | `0.00` | `19.1%` | `2.49 6.49 7.40` | `visible=3`, `collapsed_icon_only=true` |

Individual pass breakdowns for Pass 1 (`user` / `sys` / `wall` / `frames`):
- `S0a_static_text`: p1 `wall=5.026s user=0.009% sys=0.007%`; p2 `wall=5.011s user=0.004% sys=0.001%`
- `S0b_countdown`: p1 `wall=5.051s user=0.174% sys=0.010%`; p2 `wall=5.001s user=0.131% sys=0.006%`
- `S1_antipattern_publish_30Hz`: p1 `wall=5.001s user=4.798% sys=0.375% publishes=171`; p2 `wall=5.000s user=5.866% sys=0.435% publishes=172`
- `S2_canvas_no_dg_15Hz`: p1 `wall=5.003s user=4.136% sys=0.972% frames=76 fps=15.19`; p2 `wall=5.013s user=4.460% sys=1.102% frames=76 fps=15.16`
- `S2_canvas_no_dg_20Hz`: p1 `wall=5.004s user=3.797% sys=1.071% frames=101 fps=20.18`; p2 `wall=5.026s user=4.716% sys=1.265% frames=100 fps=19.90`
- `S2_canvas_no_dg_30Hz`: p1 `wall=5.008s user=5.226% sys=1.487% frames=151 fps=30.15`; p2 `wall=5.017s user=3.981% sys=1.312% frames=151 fps=30.10`
- `S2_canvas_no_dg_60Hz`: p1 `wall=5.000s user=7.275% sys=2.402% frames=300 fps=60.00`; p2 `wall=5.000s user=7.021% sys=2.336% frames=300 fps=60.00`
- `S3_canvas_dg_20Hz`: p1 `wall=5.003s user=4.028% sys=1.084% frames=101 fps=20.19`; p2 `wall=5.014s user=4.544% sys=1.178% frames=100 fps=19.94`
- `S3_canvas_dg_30Hz`: p1 `wall=5.015s user=4.681% sys=1.466% frames=151 fps=30.11`; p2 `wall=5.001s user=4.941% sys=1.500% frames=150 fps=29.99`
- `S4_hstack_capsules_20Hz`: p1 `wall=5.049s user=4.670% sys=0.542% frames=101 fps=20.01`; p2 `wall=5.000s user=3.603% sys=0.449% frames=100 fps=20.00`
- `S5_calayer_decorative`: p1 `wall=5.044s user=0.003% sys=0.005%`; p2 `wall=5.195s user=0.003% sys=0.003%`
- `S6_pipeline_canvas_20Hz`: p1 `wall=5.001s user=4.033% sys=1.205% frames=99 fps=19.80 written=288256 io_cb=563 cons_ticks=121 dropped=0`; p2 `wall=5.001s user=4.798% sys=1.402% frames=100 fps=20.00 written=288256 io_cb=563 cons_ticks=121 dropped=0`
- `S6_pipeline_canvas_30Hz`: p1 `wall=5.004s user=5.301% sys=1.712% frames=151 fps=30.17 written=288768 io_cb=564 cons_ticks=181 dropped=0`; p2 `wall=5.004s user=4.632% sys=1.595% frames=151 fps=30.18 written=288768 io_cb=564 cons_ticks=181 dropped=0`
- `S7a_idle_evicted`: p1 `wall=5.058s user=0.008% sys=0.006%`; p2 `wall=5.057s user=0.006% sys=0.008%`
- `S7b_idle_expanded`: p1 `wall=5.001s user=0.022% sys=0.014%`; p2 `wall=5.004s user=0.012% sys=0.009%`
- `S7c_idle_collapsed_icon`: p1 `wall=5.001s user=0.004% sys=0.008%`; p2 `wall=5.009s user=0.007% sys=0.007%`

### 4.2 Pass 2 — Direct `CALayer` Live Updates, `.periodic` Isolation & Fixed `S7b`

Raw output saved in scratch log `spike70_bench_pass2.txt` (`PASS2_SYSTEM_BEFORE loadavg={ 5.52 5.51 6.53 }`, `PASS2_WINDOWSERVER_BEFORE cpu=43.3%`, `PASS2_SYSTEM_AFTER loadavg={ 4.90 5.20 6.28 }`, `PASS2_WINDOWSERVER_AFTER cpu=26.2%`, `PASS2_TOTAL_SAMPLES=16`, passed in `104.551 s`).

| Scenario | Pass 1 Total | Pass 2 Total | Mean Total | Mean User | Mean Sys | Mean FPS | `ws_before→after` | Loadavg (1m 5m 15m) | Notes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- | --- |
| `S0a_pass2_static_text` | `0.129%` | `0.581%` | **`0.355%`** | `0.249%` | `0.105%` | `0.00` | `42.4%→47.5%` | `4.89 5.37 6.47` | `visible=1`, noise caveat (§4.4) |
| `S8a_calayer_live_15Hz` | `0.286%` | `1.147%` | **`0.717%`** | `0.475%` | `0.242%` | `15.07` | `48.7%→46.5%` | `4.37 5.23 6.40` | `frames=75/76`, `visible=2` |
| **`S8b_calayer_live_20Hz`** | `0.415%` | `0.632%` | **`0.523%`** | `0.334%` | `0.189%` | `20.01` | `51.7%→49.1%` | `4.31 5.19 6.37` | `frames=100/101`, `visible=2` |
| `S8c_calayer_live_30Hz` | `0.872%` | `1.776%` | **`1.324%`** | `0.883%` | `0.442%` | `30.06` | `50.4%→42.8%` | `4.67 5.22 6.36` | `frames=150/151`, `visible=2` |
| **`S9a_pipeline_calayer_20Hz`** | `0.897%` | `0.904%` | **`0.901%`** | `0.522%` | `0.379%` | `20.09` | `48.9%→27.5%` | `4.26 5.11 6.31` | `frames=101/100`, `written=288256/288768`, `io_cb=563/564`, `cons_ticks=121`, `dropped=0` |
| **`S9b_pipeline_calayer_30Hz`** | `0.702%` | `0.754%` | **`0.728%`** | `0.398%` | `0.329%` | `30.08` | `36.8%→44.1%` | `5.02 5.24 6.33` | `frames=150/151`, `written=288768/288256`, `io_cb=564/563`, `cons_ticks=181`, `dropped=0` |
| `S10_periodic_canvas_20Hz` | `4.097%` | `3.848%` | **`3.972%`** | `2.987%` | `0.986%` | `20.05` | `42.1%→23.5%` | `5.25 5.27 6.32` | `frames=101/100`, `.periodic` |
| `S7b_fixed_idle_expanded` | `0.820%` | `1.686%` | **`1.253%`** | `0.864%` | `0.389%` | `0.00` | `32.5%→16.3%` | `4.90 5.20 6.28` | `mode=expanded` verified, `frames=0` (§4.4) |

Individual pass breakdowns for Pass 2 (`user` / `sys` / `wall` / `frames`):
- `S0a_pass2_static_text`: p1 `wall=5.100s user=0.089% sys=0.040%`; p2 `wall=5.089s user=0.410% sys=0.171%`
- `S8a_calayer_live_15Hz`: p1 `wall=5.000s user=0.168% sys=0.119% frames=75 fps=15.00`; p2 `wall=5.017s user=0.781% sys=0.366% frames=76 fps=15.15`
- `S8b_calayer_live_20Hz`: p1 `wall=5.007s user=0.261% sys=0.153% frames=100 fps=19.97`; p2 `wall=5.040s user=0.407% sys=0.225% frames=101 fps=20.04`
- `S8c_calayer_live_30Hz`: p1 `wall=5.000s user=0.587% sys=0.285% frames=150 fps=30.00`; p2 `wall=5.013s user=1.178% sys=0.599% frames=151 fps=30.12`
- `S9a_pipeline_calayer_20Hz`: p1 `wall=5.001s user=0.515% sys=0.382% frames=101 fps=20.20 written=288256 io_cb=563 cons_ticks=121 dropped=0`; p2 `wall=5.006s user=0.529% sys=0.375% frames=100 fps=19.98 written=288768 io_cb=564 cons_ticks=121 dropped=0`
- `S9b_pipeline_calayer_30Hz`: p1 `wall=5.005s user=0.380% sys=0.322% frames=150 fps=29.97 written=288768 io_cb=564 cons_ticks=181 dropped=0`; p2 `wall=5.001s user=0.417% sys=0.337% frames=151 fps=30.19 written=288256 io_cb=563 cons_ticks=181 dropped=0`
- `S10_periodic_canvas_20Hz`: p1 `wall=5.005s user=3.109% sys=0.988% frames=101 fps=20.18`; p2 `wall=5.023s user=2.864% sys=0.984% frames=100 fps=19.91`
- `S7b_fixed_idle_expanded`: p1 `wall=5.082s user=0.560% sys=0.259% frames=0`; p2 `wall=5.042s user=1.168% sys=0.519% frames=0`

### 4.3 Overhead Decomposition

1. **SwiftUI `TimelineView(.animation)` vs `.periodic` vs `CALayer` at 20 Hz:**
   - `S2_canvas_no_dg_20Hz` (`5.424%`) − `S10_periodic_canvas_20Hz` (`3.972%`) = **`~1.45%`** attributable to `.animation(minimumInterval:)`'s display-link clock.
   - `S10_periodic_canvas_20Hz` (`3.972%`) − `S8b_calayer_live_20Hz` (`0.523%`) = **`~3.45%`** attributable to SwiftUI `TimelineView` + `Canvas` redrawing inside `NSHostingView`.
2. **`.drawingGroup()` yielded zero benefit:**
   - At 20 Hz: `S3` (`5.417%`) vs `S2` (`5.424%`) — delta `-0.007%`.
   - At 30 Hz: `S3` (`6.293%`) vs `S2` (`6.003%`) — delta `+0.290%`.
3. **Simulated 48 kHz audio pipeline (`SampleRing` → `SampleRingReader` → `LevelMeter`) is cheap:**
   - Pass 1 `S6 − S2` at 20 Hz: `5.720% − 5.424%` = **`+0.296%`** (`dropped=0`).
   - Pass 1 `S6 − S2` at 30 Hz: `6.621% − 6.003%` = **`+0.618%`** (`dropped=0`).
   - Over 94% of `S6_pipeline_canvas_20Hz`'s `5.720%` CPU was SwiftUI rendering, not audio processing.
4. **Direct `CALayer` wins decisively across every comparison:**
   - `S8b_calayer_live_20Hz` (`0.523%`) is **10.4× lower** than `S2_canvas_no_dg_20Hz` (`5.424%`) and **11.0× lower** than `S1` (`5.737%`).
   - `S9a_pipeline_calayer_20Hz` (`0.901%`) is **6.3× lower** than `S6_pipeline_canvas_20Hz` (`5.720%`).
   - `S9b_pipeline_calayer_30Hz` (`0.728%`) is **9.1× lower** than `S6_pipeline_canvas_30Hz` (`6.621%`).
   - `S5_calayer_decorative` (`0.007%`) runs entirely on the Core Animation render server with zero main-thread timer after setup.

### 4.4 Measurement Caveats (Pass 1 & Pass 2)

- **Pass 1 `S7b_idle_expanded` auto-collapse:** Teardown printed `mode=compact` because `HoverController` auto-collapsed during the 1.0 s warmup while the physical cursor sat outside the notch retention zone (`paused: true` kept `frames=0`, `0.028%`).
- **Pass 2 desktop-activity noise (`S7b_fixed_idle_expanded` = `1.253%`):** In Pass 2, `triggerMode = .clickOnly` plus a benchmark-only pin kept `#expect(hub.host.mode == .expanded)` passing both before and after both passes with `frames=0`. However, `S7b_fixed_idle_expanded` measured `0.820%` (p1) / `1.686%` (p2) = **`1.253%`**, alongside identical spikes in unrelated zero-frame / low-frame passes:
  - `S0a_pass2_static_text`: p1 `0.129%` → p2 `0.581%` (mean `0.355%`, vs quiet Pass 1 `S0a` `0.011%`), p2 `user:sys = 2.40:1`.
  - `S8a_calayer_live_15Hz`: p1 `0.286%` → p2 `1.147%`, p2 `user:sys = 2.13:1`.
  - `S8c_calayer_live_30Hz`: p1 `0.872%` → p2 `1.776%`, p2 `user:sys = 1.97:1`.
  - `S7b_fixed_idle_expanded`: p1 `0.820%` (p1 `user:sys = 2.16:1`) → p2 `1.686%` (p2 `user:sys = 2.25:1`).
  - Meanwhile, **`WindowServer` sat at `42%–52%`** through `S0a–S8c` (vs `10.7%–22.6%` during Pass 1), and the quietest `S9a`/`S9b` runs (`0.897%`/`0.904%`, `0.702%`/`0.754%`) measured *lower* than `S8c` (`1.324%`) despite running the extra 48 kHz `SampleRing` pipeline.
  - This `~2.0–2.4:1` `user:sys` signature matches live desktop/cursor activity firing `NotchWindowController`'s `NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved)` (plus potential `Liquid Glass` compositor overhead in `.expanded` mode). It is **not** caused by visualizer frames (`frames=0` in both `S0a` and `S7b_fixed`). Re-measuring `S7b` on a quiet desktop with both `.liquidGlass` and `.classicBlack` and a global monitor event counter is required in the implementation PR's test plan (Section 8).

---

## 5. Geometry, Ranking & Visibility Lifecycle

### 5.1 Compact Geometry (Verified on `origin/main`)

- **`Sources/NotchCore/Geometry/NotchGeometry.swift:18`:** `wingWidth: CGFloat = 96` on each side of the camera housing (`185 pt` obscured width on `Mac17,8`).
- **`Sources/NotchCore/Geometry/NotchGeometry.swift:22`:** `activePillWidth: CGFloat = 280` on non-notch displays.
- **`Sources/NotchCore/macOS/NotchHostView.swift:81-108` (`CompactNotchView`):** `.padding(.horizontal, 10)` leaves **`86×32 pt`** per wing in notch mode.
- **Visualizer bar footprint:** 5 bars × `2.5 pt` wide + 4 gaps × `2 pt` = **`20.5×14 pt`** (heights `3...14 pt`), leaving generous horizontal breathing room inside the `86×32 pt` wing beside a primary media activity in the left wing.

### 5.2 Critical `LiveActivityCoordinator` Ranking Rule

`Sources/NotchCore/Activities/LiveActivityCoordinator.swift:80-92` ranks activities by the 4-tuple:

```swift
private func rank(
  _ item: PublishedActivity,
  in context: SmartContext?
) -> (Int, Int, Int, UInt64) {
  let activity = item.activity
  let isRelevant = context.map(activity.relevantContexts.contains) ?? false
  return (
    activity.priority == .critical ? 1 : 0,
    isRelevant ? 1 : 0,
    activity.priority.rawValue,
    item.sequence
  )
}
```

**Critical invariant:** `isRelevant` (position 2) **outranks** `priority.rawValue` (position 3). If a visualizer activity set `relevantContexts: [.media]`, it would **beat** a `.standard` or `.timeSensitive` activity from a non-media plugin (such as a Timer or Calendar countdown) whenever Spotify or Apple Music is frontmost!

Therefore, the visualizer **MUST** be published with:
- **`priority: .ambient`**
- **`relevantContexts: []`** (NOT `[.media]`)

This guarantees that any `.standard`, `.timeSensitive`, or `.critical` activity evicts the visualizer immediately — regardless of the frontmost app or active `SmartContext`.

### 5.3 Complete Host-Owned Visibility Matrix (`onVisibilityChanged`)

| Host state | Rendered in compact wing? | `onVisibilityChanged` |
| --- | --- | --- |
| Compact mode, slot 0 (`activities.first`) or slot 1 (`others.count == 1`), not Focus-hidden, display awake & unlocked | **Yes** (`CALayer` bars) | **`true`** |
| Evicted by higher-ranked activities (`visibleActivityLimit == 2` and 2+ `.standard`/higher activities present) | No | **`false`** |
| `visibleActivityLimit == 1` while another activity occupies slot 0 | No | **`false`** |
| `visibleActivityLimit == 3` and `visible.count == 3` (`others.count == 2` → icon-only collapse, `NotchHostView.swift:95-100`) | No (SF Symbol only) | **`false`** |
| `mode == .expanded` (`CompactNotchView` unmounted) | No | **`false`** |
| `mode == .commandPalette` (`CompactNotchView` unmounted) | No | **`false`** |
| Focus-hidden (`FocusFilterPolicy` filters `.media` category or `.ambient` priority) | No | **`false`** |
| Hidden on hosting display via `hostSettings.hiddenPlugins` (PR `#97`, `CORE-13` on `origin/main` `f4c8b9d`) | No | **`false`** |
| Display sleep or screen lock (`willSleepNotification`, plus new `screensDidSleepNotification` / `com.apple.screenIsLocked` observers) | No | **`false`** |
| `accessibilityReduceMotion == true` | Static bars / icon only (zero timer or `CABasicAnimation`) | **`false`** |
| Plugin `stop()` / `PluginRegistry.release(_:)` / `PluginContext.invalidate()` | Removed | **`false`** (synchronous) |

---

## 6. Swift 6 SDK API Sketch (`NotchPluginSDK 1.1.0`, Additive & Linux-Safe)

> **No production code is added in this spike.** The sketch below defines the exact additive contract for the follow-up implementation PR.
>
> **Implementation note (`NotchWindowController`):** On current code, `NotchWindowController.swift:185` observes only `NSWorkspace.willSleepNotification`; `screensDidSleepNotification` and `com.apple.screenIsLocked` are currently observed only in `PluginCleaningLock` / `PluginEyeBreak`. The follow-up implementation PR must add those observers to the host / `NotchWindowController` so display sleep and screen lock reliably drive `onVisibilityChanged(false)`.

### 6.1 `AudioVisualizerSpec` & `LiveActivity.Content.audioVisualizer`

```swift
/// Describes a compact, host-rendered multi-bar audio visualizer.
public struct AudioVisualizerSpec: Hashable, Sendable {
  public enum Source: Hashable, Sendable {
    /// Pulls real levels from a lock-free channel registered on `PluginContext`.
    case live(channelKey: String)
    /// Render-server-only decorative pulse driven solely by playback state (not real audio levels).
    case decorative
  }

  /// Clamped to `3...8` bars by the host and initializer.
  public let barCount: Int
  public let source: Source

  public init(source: Source, barCount: Int = 5) {
    self.source = source
    self.barCount = min(max(barCount, 3), 8)
  }
}

// Additive case on LiveActivity.Content (LiveActivity.swift:38-47):
case audioVisualizer(AudioVisualizerSpec)
```

### 6.2 Lock-Free `AudioLevelSink` (Zero Locks, Zero `@unchecked Sendable`)

Follows the exact `InlineArray` + `Atomic` pattern already proven in `Sources/PluginAudioWaveform/SampleRing.swift`:

```swift
import Synchronization

/// Fixed-capacity lock-free sink for normalized visualizer bar levels (`0.0...1.0`).
///
/// Writers (for example, a background audio consumer draining `SampleRing`) and the host's
/// `CALayer` renderer never contend on a lock and never call `publish()`.
public final class AudioLevelSink: Sendable {
  public static let maxBars = 8

  private let bars: InlineArray<8, Atomic<UInt32>>

  public init() {
    bars = InlineArray { _ in Atomic<UInt32>(0) }
  }

  public func store(bar index: Int, level: Float) {
    guard index >= 0, index < Self.maxBars else { return }
    let clamped = level.isFinite ? min(1, max(0, level)) : 0
    // Normalize -0.0 to +0.0 for clean bit-pattern equality in unit tests.
    let normalized: Float = clamped == 0 ? 0 : clamped
    bars[index].store(normalized.bitPattern, ordering: .relaxed)
  }

  public func load(bar index: Int) -> Float {
    guard index >= 0, index < Self.maxBars else { return 0 }
    return Float(bitPattern: bars[index].load(ordering: .relaxed))
  }

  public func clear() {
    for index in 0..<Self.maxBars {
      bars[index].store(0, ordering: .relaxed)
    }
  }
}
```

### 6.3 `PluginHost`, `PluginContext` & `PluginRegistry` Lifecycle

```swift
// Declare as real protocol requirements on `public protocol PluginHost` (PluginContext.swift:4-12)
// so dynamic dispatch through `private let host: any PluginHost` reaches `ActivePluginHost`:
@MainActor
public protocol PluginHost: AnyObject {
  func publish(_ activity: LiveActivity, from plugin: PluginID)
  func endActivity(key: String, from plugin: PluginID)
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID)
  /// Registers an in-process audio level channel owned by `plugin`.
  func registerAudioLevelChannel(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink
  /// Unregisters the audio level channel identified by `key` for `plugin`.
  func unregisterAudioLevelChannel(key: String, from plugin: PluginID)
  /// Unregisters every audio level channel owned by `plugin`, invoking `onVisibilityChanged(false)`
  /// synchronously and clearing each sink.
  func unregisterAllAudioLevelChannels(from plugin: PluginID)
}

// Default no-op implementations keep existing test doubles source-compatible:
@MainActor
public extension PluginHost {
  func registerAudioLevelChannel(
    key: String,
    from plugin: PluginID,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    AudioLevelSink()
  }

  func unregisterAudioLevelChannel(key: String, from plugin: PluginID) {}

  func unregisterAllAudioLevelChannels(from plugin: PluginID) {}
}

// Matching wrappers on PluginContext:
@MainActor
extension PluginContext {
  public func registerAudioLevelChannel(
    key: String,
    onVisibilityChanged: @escaping @MainActor (Bool) -> Void
  ) -> AudioLevelSink {
    guard isActive else { return AudioLevelSink() }
    return host.registerAudioLevelChannel(
      key: key,
      from: manifest.id,
      onVisibilityChanged: onVisibilityChanged
    )
  }

  public func unregisterAudioLevelChannel(key: String) {
    guard isActive else { return }
    host.unregisterAudioLevelChannel(key: key, from: manifest.id)
  }
}
```

- **Teardown guarantee:** `PluginRegistry.release(_:)` (`Sources/NotchCore/Plugins/PluginRegistry.swift:133-137`) calls `unregisterAllAudioLevelChannels(from: context.manifest.id)` synchronously (since `PluginContext` does not currently store channel keys/callbacks; alternatively `PluginContext.invalidate()` at `Sources/NotchPluginSDK/PluginContext.swift:127-133` can track them locally and clear/notify inside `invalidate()`). Either way, the host synchronously invokes `onVisibilityChanged(false)` for every registered channel, clears each `AudioLevelSink`, and unregisters the channels before dropping the plugin instance — so no producer or timer can outlive plugin disablement.
- **Version bump:** `NotchPluginSDKVersion.current` (`Sources/NotchPluginSDK/NotchPluginSDKVersion.swift:18`) moves from **`1.0.0` → `1.1.0`** (additive minor bump; `isCompatible(with:)` keeps every `1.0.0` plugin compatible because `required.minor <= current.minor`).
- **External `.notchplugin` NDJSON stance:** `ExternalPluginMessage` (`Sources/NotchCore/ExternalPlugins/ExternalPluginWireProtocol.swift`) stays unchanged; `.live(channelKey:)` audio level channels are **in-process only**. External plugins continue to run cleanly under `1.0.0` compatibility without streaming real-time audio frames over NDJSON.

### 6.4 `PluginAudioWaveform` `CaptureGate` Integration

`Sources/PluginAudioWaveform/CaptureGate.swift` expands cleanly without changing `start()` (still zero capture, zero listener, zero prompt at `start()`):

```swift
struct CaptureGate: Equatable, Sendable {
  var isConnected = false
  var isExpandedVisible = false
  var isCompactVisible = false
  var isStopped = false
  var playbackAllows = true

  var shouldCapture: Bool {
    isConnected && (isExpandedVisible || isCompactVisible) && !isStopped && playbackAllows
  }
}
```

- `isCompactVisible` is driven exclusively by the host's `onVisibilityChanged(Bool)` callback when the user turns on the separate compact real-level visualizer toggle (default **off**).
- When both `isExpandedVisible` and `isCompactVisible` turn `false`, `stopCapture()` tears down the Process Tap synchronously (`stopIO`, `destroyAggregateDevice`, `destroyTap`) and clears the `AudioLevelSink`.

### 6.5 Mandatory `NotchCore` `CALayer` Host Renderer (Under `Sources/NotchCore/macOS/`)

- **Do NOT use SwiftUI `TimelineView`, `Canvas`, or `HStack` capsules** (rejected due to Pass 1 & 2 measurements of `3.972%–9.517%`).
- Implement `CompactVisualizerView: NSViewRepresentable` hosting a layer-backed `NSView` with `barCount` (default `5`) `CALayer` sublayers (`2.5 pt` wide, `2 pt` gap, `3...14 pt` height, `cornerRadius = 1.25 pt`).
- **`.live(channelKey:)`:** One `DispatchSource.makeTimerSource(queue: .main)` firing at **20 Hz** (`50 ms`), updating `bar.transform = CATransform3DMakeScale(1, h / maxHeight, 1)` inside `CATransaction.begin(); CATransaction.setDisableActions(true); ...; CATransaction.commit()`. Cancels immediately in `updateNSView` (when paused), `viewDidMoveToWindow()` (when `window == nil`), and `isolated deinit`.
- **`.decorative`:** Repeating `CABasicAnimation(keyPath: "transform.scale.y")` driven purely by the Core Animation render server (`0.007%` CPU, zero main-thread timer after setup).
- **`accessibilityReduceMotion`:** Stops both the `DispatchSourceTimer` and `CABasicAnimation`, displaying a static row of bars/dots.

---

## 7. Planned Effect on `ARCHITECTURE.md` & the "No Per-Frame Publishing" Rule

When the follow-up implementation PR lands, `ARCHITECTURE.md` will receive these targeted updates (not edited in this spike PR):

- **§3 (Concurrency):** Add one bounded exception sentence noting that an active compact `.audioVisualizer(.live)` channel uses a single `20 Hz` `DispatchSourceTimer` in `NotchCore` reading a lock-free `AudioLevelSink` (only while mounted in a compact wing, never while hidden/evicted/expanded/sleep/Reduce Motion), and `.decorative` uses a render-server `CABasicAnimation` with zero timer. Confirm **verbatim** that the **"no per-frame publishing" rule stays 100% intact**: plugins publish the `LiveActivity` descriptor **once** (identical to `.countdown` / `.elapsed`) and never call `publish()` per frame.
- **§4 (Live Activities and Smart Context):** Document `LiveActivity.Content.audioVisualizer(AudioVisualizerSpec)`, the `priority: .ambient` + `relevantContexts: []` rule (because `isRelevant` outranks `priority.rawValue`), and `NotchCore`'s host-owned `onVisibilityChanged(Bool)` lifecycle and icon-only collapse behavior.
- **§17 (Audio):** Document `PluginAudioWaveform`'s optional compact visualizer toggle (default **off**, explicit battery note, duplex headset rule preserved, zero fake fallback) and dual-visibility `CaptureGate`.

---

## 8. Test Plan (Follow-Up Implementation PR)

1. **Pure-Swift Linux unit tests:**
   - `AudioVisualizerSpec` bar clamping (`3...8`), `Hashable`/`Equatable`/`Codable` invariants (where applicable), and `LiveActivity` equality with `.audioVisualizer`.
   - `AudioLevelSink` bounds checks, NaN/Inf sanitization to `0`, clamping to `0...1`, `clear()`.
   - `LiveActivityCoordinator` eviction under `smartContext == .media`: verify `.ambient` + `relevantContexts: []` loses to `.standard` / `.timeSensitive` / `.critical` activities even when media is frontmost, and verify `visibleActivityLimit == 1` and `visible.count == 3` icon-only collapse rules.
   - `NotchPluginSDKVersion`: bump to `1.1.0`; confirm `1.1.0` accepts `1.0.0` and `1.1.0` plugins and rejects `1.2.0` and `2.0.0`.
   - `PluginContext` & `PluginRegistry`: confirm `release(_:)` / `invalidate()` synchronously invokes `onVisibilityChanged(false)` and clears the sink; confirm default no-op `PluginHost` extension keeps existing test doubles compiling.
   - `CaptureGate`: verify every combination of `(isConnected, isExpandedVisible, isCompactVisible, isStopped, playbackAllows)`, including `stop()` teardown.
2. **Concurrency stress test (TSan / Swift 6 strict concurrency):**
   - Concurrent background writer hammering `AudioLevelSink.store` while reader loops `AudioLevelSink.load` and `clear()` with zero crashes, NaNs, or out-of-range values.
3. **macOS layout & Release CPU regression check:**
   - Verify `20.5×14 pt` `CALayer` bars fit cleanly inside the `86×32 pt` wing beside primary media text and inside the `280 pt` pill layout.
   - Re-run Release-mode CPU check inside `NotchWindowController` on a **quiet desktop** (low `WindowServer` baseline, counting global `.mouseMoved` events):
     - Confirm `S9a` 20 Hz live `CALayer` `≤ 1.5%`, decorative `≤ 0.05%`, hidden/evicted/collapsed-icon `≤ 0.2%`.
     - Explicitly compare `S7b_fixed_idle_expanded` with **`.liquidGlass` vs `.classicBlack`** to isolate whether Pass 2's `1.253%` came purely from global mouse-monitor activity or also from macOS 27.3 `Liquid Glass` recompositing.
4. **Real-hardware checklist (append to `docs/ORCHESTRATION_PLAN.md` at implementation time):**
   - Test on a physical notched MacBook with live Spotify/Apple Music playback and granted *System Audio Recording*.
   - Confirm no `dev.notchhub.waveform.*` aggregate device leaks on disable, eviction, sleep, lock, or quit (matches `Sources/PluginAudioWaveform/ProcessTap.swift:27`).
   - Confirm duplex Bluetooth/USB headset refusal keeps microphone indicator off.
   - Confirm Reduce Motion stops animation immediately and decorative mode displays honest Settings & Accessibility labels.

---

## 9. What Could NOT Be Verified

- **Live `coreaudiod` Process Tap HAL/kernel CPU overhead:** No TCC *System Audio Recording* prompt was triggered during this spike. `S6`/`S9` simulated the 48 kHz producer in-process via a `DispatchSourceTimer` feeding `SampleRing`. Real `coreaudiod` daemon CPU and aggregate-device wakeups must be measured on hardware after an explicit user grant.
- **Multi-hour battery draw (mW / energy impact):** Only 5-second steady CPU percentages (`getrusage`) were collected. Real battery impact with continuous background Process Tap IO vs decorative `CABasicAnimation` remains unmeasured.
- **macOS 26.x hardware and compositor behavior:** All runs occurred on `macOS 27.3.1` (`26C91`) / `Mac17,8` (Apple M5 Pro).
- **Non-notch external display pill compositor:** Only the built-in notched display (`1728×1117 pt`, `safeAreaTop: 32.0`) was measured.
- **Quiet-desktop `S7b` expanded-mode baseline:** During Pass 2, `WindowServer` sat at `42%–52%` across `S0a–S8c` and Pass 2 `S0a` spiked to `0.581%` alongside `S7b_fixed_idle_expanded` (`1.253%`, `frames=0`, `mode=expanded` verified) with a `~2.0–2.4:1` `user:sys` ratio consistent with background cursor/global-mouse-monitor activity. Clean-desktop separation of `.liquidGlass` vs `.classicBlack` expanded CPU remains open for the implementation PR.
