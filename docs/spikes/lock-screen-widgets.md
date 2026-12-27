# Technical Spike: Lock Screen Widgets on macOS 26 / 27 (`#42`, `PLG-COMM-05`)

- **Issue:** `#42` — `[PLG-COMM-05] PluginLockScreen (Spike / High-Risk)`
- **Date:** 2026-12-27
- **Status:** Complete — **Decision: No-Go** (defer / won't-build via public APIs)
- **Measured Environment:**
  - OS: `macOS 27.3.1` (`BuildVersion 26C91`), `arm64` (Apple Silicon)
  - Toolchain: `Xcode 27.3` (`Build version 27C47`), `Apple Swift 6.4.4` (`swiftlang-6.4.4.3.6`)
  - SDK: `MacOSX.sdk 27.3` (`26C57`) at `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk`
  - Project deployment target: `platforms: [.macOS(.v26)]` (`Package.swift`)

---

## 1. Executive Summary & Verdict

### Verdict: **NO-GO** for Lock Screen overlay widgets on macOS 26 / 27

There is **no public, supported macOS 26 or macOS 27 API** that permits a third-party app (or an SPM plugin module inside Notch Hub) to render interactive or glanceable widgets over the macOS Lock Screen without relying on private WindowServer/SkyLight APIs or weakening System Integrity Protection (SIP).

Under Notch Hub's hard constraints (`BACKLOG.md` E6 decision rule, `docs/prompts/common.md`, and issue `#42`):
- **No private APIs** (no SkyLight / private `CGSSetWindowLevel` / private space flags).
- **No SIP weakening** or tampering with `loginwindow` / `ScreenSaverEngine`.
- **No misleading or dummy `PluginLockScreen` module** that cannot actually appear on the locked screen.

**Recommendation:**
1. Close `#42` as **deferred / won't-build via public APIs**.
2. Do **not** create `Sources/PluginLockScreen/` and do **not** register anything in `Sources/NotchHubApp/BuiltInPlugins.swift` or `Package.swift`.
3. Continue using safe lock/unlock lifecycle observers (as already done in `PluginEyeBreak` and `PluginCleaningLock`) to pause/resume timers, alerts, and overlays cleanly.
4. Track the **separate** macOS 27.3 SDK addition of `ActivityKit` / `WidgetKit.ActivityConfiguration` (Section 4.2) as a potential future issue for **Menu Bar / Notification Center** Live Activities only — not Lock Screen overlay widgets — once Notch Hub considers raising its deployment target above macOS 26.0 and adding a `.appex` Widget Extension target.

---

## 2. Empirical SDK Measurements (`MacOSX.sdk 27.3`)

All constants below were read directly from this Mac's `MacOSX.sdk 27.3` headers and verified at runtime using a temporary read-only Swift script in `/tmp` (deleted after measurement). No visible windows were opened, no screen lock was triggered, and no private frameworks or symbols were loaded.

### 2.1 `AppKit` — `NSWindow.Level` (`AppKit/NSWindow.h`)

| Swift constant | Objective-C constant | Backing CoreGraphics constant | Measured `rawValue` | Notes |
| --- | --- | --- | ---: | --- |
| `.normal` | `NSNormalWindowLevel` | `kCGNormalWindowLevel` | `0` | Standard app windows |
| `.floating` | `NSFloatingWindowLevel` | `kCGFloatingWindowLevel` | `3` | Floating panels (e.g., `QuickAddPanel`, `MiniPlayerPanel`) |
| `.submenu` | `NSSubmenuWindowLevel` | `kCGTornOffMenuWindowLevel` | `3` | Submenu alias |
| `.tornOffMenu` | `NSTornOffMenuWindowLevel` | `kCGTornOffMenuWindowLevel` | `3` | Torn-off menu |
| `.modalPanel` | `NSModalPanelWindowLevel` | `kCGModalPanelWindowLevel` | `8` | Modal panels |
| *(deprecated)* | `NSDockWindowLevel` | `kCGDockWindowLevel` | `20` | Deprecated in macOS 10.13 (`NSWindow.h:1073`) |
| `.mainMenu` | `NSMainMenuWindowLevel` | `kCGMainMenuWindowLevel` | `24` | Menu bar |
| `.statusBar` | `NSStatusWindowLevel` | `kCGStatusWindowLevel` | `25` | Status items; used by `NotchPanel` |
| `.popUpMenu` | `NSPopUpMenuWindowLevel` | `kCGPopUpMenuWindowLevel` | `101` | Pop-up menus |
| `.screenSaver` | `NSScreenSaverWindowLevel` | `kCGScreenSaverWindowLevel` | `1000` | Highest named `NSWindow.Level`; used by `PluginCleaningLock` while unlocked |

### 2.2 `CoreGraphics` — `CGWindowLevelForKey(_:)` (`CoreGraphics/CGWindowLevel.h`)

| `CGWindowLevelKey` | Enum `rawValue` | `CGWindowLevelForKey` | Purpose |
| --- | ---: | ---: | --- |
| `kCGBaseWindowLevelKey` | `0` | `-2147483648` | `INT32_MIN` |
| `kCGMinimumWindowLevelKey` | `1` | `-2147483643` | `kCGBaseWindowLevel + 5` |
| `kCGDesktopWindowLevelKey` | `2` | `-2147483623` | Desktop wallpaper layer |
| `kCGBackstopMenuLevelKey` | `3` | `-20` | Backstop behind normal windows |
| `kCGNormalWindowLevelKey` | `4` | `0` | Normal windows |
| `kCGFloatingWindowLevelKey` | `5` | `3` | Floating windows |
| `kCGTornOffMenuWindowLevelKey` | `6` | `3` | Torn-off menus |
| `kCGDockWindowLevelKey` | `7` | `20` | Dock |
| `kCGMainMenuWindowLevelKey` | `8` | `24` | Main menu bar |
| `kCGStatusWindowLevelKey` | `9` | `25` | Status bar items |
| `kCGModalPanelWindowLevelKey` | `10` | `8` | Modal panels |
| `kCGPopUpMenuWindowLevelKey` | `11` | `101` | Pop-up menus |
| `kCGDraggingWindowLevelKey` | `12` | `500` | Dragging session images |
| `kCGScreenSaverWindowLevelKey` | `13` | `1000` | Screen saver layer |
| `kCGMaximumWindowLevelKey` | `14` | `2147483631` | `INT32_MAX - 16` |
| `kCGOverlayWindowLevelKey` | `15` | `102` | Overlay layer |
| `kCGHelpWindowLevelKey` | `16` | `200` | Help tags |
| `kCGUtilityWindowLevelKey` | `17` | `19` | Utility windows |
| `kCGDesktopIconWindowLevelKey` | `18` | `-2147483603` | Desktop icons (`desktop + 20`) |
| `kCGCursorWindowLevelKey` | `19` | `2147483630` | Cursor (`maximum - 1`) |
| `kCGAssistiveTechHighWindowLevelKey` | `20` | `1500` | High assistive-tech overlays |

Reserved ranges explicitly defined in `CGWindowLevel.h`:
- `kCGNumReservedBaseWindowLevels = 5` (`-2147483648` … `-2147483644`)
- `kCGNumReservedWindowLevels = 16` (`2147483632` … `2147483647`, reserved by Apple for internal use above `kCGMaximumWindowLevel`)

### 2.3 Header Audit for Lock Screen / `loginwindow` Window APIs

- Case-insensitive search across all headers in `AppKit.framework/Headers/` for `lockScreen`, `loginwindow`, `secureDesktop`, `aboveLock`, `overLock`, and `screenLock` returned **zero matches**.
- `NSWindow.CollectionBehavior` (`NSWindow.h:128–150`) only provides space/full-screen/cycling behaviors (`.canJoinAllSpaces`, `.moveToActiveSpace`, `.managed`, `.transient`, `.stationary`, `.participatesInCycle`, `.ignoresCycle`, `.fullScreenPrimary`, `.fullScreenAuxiliary`, `.fullScreenNone`, `.fullScreenAllowsTiling`, `.fullScreenDisallowsTiling`, `.primary`, `.auxiliary`, `.canJoinAllApplications`). None opt a window into the Lock Screen.
- `NSWindow.SharingType` (`NSWindow.h:86–89`) exposes only `NSWindowSharingNone = 0` and `NSWindowSharingReadOnly = 1` (`NSWindowSharingReadWrite` is deprecated since macOS 15.0). This controls screen-capture visibility, not Lock Screen presentation.
- Both system components exist as privileged CoreServices bundles on this Mac:
  - `/System/Library/CoreServices/loginwindow.app`
  - `/System/Library/CoreServices/ScreenSaverEngine.app`

### 2.4 `CGSessionCopyCurrentDictionary()` (`CoreGraphics/CGSession.h`)

Publicly declared keys in `CGSession.h`:
- `kCGSessionUserIDKey` (`"kCGSSessionUserIDKey"`)
- `kCGSessionUserNameKey` (`"kCGSSessionUserNameKey"`)
- `kCGSessionConsoleSetKey` (`"kCGSSessionConsoleSetKey"`)
- `kCGSessionOnConsoleKey` (`"kCGSSessionOnConsoleKey"`)
- `kCGSessionLoginDoneKey` (`"kCGSessionLoginDoneKey"`)

Publicly declared `notify_post` names in `CGSession.h`:
- `kCGNotifyGUIConsoleSessionChanged` (`"com.apple.coregraphics.GUIConsoleSessionChanged"`)
- `kCGNotifyGUISessionUserChanged` (`"com.apple.coregraphics.GUISessionUserChanged"`)

Runtime keys returned by `CGSessionCopyCurrentDictionary()` on the active unlocked console session (values redacted where identifying):
- `CGSSessionUniqueSessionUUID` *(redacted)*
- `kCGSSessionAuditIDKey` *(redacted)*
- `kCGSSessionGroupIDKey` *(redacted)*
- `kCGSSessionLoginwindowSafeLogin = 0`
- `kCGSSessionOnConsoleKey = 1`
- `kCGSSessionSystemSafeBoot = 0`
- `kCGSSessionUserIDKey` *(redacted)*
- `kCGSSessionUserNameKey` *(redacted)*
- `kCGSessionLoginDoneKey = 1`
- `kCGSessionLongUserNameKey` *(redacted)*
- `kSCSecuritySessionID` *(redacted)*

**Header discrepancy note:** `CGSSessionScreenIsLocked` / `kCGSSessionScreenIsLocked` is **not** declared anywhere in `CoreGraphics/Headers/` on `MacOSX.sdk 27.3`, nor are `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` declared as typed constants in `AppKit/Headers/` or `Foundation/Headers/`.

---

## 3. Security & Session-Isolation Architecture on Apple Silicon macOS 26 / 27

macOS treats the Lock Screen as a **security boundary** protecting authentication credentials (password and Touch ID prompts), not as a third-party widget canvas:

1. **System-owned lock surface (`loginwindow`):** When the user locks the screen (Control+Command+Q, lid close, idle lock, or Fast User Switching), `loginwindow` takes ownership of the visible authentication UI and restricts event/window presentation so ordinary user-session windows cannot overlay or spoof the password prompt.
2. **Why window levels do not bypass Lock Screen isolation:**
   - Setting `NSWindow.level` to `.statusBar` (`25`, used by `Sources/NotchCore/macOS/NotchPanel.swift:24`) or `.screenSaver` (`1000`, used by `Sources/PluginCleaningLock/macOS/SystemCleaningLockGuard.swift:380`) only orders windows relative to other windows within the user's normal desktop session.
   - Higher public levels (`kCGAssistiveTechHighWindowLevel = 1500` or `kCGMaximumWindowLevel = 2147483631`) still belong to the user session and do **not** grant a third-party `NSPanel` permission to appear above `loginwindow`'s secure Lock Screen surface.
   - The top 16 levels (`2147483632` … `2147483647`) are explicitly reserved by Apple (`kCGNumReservedWindowLevels = 16`).
   - Even if an unlocked overlay briefly sits at `.screenSaver`, `loginwindow` isolates the screen upon lock; Notch Hub's own `PluginCleaningLock` intentionally tears down its `.screenSaver` overlay when `com.apple.screenIsLocked` or `NSWorkspace.sessionDidResignActiveNotification` fires so it can never interfere with unlocking.
3. **Why `ScreenSaver.framework` is not a viable workaround:**
   - `ScreenSaver/ScreenSaverView.h` exposes an abstract `NSView` subclass (`initWithFrame:isPreview:`, `drawRect:`, `animateOneFrame`, `performGammaFade`) loaded inside a system-managed `ScreenSaverEngine` bundle.
   - It is designed for passive visual screen savers, requires user selection in System Settings › Screen Saver (replacing the user's chosen screen saver), cannot render persistent interactive widgets on top of the active Lock Screen authentication UI, and breaks down when the display sleeps or the user unlocks immediately with Touch ID.

---

## 4. `WidgetKit` & `ActivityKit` Boundaries in `MacOSX.sdk 27.3`

Inspected directly in `WidgetKit.swiftmodule/arm64e-apple-macos.swiftinterface` and `ActivityKit.swiftmodule/arm64e-apple-macos.swiftinterface`:

### 4.1 `WidgetKit` Lock Screen Surfaces Remain Unavailable on macOS

| API | macOS availability in `MacOSX.sdk 27.3` | Notes |
| --- | --- | --- |
| `WidgetFamily.systemSmall` / `.systemMedium` / `.systemLarge` | `macOS 11.0+` | Desktop & Notification Center only |
| `WidgetFamily.systemExtraLarge` | `macOS 14.0+` | Desktop & Notification Center only |
| `WidgetFamily.systemExtraLargePortrait` | `macOS 27.0+` | Desktop & Notification Center only |
| `WidgetFamily.accessoryCorner` | **`@available(macOS, unavailable)`** | watchOS only |
| `WidgetFamily.accessoryCircular` | **`@available(macOS, unavailable)`** | iOS / watchOS / visionOS only |
| `WidgetFamily.accessoryRectangular` | **`@available(macOS, unavailable)`** | iOS / watchOS / visionOS only |
| `WidgetFamily.accessoryInline` | **`@available(macOS, unavailable)`** | iOS / watchOS only |
| `WidgetLocation` (incl. `.lockScreen`, `.standBy`, `.homeScreen`, `.iPhoneWidgetsOnMac`, `.watchFace`, `.smartStack`, `.carPlay`) | **`@available(macOS, unavailable)`** | No `.lockScreen` widget location on macOS |
| `WidgetConfiguration.disfavoredLocations(_:for:)` | **`@available(macOS, unavailable)`** | Unavailable on macOS |

### 4.2 Notable macOS 27.3 SDK Finding: `ActivityKit` / Live Activities

In `MacOSX.sdk 27.3`, Apple **introduced** `ActivityKit` and `WidgetKit.ActivityConfiguration` on macOS:
- `ActivityAttributes`, `Activity<Attributes>`, `ActivityContent`, `ActivityState`, `AlertConfiguration`, `ActivityUIDismissalPolicy`, `ActivityAuthorizationInfo`: `@available(iOS 16.1, macOS 27.3, macCatalyst 27.3, *)` (with `ActivityContent` / `stale` / `contentUpdates` at `iOS 16.2, macOS 27.3`).
- `WidgetKit.ActivityConfiguration`: `@available(iOS 16.1, macOS 27.3, macCatalyst 27.3, *)`.
- `WidgetKit.ActivityFamily` & `supplementalActivityFamilies(_:)`: `@available(iOS 18.0, macOS 27.3, macCatalyst 27.3, *)`.

**Why this does NOT turn `#42` into a Go:**
1. **No Lock Screen placement API:** Searching `ActivityKit.swiftinterface` for `lock`, `screen`, `menuBar`, `island`, `desktop`, and `login` yields **zero matches**. On macOS 27.3, native Live Activities are surfaced via the **Menu Bar / Notification Center** (and Continuity/iPhone Mirroring), not as third-party interactive widget panels over the macOS Lock Screen.
2. **Deployment target mismatch:** Notch Hub targets `platforms: [.macOS(.v26)]` (`Package.swift:54`) and forbids `#available` fallback hacks under project conventions (`docs/prompts/common.md`). `ActivityKit` is unavailable on macOS 26.0–27.2.
3. **Packaging architecture:** `ActivityKit` + `ActivityConfiguration` require a signed Widget Extension (`.appex`) target with App Group IPC, not a standalone SwiftPM `Sources/Plugin*` target.

If Notch Hub later raises its minimum OS target to macOS 27.3+ (or ships an optional `.appex` extension), mirroring Notch Hub's internal `LiveActivity` items into macOS Menu Bar Live Activities via `ActivityKit` would be a clean, separate feature issue.

---

## 5. Public-API Alternatives That Work Safely Today

| Capability | API / Mechanism | Header status | Already used in Notch Hub? |
| --- | --- | --- | --- |
| Sleep / wake detection | `NSWorkspace.willSleepNotification`, `.didWakeNotification`, `.screensDidSleepNotification`, `.screensDidWakeNotification` | Public (`AppKit/NSWorkspace.h:322–326`) | Yes (`PluginEyeBreak`, `PluginCleaningLock`) |
| Console session switch | `NSWorkspace.sessionDidResignActiveNotification`, `.sessionDidBecomeActiveNotification` | Public (`AppKit/NSWorkspace.h:329–330`) | Yes (`PluginCleaningLock`) |
| Screen lock / unlock events | `DistributedNotificationCenter`: `"com.apple.screenIsLocked"`, `"com.apple.screenIsUnlocked"` | Widely used runtime notifications; **not** typed constants in SDK headers | Yes (`PluginEyeBreak`, `PluginCleaningLock`) |
| Current session metadata | `CGSessionCopyCurrentDictionary()` (`kCGSessionOnConsoleKey`, `kCGSessionLoginDoneKey`, etc.) | Public (`CoreGraphics/CGSession.h`) | No (available if needed) |
| Desktop / Notification Center widgets | `WidgetKit` (`systemSmall`–`systemExtraLargePortrait`) in a separate `.appex` | Public (`macOS 11.0+` / `27.0+`) | No (not Lock Screen) |
| Native macOS Live Activities | `ActivityKit` + `ActivityConfiguration` | Public (`macOS 27.3+` only) | No (separate future evaluation) |

**Safe patterns for Notch Hub:**
- Pause break timers, stop overlays, release camera/audio capture, and suppress transient prompts on lock (`com.apple.screenIsLocked` + `NSWorkspace.sessionDidResignActiveNotification` + `NSWorkspace.willSleepNotification`).
- Preserve in-memory session state cleanly across lock/unlock and refresh views immediately when unlocked (`com.apple.screenIsUnlocked` / `NSWorkspace.didWakeNotification`).
- Keep `Plugin*` modules strictly free of screen-lock overlay hacks.

---

## 6. Rejected Approaches (Private APIs & SIP Weakening)

| Approach | Why rejected | Risk profile |
| --- | --- | --- |
| Private SkyLight / WindowServer calls (e.g., private `CGSSetWindowLevel`, private space creation/tagging, privileged CGS connections) | Violates Notch Hub's hard rule (zero private APIs); undocumented across macOS 26/27 | Breaks silently or crashes on OS updates; cannot be reliably tested in CI; undermines trust with security-conscious users |
| Injecting into `loginwindow` / `ScreenSaverEngine` or weakening SIP (`csrutil disable`) | Violates OS security boundary and project policy | Disables platform protections globally; exposes credentials/Touch ID flow to spoofing or overlay attacks; completely unsuitable for an open-source utility |
| Abusing Accessibility (`AXUIElement`) or Event Taps over the Lock Screen | Not designed for rendering Lock Screen widgets; TCC permissions do not bypass `loginwindow` | Fragile, invasive permission prompt, and blocked by secure desktop isolation |

---

## 7. Follow-Up & Re-evaluation Triggers

- **Immediate action for `#42`:** Close as **deferred / won't-build via public APIs**. No production code, no `BuiltInPlugins.swift` registration, no permissions requested.
- **Re-open / supersede `#42` only if:**
  1. Apple ships a public macOS Lock Screen widget API (e.g., `WidgetLocation.lockScreen` and `accessory*` families enabled on macOS), **or**
  2. Apple exposes a documented, sandbox-safe Lock Screen Live Activity / notch extension API that works across supported Notch Hub macOS versions.
- **Optional separate issue:** Evaluate native `ActivityKit` Live Activities (Menu Bar / Notification Center) once Notch Hub evaluates macOS 27.3+ adoption and Widget Extension (`.appex`) packaging.

---

## 8. What Could NOT Be Verified

- No live screen lock / unlock transition was executed (per spike safety rules — the user's real session was never locked and no fullscreen or elevated-level windows were created).
- Behavior on **macOS 26.x** hardware/SDK was not empirically tested locally (this machine runs `macOS 27.3.1` with `MacOSX.sdk 27.3`).
- External display / clamshell / Fast User Switching / FileVault pre-boot lock screen behaviors were not exercised.
- `ActivityKit` runtime behavior in a signed `.appex` Widget Extension on macOS 27.3 (including exact appearance on the Menu Bar vs Lock Screen during an active session) was not tested because Notch Hub is currently SwiftPM-only (`platforms: [.macOS(.v26)]`).
