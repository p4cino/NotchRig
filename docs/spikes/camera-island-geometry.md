# Technical Spike: Apple's Camera Island on the New MacBook Pro (`#66`, `CORE-12`)

- **Issue:** `#66` — `[CORE-12] Spike: Apple's camera island on the new MacBook Pro`
- **Date:** 2026-12-28
- **Status:** Incomplete hardware verification — **Verdict: Wait for hardware / Defer (leave `#66` OPEN)**
- **Baseline commit audited:** `origin/main` at `eeea3843fa9db696cc7cb0cbf56325c0e7b7563a`
- **Measured Environment:**
  - Hardware: `MacBook Pro (16-inch, M5 Pro)` (`hw.model: Mac17,8`, `Model Number: Z1MZ001JZZE/A`, `Apple M5 Pro`, 18 cores)
  - OS: `macOS 27.3.1` (`BuildVersion 26C91`), `arm64` (Apple Silicon)
  - Toolchain: `Xcode 27.3` (`Build version 27C47`), `Apple Swift 6.4.4` (`swiftlang-6.4.4.3.6 clang-2100.5.3.3`)
  - SDK: `MacOSX.sdk 27.3` (`26C57`) at `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk`
  - Project deployment target: `platforms: [.macOS(.v26)]` (`Package.swift`)
- **Production code changed:** None (docs-only spike)

---

## 1. Executive Summary & Verdict

### Verdict: **Wait for hardware / Defer — do NOT auto-close `#66`**

This spike could **not** verify Apple's alleged "camera island" / PROLED MacBook Pro hardware or its runtime `NSScreen` values:

1. **Wrong hardware:** The only Mac available is a `Mac17,8` (`MacBook Pro (16-inch, M5 Pro)`), which has a standard **Liquid Retina XDR display with a top-edge notch** (`3456 × 2234` physical pixels, `1728 × 1117 pt` at `@2x`, `120 Hz`, `safeAreaInsets.top = 32.0`, `cameraHousing = 185 × 32 pt` flush with `frame.maxY`). It is **not** a camera-island / PROLED MacBook Pro.
2. **No new public APIs in `MacOSX.sdk 27.3`:** Auditing `AppKit/NSScreen.h`, `AppKit/NSWindow.h`, all `AppKit/Headers/`, `AppKit.swiftinterface`, `SwiftUI.swiftinterface`, `SwiftUICore.swiftinterface`, and `CoreGraphics/Headers/` found **zero** camera-island, cutout, PROLED, Dynamic Island, or floating-capsule geometry APIs beyond the existing macOS 12.0 triad: `safeAreaInsets`, `auxiliaryTopLeftArea`, and `auxiliaryTopRightArea`.
3. **Why design cannot be finalized yet:** Without a real camera-island Mac, it is impossible to know whether `NSScreen` reports (a) full-height auxiliary rects that hide the live strip above a floating pill, (b) inset auxiliary rects with `maxY < frame.maxY`, (c) `safeAreaTop > 0` with `nil` auxiliary rects, or (d) `safeAreaTop == 0`. Guessing now risks shipping dead or wrong layout logic.

**Required tracking action (per `#66` Acceptance Criterion 3):**
- Leave GitHub issue **`#66` OPEN**. Do **not** auto-close it when merging this spike document.
- Do **not** add `.island` geometry, `DisplayMetrics` fields, or any production code until a real camera-island Mac is measured or Apple ships a public cutout-rect API.
- Revisit Section 5 (provisional design + test plan) immediately once empirical `NSScreen` output from real hardware is attached to `#66`.

---

## 2. Empirical Hardware & Display Measurements

All commands below were strictly read-only. No visible windows were opened and no TCC prompts were triggered. Identifying hardware serial number (`IOPlatformSerialNumber`) is intentionally omitted.

### 2.1 System & Toolchain Probes

```text
$ sysctl hw.model
hw.model: Mac17,8

$ system_profiler SPHardwareDataType | grep -E 'Model Name|Model Identifier|Model Number|Chip|Total Number of Cores'
      Model Name: MacBook Pro
      Model Identifier: Mac17,8
      Model Number: Z1MZ001JZZE/A
      Chip: Apple M5 Pro
      Total Number of Cores: 18 (6 Super and 12 Performance)

$ ioreg -l | grep -E '"product-name"'
    | |     "product-name" = <"MacBook Pro (16-inch, M5 Pro)">

$ sw_vers
ProductName:		macOS
ProductVersion:		27.3.1
BuildVersion:		26C91

$ xcodebuild -version
Xcode 27.3
Build version 27C47

$ swift --version
swift-driver version: 1.168.6 Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3)
Target: arm64-apple-macosx27.3.0

$ xcrun --show-sdk-version
27.3
(SDK SystemVersion.plist ProductBuildVersion: 26C57)
```

### 2.2 `system_profiler SPDisplaysDataType`

```text
Graphics/Displays:

    Apple M5 Pro:

      Chipset Model: Apple M5 Pro
      Type: GPU
      Bus: Built-In
      Total Number of Cores: 20
      Vendor: Apple (0x106b)
      Metal Support: Metal 4
      Displays:
        Mi Monitor:
          Resolution: 3440 x 1440 (UWQHD - Ultra-Wide Quad HD)
          UI Looks like: 3440 x 1440 @ 100.00Hz
          Main Display: Yes
          Mirror: Off
          Online: Yes
          Rotation: Supported
        Color LCD:
          Display Type: Built-in Liquid Retina XDR Display
          Resolution: 3456 x 2234 Retina
          Mirror: Off
          Online: Yes
          Automatically Adjust Brightness: Yes
          Connection Type: Internal
```

Note that `Color LCD` explicitly reports `Display Type: Built-in Liquid Retina XDR Display` (not OLED / PROLED).

### 2.3 Live `NSScreen` Values

Measured via a temporary Swift script (`/tmp/nsscreen_probe_66.swift`, deleted immediately after running):

```text
NSScreen.main: Mi Monitor
NSScreen.screens.count: 2
--- Screen[0] ---
  localizedName: Mi Monitor
  displayID: 5 (isMain: true, isBuiltin: false)
  backingScaleFactor: 1.0
  frame: (0.0, 0.0, 3440.0, 1440.0)
  visibleFrame: (0.0, 64.0, 3440.0, 1346.0)
  menuBarHeight (frame.maxY - visibleFrame.maxY): 30.0
  safeAreaInsets: (top: 0.0, left: 0.0, bottom: 0.0, right: 0.0)
  auxiliaryTopLeftArea: nil
  auxiliaryTopRightArea: nil
  derived cameraHousing: nil
  pixelSize (frame * backingScaleFactor): 3440.0 x 1440.0
  CGDisplayMode: 3440x1440 (pixels: 3440x1440, refresh: 100.0)
--- Screen[1] ---
  localizedName: Built-in Retina Display
  displayID: 1 (isMain: false, isBuiltin: true)
  backingScaleFactor: 2.0
  frame: (-1728.0, 119.0, 1728.0, 1117.0)
  visibleFrame: (-1728.0, 119.0, 1728.0, 1085.0)
  menuBarHeight (frame.maxY - visibleFrame.maxY): 32.0
  safeAreaInsets: (top: 32.0, left: 0.0, bottom: 0.0, right: 0.0)
  auxiliaryTopLeftArea: Optional((-1728.0, 1204.0, 771.5, 32.0))
  auxiliaryTopRightArea: Optional((-771.5, 1204.0, 771.5, 32.0))
  derived cameraHousing: (-956.5, 1204.0, 185.0, 32.0)
  pixelSize (frame * backingScaleFactor): 3456.0 x 2234.0
  CGDisplayMode: 1728x1117 (pixels: 3456x2234, refresh: 120.0)
```

Key observations on `Built-in Retina Display` (`displayID: 1`):
- `frame.maxY = 119.0 + 1117.0 = 1236.0`; `visibleFrame.maxY = 119.0 + 1085.0 = 1204.0` (`menuBarHeight = 32.0`).
- Both auxiliary rects have `minY = 1204.0`, `height = 32.0`, so `maxY = 1236.0 == frame.maxY` (**zero vertical gap** above the housing).
- `auxiliaryTopLeftArea.minX = -1728.0 == frame.minX` and `auxiliaryTopRightArea.maxX = -771.5 + 771.5 = 0.0 == frame.maxX` (flush to both horizontal edges).
- Width between them is `1728.0 - 771.5 - 771.5 = 185.0 pt` (matching the existing `NotchGeometryTests.macBook` constant of `185 pt`), centered at `midX = -864.0` (`x = -956.5`, which is pixel-aligned at `@2x`: `-1913 px`).
- Result: classic flush-top MacBook Pro notch.

---

## 3. Public API Audit (`MacOSX.sdk 27.3`)

Case-insensitive searches were run across `AppKit`, `CoreGraphics`, `SwiftUI`, and `SwiftUICore` using pattern:
`island|cutout|proled|cameraHousing|cameraPill|dynamicIsland|floatingCapsule|housing|auxiliaryTop|safeAreaInsets|notch|bezel|pill|topCutout|hardwareCutout|displayMask|obscured|reservedRegion`
(plus follow-up checks for `camera|pill|capsule|oled|tandem`).

| File / Module | Matches | Assessment |
| --- | --- | --- |
| `AppKit/Headers/NSScreen.h` | Lines `66`, `69`, `70` (quoted below); line `75` adds `touchCapabilities` (`NSScreenTouchCapabilities`, macOS 27.0) | **No camera-island / cutout API** beyond macOS 12.0 `safeAreaInsets` and `auxiliaryTop*Area` |
| `AppKit/Headers/NSWindow.h` | Line `314`: doc comment on `contentLayoutRect` mentioning "not obscured under the toolbar" | **Zero** camera-island / cutout matches |
| `AppKit/Headers/` (all headers) | `NSOpenGLLayer.h:33` (`openGLPixelFormatForDisplayMask:`); `NSViewCornerConfiguration.h:37-43` (`capsuleCornerConfiguration`); `NSSegmentedControl.h:35` (`NSSegmentStyleCapsule`); `NSView.h:613` (corner style doc comment); `NSMenuItem.h:153` (`NSMenuItemImportFromDeviceIdentifier` Continuity Camera); `NSAccessibility*` / `AppKit.apinotes` (`roleDescription` matching `oled` inside `roleDescription`) | **Zero** camera-island / cutout / PROLED matches |
| `AppKit.swiftmodule/arm64e-apple-macos.swiftinterface` | Lines `1782`, `1786` (`auxiliaryTopLeftArea`, `auxiliaryTopRightArea`); lines `3350-3352`, `3405-3407` (`bezelStyle`) | **Zero** new cutout APIs |
| `CoreGraphics/Headers/` | Zero matches | **Zero** cutout / safe-area / auxiliary matches |
| `SwiftUI.swiftmodule/arm64e-apple-macos.swiftinterface` | Zero matches for island/cutout/proled/notch/housing/auxiliaryTop; `CameraCaptureAccessory` (`lines 3740-3755`) is **`@available(macOS, unavailable)`** (iOS 27.1 scene accessory); `safeAreaRegions` (`15042`, `15212`) and `safeAreaInsets` (`32680`, `32692`) are generic view safe areas | **Zero** macOS camera-island APIs |
| `SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface` | Zero matches for island/cutout/proled/notch/housing/auxiliaryTop/camera/oled/tandem or `safeArea` paired with camera/cutout/island/hardware/notch/top/auxiliary/housing | **Zero** camera-island APIs |

### 3.1 Verbatim `AppKit/NSScreen.h` (`lines 65-75`)

```objc
/* Indicates the obscured distance from each edge of the screen */
@property (readonly) NSEdgeInsets safeAreaInsets API_AVAILABLE(macos(12.0));

/* The following two rects are at the top of the screen, outside the rectangle defined by safeAreaInsets, but also unobscured.  These rects are empty if there are no additional unobscured areas */
@property (readonly) NSRect auxiliaryTopLeftArea API_AVAILABLE(macos(12.0));
@property (readonly) NSRect auxiliaryTopRightArea API_AVAILABLE(macos(12.0));

/// The CGDirectDisplayID for this screen. This will return kCGNullDirectDisplay if there isn't one.
@property (readonly) CGDirectDisplayID CGDirectDisplayID API_AVAILABLE(macos(26.0)) NS_REFINED_FOR_SWIFT;

@property (readonly) NSScreenTouchCapabilities touchCapabilities API_AVAILABLE(macos(27.0));
```

### 3.2 Verbatim `AppKit.swiftinterface` (`lines 1780-1793`)

```swift
extension AppKit::NSScreen {
  @available(macOS 12, *)
  public var auxiliaryTopLeftArea: Foundation::NSRect? {
    get
  }
  @available(macOS 12, *)
  public var auxiliaryTopRightArea: Foundation::NSRect? {
    get
  }
  @available(macOS 26.0, *)
  public var cgDirectDisplayID: CoreGraphics::CGDirectDisplayID? {
    get
  }
}
```

### 3.3 Unrelated macOS 27.0 Addition Noted

`NSScreen.touchCapabilities` (`NSScreenTouchCapabilitiesNone = 0`, `NSScreenTouchCapabilitiesMultiTouch = 0x1 << 0`, `NSScreen.h:23-26, 75`) reports multi-touch display capability only and exposes no display cutout or camera-housing information.

---

## 4. What Notch Hub Does Today (`origin/main` `eeea384`)

### 4.1 Source Locations Verified on `origin/main`

| Component | Exact Location | Behavior Today |
| --- | --- | --- |
| `NSScreen.displayMetrics` | `Sources/NotchCore/macOS/NSScreen+DisplayMetrics.swift:7-30` | Reads `safeAreaInsets.top` (`:22`), `auxiliaryTopLeftArea?.width ?? 0` (`:23`), `auxiliaryTopRightArea?.width ?? 0` (`:24`), `menuBarHeight: frame.maxY - visibleFrame.maxY` (`:25`), `isBuiltIn` (`:26`). **Discards `origin` (`minX`, `minY`), `maxX`, `maxY`, and `height` of both auxiliary rects**, plus `safeAreaInsets.{left,bottom,right}`. |
| `DisplayMetrics.cameraHousing` | `Sources/NotchCore/Geometry/DisplayMetrics.swift:46-59` | Requires `safeAreaTop > 0`, `safeAreaTop <= frame.height`, `auxiliaryLeftWidth > 0`, `auxiliaryRightWidth > 0`, and `width = frame.width - auxiliaryLeftWidth - auxiliaryRightWidth > 0`. Always returns `CGRect(x: frame.minX + auxiliaryLeftWidth, y: frame.maxY - safeAreaTop, width: width, height: safeAreaTop)` — assuming a single rectangle flush with `frame.maxY`. |
| `NotchGeometry` | `Sources/NotchCore/Geometry/NotchGeometry.swift:5-120` | Two styles only: `.notch` when `cameraHousing != nil`, `.pill` when `nil` (`:37-39`). Key constants: `expandedContent = 640 × 256` (`:13`), `activityRowHeight = 28` (`:15`), `horizontalMargin = 16` (`:16`), `wingWidth = 96` (`:18`), `pillGap = 3` (`:19`), `pillHeights = 22...32` (`:20`), `idlePillWidth = 120` (`:21`), `activePillWidth = 280` (`:22`), `canvasMargin = 36` (`:24`), `activationTolerance = 7` (`:26`), `retentionPadding = 12` (`:28`). `compactFrame(hasActivities:)` (`:51-62`) returns exact `housing` when idle or `housing.insetBy(dx: -wing, dy: 0)` with `wing = min(96, auxiliaryLeftWidth, auxiliaryRightWidth)` when active; `expandedFrame(hasActivities:)` (`:69-76`) anchors at `frame.maxY - gap - height` (`gap = 0` for `.notch`, `3` for `.pill`). `hoverZones(hasActivities:)` (`:87-101`; `HoverZones` at `Sources/NotchCore/Host/HoverStateMachine.swift:8`) always extends activation upward to `display.frame.maxY`. |
| `NotchPresentation` | `Sources/NotchCore/Host/NotchPresentation.swift:10-74` | Forces `surface = .black` (`:55`) and `hasHighlight = false` (`:71`) for compact `.notch`. Sets `cornerRadius` to `10` (compact notch), `frame.height / 2` (compact pill), or `24` (expanded) (`:56-61`). Sets `roundsTopCorners = !isNotch` (`:62`), `earRadius` to `0` / `6` / `14` (`:63-69`), and `opaqueHeight = geometry.obscuredHeight` (`:70`). |
| `NotchBackground` | `Sources/NotchCore/macOS/NotchBackground.swift:8-122` | `NotchShape` (`:8-63`) draws concave ears when `earRadius > 0` and flat top corners when `roundsTopCorners == false`. `NotchBackground` (`:69-122`) keeps the top `opaqueHeight` solid black in obsidian mode (`:97-104`) and fades the 1 pt inner highlight below `opaquePart` (`:107-115`). |
| `NotchHostView` | `Sources/NotchCore/macOS/NotchHostView.swift:15-255` | Positions the notch via `canvas` insets (`:22-23`). `CompactNotchView` (`:81-116`) splits primary activity left and others right around `Color.clear.frame(width: obscuredWidth)` (`:91`). `ExpandedNotchView` (`:174-255`) places `ActivityStrip` inside `obscuredHeight` for `.notch` (`:181-184`) or below content for `.pill` (`:198-201`), with `.padding(.top, geometry.style == .notch ? 0 : 12)` (`:204`) and `.padding([.horizontal, .bottom], 16)` (`:205`). `CommandPaletteView` uses `.padding(.top, geometry.obscuredHeight)` (`:54`). |

### 4.2 Computed Outputs on This Mac

Using the live `NSScreen` metrics from Section 2.3:

| Metric | `Mi Monitor` (`displayID: 5`) | `Built-in Retina Display` (`displayID: 1`) |
| --- | --- | --- |
| `style` | `.pill` | `.notch` |
| `obscuredWidth × obscuredHeight` | `0 × 0` | `185 × 32` |
| `cameraHousing` | `nil` | `(-956.5, 1204.0, 185.0, 32.0)` |
| `compactFrame(hasActivities: false)` | `(1660, 1413, 120, 24)` | `(-956.5, 1204, 185, 32)` |
| `compactFrame(hasActivities: true)` | `(1580, 1413, 280, 24)` | `(-1052.5, 1204, 377, 32)` |
| `expandedFrame(hasActivities: false)` | `(1400, 1181, 640, 256)` | `(-1184, 948, 640, 288)` |
| `expandedFrame(hasActivities: true)` | `(1400, 1153, 640, 284)` | `(-1184, 948, 640, 288)` |
| `canvasFrame` | `(1364, 1117, 712, 323)` | `(-1220, 912, 712, 324)` |
| `hoverZones(false)` activation | `(1660, 1406, 120, 34)` | `(-956.5, 1197, 185, 39)` |
| `hoverZones(false)` retention | `(1388, 1169, 664, 271)` | `(-1196, 936, 664, 300)` |
| `hoverZones(true)` activation | `(1580, 1406, 280, 34)` | `(-1052.5, 1197, 377, 39)` |
| `hoverZones(true)` retention | `(1388, 1141, 664, 299)` | `(-1196, 936, 664, 300)` |
| Compact idle `NotchPresentation` | `surface: .glass`/`.black`, `r = 12`, `roundsTop: true`, `ear: 0`, `opaque: 0`, `highlight: true` | `surface: .black`, `r = 10`, `roundsTop: false`, `ear: 0`, `opaque: 32`, `highlight: false` |
| Compact active `NotchPresentation` | same as idle | `surface: .black`, `r = 10`, `roundsTop: false`, `ear: 6`, `opaque: 32`, `highlight: false` |
| Expanded `NotchPresentation` | `surface: .glass`/`.black`, `r = 24`, `roundsTop: true`, `ear: 0`, `opaque: 0`, `highlight: true` | `surface: .glass`/`.black`, `r = 24`, `roundsTop: false`, `ear: 14`, `opaque: 32`, `highlight: true` |

Both displays behave correctly today — `Mi Monitor` as a floating `.pill` (`24 pt` tall inside a `30 pt` menu bar with `3 pt` top gap), and `Built-in Retina Display` as an exact `.notch` wrapping the `185 × 32 pt` housing.

---

## 5. Hypothetical `NSScreen` Layouts on a Future Camera-Island Mac

Because no camera-island Mac was available, every plausible `NSScreen` reporting contract must be considered before writing code:

| Case | Hypothetical `NSScreen` report | What Notch Hub does today | Failure mode / ambiguity |
| --- | --- | --- | --- |
| **A1** — Flush-top report masking an inset pill | `safeAreaInsets.top > 0`, `auxLeft` & `auxRight` span `[frame.maxY - safeAreaTop, frame.maxY]` flush to `frame.maxY` | Treated as `.notch` covering full `safeAreaTop` height down from `frame.maxY`, with concave bezel ears (`earRadius = 6` / `14`) and `roundsTopCorners = false` | **Indistinguishable from a physical notch** via public AppKit APIs (`NSScreen` exposes no gap height or corner radius). Visually safe (covers the camera), though bezel ears and flat top edge would cover the thin strip of active pixels above the pill. |
| **A2** — Genuine flush-top notch (wider/shorter) | Same as A1, e.g. narrower pill attached to top bezel | Treated as `.notch` wrapping exact `housing` | Works as designed (may only need corner radius tuning if Apple changes housing corners). |
| **B1** — Inset auxiliary rects (`maxY < frame.maxY`) | `safeAreaInsets.top > 0`, `auxLeft` & `auxRight` have `maxY = frame.maxY - topGap` (where `topGap > 0`) and `height = islandHeight` | `NSScreen+DisplayMetrics.swift:23-24` **discards `minY`, `maxY`, `height`, and `minX`/`maxX`**, so `DisplayMetrics.cameraHousing` (`DisplayMetrics.swift:53-58`) constructs `y = frame.maxY - safeAreaTop, height = safeAreaTop` | **Wrong shape and position:** draws a flush-top `.notch` with bezel ears over the live strip of pixels above the floating pill instead of wrapping the floating rect. |
| **B2** — `safeAreaTop > 0`, missing auxiliary rects | `safeAreaInsets.top > 0`, `auxiliaryTopLeftArea == nil` or `auxiliaryTopRightArea == nil` (or zero width) | `cameraHousing` returns `nil` (`DisplayMetrics.swift:48-50`) → falls back to `.pill` (`120 × 22…32 pt` at `frame.maxY - 3`) | **Direct collision:** `.pill` renders directly over the camera cutout with no `obscuredWidth`/`obscuredHeight` reservation. |
| **B3** — Inset horizontal bounds or unequal aux rects | `auxLeft.minX > frame.minX`, `auxRight.maxX < frame.maxX`, or `auxLeft.maxY != auxRight.maxY` | Discarding `minX`/`maxX`/`minY`/`maxY` computes the wrong `x` (`frame.minX + auxLeft.width`) and wrong `width` (`frame.width - auxLeft.width - auxRight.width`) | **Misaligned housing:** cutout mask can drift left/right off the physical camera. |
| **C** — No safe-area report at all | `safeAreaInsets.top == 0`, both auxiliary rects `nil` | Falls back to `.pill` (`120 × 22…32 pt` at `frame.maxY - 3`) | **Direct collision** (or double pill if Apple renders its own capsule). Cannot be solved cleanly from `NSScreen` alone without a real public API (we must not rely on brittle `hw.model` lookup tables without hardware verification). |
| **D** — Future public cutout API | Hypothetical macOS 27.x/28 property returning exact `CGRect` (and maybe corner radius) | Not present in `MacOSX.sdk 27.3` (Section 3) | Cleanest long-term path if Apple adds it; would directly populate `DisplayMetrics` with zero heuristics. |

---

## 6. Provisional Geometry Design (Pending Hardware Verification)

> **Status:** Speculative sketch only. Do **not** implement until real `NSScreen` data from a camera-island Mac confirms Case B1 / D (or another exact contract).

### 6.1 `DisplayMetrics` & `NotchGeometry.Style` Evolution

Keep `DisplayMetrics`'s existing initializer signature backward-compatible with defaulted optional parameters:
- Store optional `auxiliaryTopLeftRect: CGRect?` and `auxiliaryTopRightRect: CGRect?` (captured verbatim in `NSScreen+DisplayMetrics.swift` instead of discarding `origin`/`height`).
- Derive `cameraCutout: (rect: CGRect, isFloating: Bool)?`:
  - Only emit `isFloating == true` when `safeAreaTop > 0`, both auxiliary rects are non-empty, `minY`/`maxY` match (within tolerance, e.g. `1 pt`), `auxRight.minX > auxLeft.maxX`, and `max(auxLeft.maxY, auxRight.maxY) < frame.maxY`.
  - Compute the island rect directly from the gap between the two auxiliary rects: `CGRect(x: auxLeft.maxX, y: auxLeft.minY, width: auxRight.minX - auxLeft.maxX, height: auxLeft.height)`.
  - Otherwise fall back to existing `cameraHousing` (`isFloating == false`) for standard notched Macs.
- Evolve `NotchGeometry.Style` from two cases to three:
  - `.notch` — flush top-edge hardware housing (`earRadius > 0` when active/expanded, `roundsTopCorners = false`).
  - `.pill` — no camera cutout (`floating` pill at `pillGap = 3 pt`, `roundsTopCorners = true`, `earRadius = 0`).
  - `.island` — floating hardware camera capsule (`topGap = frame.maxY - island.maxY > 0`, `roundsTopCorners = true`, `earRadius = 0`).

### 6.2 Layout Sketch

```text
  frame.maxY  ─────────────────────────────────────────────────────────
                         (live display strip: topGap > 0)
  island.maxY            ╭──────────[  camera  ]──────────╮   ← idle capsule
  island.minY            ╰────────────────────────────────╯     (matches island)

                         ╭──[act]───[  camera  ]───[act]──╮   ← compact wings
                         ╰────────────────────────────────╯     (wing ≤ min(96, auxW))

                         (option 1: detached panel below with clearance)
  expanded.maxY    ╭──────────────────────────────────────────╮
                   │           tabs  +  plugin view           │
  expanded.minY    ╰──────────────────────────────────────────╯

                   (option 2: engulfing capsule wrapping the island)
  expanded.maxY    ╭────────────────[  camera  ]──────────────╮
                   │   activity strip (beside camera)         │
                   │           tabs  +  plugin view           │
  expanded.minY    ╰──────────────────────────────────────────╯
```

| State | Provisional `.island` geometry |
| --- | --- |
| **Idle capsule** | Exact `island` rect (optionally padded horizontally only if hardware bezel halo requires it), `cornerRadius = frame.height / 2`, `surface = .black`, `roundsTopCorners = true`, `earRadius = 0`, `hasHighlight = false` (so no outline reveals the camera seam). |
| **Compact wings** | Symmetric expansion left/right centered on `island.midX`: `wing = min(Metrics.wingWidth, availableLeft, availableRight)` clamped inside `[display.frame.minX + horizontalMargin, display.frame.maxX - horizontalMargin]`; height equals `island.height`; `obscuredWidth = island.width`; `CompactNotchView` reuses the existing center spacer (`NotchHostView.swift:91`). |
| **Expanded panel** | Compare two options on real hardware: **Option 1 (Detached)** hangs below `island.minY - expandedTopGap` (e.g., `6–8 pt`) so the camera pill stays completely unobstructed above the shelf (`obscuredHeight = 0` inside the expanded rect, `ActivityStrip` below content like `.pill`); **Option 2 (Engulfing)** anchors at `island.maxY` (keeping `topGap` live pixels above the capsule) with `opaqueHeight = island.height`, rounded top corners (`24 pt`), `earRadius = 0`, and content padded below `island.height` (`ActivityStrip` beside the camera like `.notch`). Option 1 preserves visual continuity with Apple's detached pill; Option 2 avoids two stacked floating capsules and reuses `CompactNotchView`/`ActivityStrip`. Pick after visual QA on real hardware. |
| **Hover zones** | `activation` extends vertically from `display.frame.maxY` (preserving throw-to-top-edge behavior across `topGap`) down to `compact.minY - activationTolerance`, horizontally matching `compact`. `retention` unions `expandedFrame(hasActivities:)` (and `compactFrame(hasActivities: true)` for engulfing mode, plus the bridge across `expandedTopGap` for detached mode) inset by `-retentionPadding`, clamped to `display.frame`. |
| **Window canvas** | `canvasFrame` continues to union `compactFrame(hasActivities: true)` and `expandedFrame(hasActivities: true)` inset by `-canvasMargin`, intersected with `display.frame`, so opening/closing never resizes the `NSPanel`. |

### 6.3 Existing Seams Required When Implementing Later

- `Sources/NotchCore/macOS/NSScreen+DisplayMetrics.swift:20-29` — pass full `auxiliaryTopLeftArea` / `auxiliaryTopRightArea` rects.
- `Sources/NotchCore/Geometry/DisplayMetrics.swift` — add optional aux rect properties and `cameraCutout`.
- `Sources/NotchCore/Geometry/NotchGeometry.swift` — add `Style.island` and branch `compactFrame`, `expandedFrame`, `hoverZones`.
- `Sources/NotchCore/Host/NotchPresentation.swift:44-71` — treat `.island` with `roundsTopCorners = true`, `earRadius = 0`, `hasHighlight = !(isHardwareCutout && isCompact)`, `surface = .black` when compact, and `opaqueHeight = 0` (detached) or `island.height` (engulfing).
- `Sources/NotchCore/macOS/NotchBackground.swift:107-115` — verify highlight gradient respects `topGap` / `opaqueHeight`.
- `Sources/NotchCore/macOS/NotchHostView.swift:181-205` — replace binary `style == .notch` / `style == .pill` switches with explicit `switch geometry.style`.

---

## 7. Planned Unit Test Cases (`Tests/NotchCoreTests/NotchGeometryTests.swift`)

To be added **only** alongside an approved implementation PR after hardware verification:

1. `detectsIslandStyleFromInsetAuxiliaryRects`: `safeAreaTop = 36`, `auxLeft.maxY == auxRight.maxY == frame.maxY - 6`, `height = 28`, gap between `auxLeft.maxX` and `auxRight.minX` → `style == .island`, `obscuredWidth == island.width`, `obscuredHeight` matches chosen expanded option.
2. `keepsStandardNotchStyleWhenAuxRectsTouchTopEdge`: regression confirming `DisplayMetrics.macBook` (and this Mac's `1728 × 1117`, `aux = 771.5 × 32`) still resolves to `.notch` with `earRadius = 0 / 6 / 14`.
3. `idleIslandMatchesCutoutRectExactly`: `compactFrame(hasActivities: false) == islandRect` and preserves `topGap > 0` below `display.frame.maxY`.
4. `islandActivitiesWidenSymmetricallyAndClampToAuxBounds`: active wings widen equally left/right around `island.midX`, never exceeding `min(wingWidth, auxLeft.width, auxRight.width)` or `horizontalMargin`.
5. `islandExpandedFrameRespectsClearanceOrEngulfingMode`: asserts exact `maxY` (`island.minY - expandedTopGap` for detached, or `island.maxY` for engulfing), `expandedContent` height clearance, and `canvasFrame.contains(expanded)`.
6. `islandHoverActivationReachesTopEdgeAcrossGap`: pointer at `y == display.frame.maxY` inside `compact.minX...compact.maxX` activates hover even though `compact.maxY < display.frame.maxY`; retention bridges any gap between idle capsule and detached panel.
7. `islandPresentationRoundsAllCornersWithoutEars`: compact idle/active forces `surface == .black`, `hasHighlight == false`, `roundsTopCorners == true`, `earRadius == 0`, `cornerRadius == frame.height / 2`.
8. `handlesDegenerateIslandMetricsSafely`: unequal `auxLeft.maxY`/`auxRight.maxY`, `auxRight.minX <= auxLeft.maxX`, `auxLeft.minX > frame.minX`, `safeAreaTop > 0` with `nil` aux rects, and oversized `topGap >= frame.height` all avoid crashes, NaN, or negative widths/heights.
9. `everyFrameStaysOnItsDisplay`: parameterize existing test to include a synthetic `.island` fixture (including negative-origin multi-display coordinates).

---

## 8. What Could NOT Be Verified

- **No camera-island / PROLED MacBook Pro hardware was available.** Every Mac-side measurement came from `Mac17,8` (`MacBook Pro (16-inch, M5 Pro)` with a Liquid Retina XDR notch display).
- Real `NSScreen.safeAreaInsets`, `auxiliaryTopLeftArea`, and `auxiliaryTopRightArea` values on any camera-island MacBook Pro remain unverified (including whether `auxiliaryTop*Area` encodes vertical inset `topGap`, whether macOS renders a software Dynamic-Island-like capsule around the cutout, and the exact cutout width/height/corner radius in points).
- Behavior on **macOS 26.x** SDK/hardware was not locally inspected (this Mac runs `macOS 27.3.1` with `MacOSX.sdk 27.3`).
- External full-screen menu bar auto-hide and Display Scaling ("More Space" / "Larger Text") effects on hypothetical camera-island auxiliary rects were not tested.
- Private APIs were deliberately **not** probed or inspected, consistent with project policy.
