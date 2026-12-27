# Spike: Notification Mirroring & Inline Replies (`PLG-COMM-02` / `PLG-COMM-02b`)

- **Issue:** [#39](https://github.com/p4cino/cmw-ai-apple/issues/39)
- **Status:** Completed — Go/No-Go decisions recorded below
- **Environment verified:** macOS `27.3.1` (`26C91`, `arm64`), `MacOSX27.3.sdk`
- **Hard policy (`BACKLOG.md` E6 decision rule):** Features requiring private APIs or Full Disk Access do not enter the default plugin set. No fragile Accessibility hacks are shipped silently.

---

## 1. Public API Boundaries for Third-Party Notification Mirroring

Inspected the public notification frameworks shipped in `MacOSX27.3.sdk`:

- `UserNotifications.framework`
- `NotificationCenter.framework`
- `UserNotificationsUI.framework`
- `_UserNotifications_AppIntents.framework` (App Intents bridge only)

### Findings

1. **`UNUserNotificationCenter` is strictly app-scoped.**
   - `UNUserNotificationCenter.current()` only accesses the calling application's own notification requests and responses.
   - `getDeliveredNotifications(completionHandler:)` returns only notifications delivered by *Notch Hub itself* — never notifications from other apps.
   - `removeDeliveredNotifications(withIdentifiers:)` and `delegate` (`userNotificationCenter(_:willPresent:withCompletionHandler:)`, `userNotificationCenter(_:didReceive:withCompletionHandler:)`) likewise apply solely to the host app's own notifications.
2. **`NotificationCenter.framework` exposes no read API for banners or alerts.**
   - Public headers contain only legacy widget protocols (`NCWidgetController`, `NCWidgetProviding`, `NCWidgetListViewController`, `NCWidgetSearchViewController`). There is no API to enumerate, observe, or subscribe to third-party app notifications.
3. **`UserNotificationsUI.framework` exposes only `UNNotificationContentExtension`.**
   - This lets an app customize the UI of its *own* notification categories; it does not intercept notifications owned by other apps.
4. **`NSUserNotificationCenter` is deprecated and app-scoped.**
   - Deprecated in macOS 11.0 (`API_DEPRECATED("All NSUserNotifications API should be replaced with UserNotifications.frameworks API", macos(10.8, 11.0))`) and likewise restricted to the owning app.
5. **No documented distributed notification or entitlement exists for general notification mirroring.**
   - There is no public entitlement available to third-party open-source macOS apps to read arbitrary Notification Center content.

### Why Alternative Unsanctioned Workarounds Are Rejected

| Approach | Permission / Risk | Stability | Policy Verdict |
| --- | --- | --- | --- |
| Reading Notification Center's private SQLite store (`com.apple.notificationcenter` / group container DB) | **Full Disk Access** + undocumented private schema | Breaks on minor macOS updates; schema changes silently | **Prohibited** (violates E6 rule; private DB + FDA) |
| Scraping `NotificationCenter.app` UI via Accessibility (`AXObserver` / `AXUIElement`) | **Accessibility (TCC)** — grants full UI control & keystroke/text read access across *all* apps | Extremely fragile: depends on private SwiftUI/AppKit view hierarchy, localized labels, banner animations, and macOS 26/27 redesigns; high maintenance burden and silent breakage | **Excluded from default plugins** (high TCC blast radius + fragility) |
| Private WindowServer / `SkyLight` / `NC` XPC services | Private APIs, SIP/entitlement restrictions | Breaks across releases; incompatible with hardened runtime / App Review / open-source safety goals | **Prohibited** |

---

## 2. Spike `PLG-COMM-02b`: Inline Replies (iMessage, WhatsApp, Slack)

Evaluated what **public, documented, non-private APIs** allow on macOS 26/27 for reading an incoming message and dispatching an inline reply from the notch.

### Summary of Platform Mechanics

- `UNTextInputNotificationResponse` is delivered exclusively to the owning app's `UNUserNotificationCenterDelegate`. A third-party utility cannot synthesize a `UNTextInputNotificationResponse` for another app's notification.
- Any inline reply feature must therefore use the target app's own public automation, URL scheme, or Web/OAuth API.

### Per-App Analysis

#### iMessage (`Messages.app`)
- **Directly verified locally:** inspected `sdef /System/Applications/Messages.app` on macOS `27.3.1`.
- **What the public AppleScript dictionary exposes:**
  - Outbound command: `send <text|file> to <participant|chat>`.
  - Read-only metadata objects: `account` (`id`, `description`, `enabled`, `connection status`, `service type`), `participant`/`buddy` (`id`, `name`, `handle`, `first/last/full name`), `chat` (`id`, `name`, `account`, `participants`), and `file transfer` metadata.
  - Service types listed: `SMS`, `iMessage`, `RCS`.
- **What it does NOT expose:**
  - Incoming message text, message history, unread counts, or notification events.
  - There is no AppleScript event or public callback when a new message arrives.
- **Permissions required:**
  - Sending via `Messages.app` requires **Automation** TCC permission (`com.apple.MobileSMS`).
  - Reading incoming messages requires **Full Disk Access** to read the private `~/Library/Messages/chat.db` SQLite database, which violates the E6 decision rule.
- **Feasibility for inline reply:** **No-Go** for paired read+reply. (A separate, narrow *outbound-only quick send* to a chosen participant/chat would be technically possible via Automation TCC, but does not solve notification mirroring or inline replies.)

#### WhatsApp
- **Local note:** `WhatsApp.app` is not installed on this machine (`/Applications/WhatsApp.app` absent), so its local `.sdef` could not be inspected.
- **Public interfaces documented by Meta/WhatsApp:**
  - URL schemes (`whatsapp://send?phone=...&text=...` and `https://wa.me/...`) only open the WhatsApp composer with prefilled text; they do not send silently and do not expose incoming messages or thread IDs.
  - WhatsApp Business Cloud API targets registered business phone numbers, not personal consumer desktop accounts.
  - No public macOS AppleScript/App Intents read or reply API exists for personal WhatsApp chats.
- **Feasibility for inline reply:** **No-Go** via public APIs.

#### Slack
- **Local note:** `Slack.app` is not installed on this machine (`/Applications/Slack.app` absent), so no local `.sdef` inspection was performed.
- **Public interfaces documented by Slack:**
  - URL schemes (`slack://channel?...`) are navigation-only and cannot post replies or read messages.
  - **Slack Web API & Socket Mode** (public HTTPS/WebSocket APIs with user/bot OAuth tokens) *do* support reading mentions/threads (`conversations.history`, `conversations.replies`) and posting replies (`chat.postMessage` with `thread_ts`).
  - Requires explicit user setup (Slack app/OAuth token stored in Keychain via `PluginKeychain`) and sends traffic to `slack.com`, so it must be opt-in and clearly disclosed rather than bundled into zero-permission `PluginNotifications`.
- **Feasibility for inline reply:**
  - Via Notification Center mirroring: **No-Go**.
  - Via Slack Web API + Keychain token (separate plugin, tracked as `PLG-COM-03` in `BACKLOG.md`): **Go** as a dedicated future module.

---

## 3. Go / No-Go Verdict

| Capability | Verdict | Rationale |
| --- | --- | --- |
| Local / ingestor-fed `PluginNotifications` queue, per-app allow/deny filter, Focus awareness, and optional transient Live Activity | **GO** | Zero private APIs, zero unsolicited permissions, clean `NotificationIngestor` seam for future safe sources (`PLG-COM-01` local API/CLI, `PLG-COM-03` Slack). Safe to ship with `isEnabledByDefault = true`. |
| Third-party notification mirroring via Notification Center DB | **NO-GO** | Requires Full Disk Access and undocumented private schema; violates E6 rule. |
| Third-party notification mirroring via Accessibility scraping | **NO-GO** (default plugins) | High TCC blast radius, brittle across macOS updates, unmaintainable silent breakage. Revisit only if explicitly requested as a separate opt-in community/experimental plugin after a dedicated security review. |
| Inline reply — iMessage (read + reply) | **NO-GO** | `Messages.app` `sdef` only supports outbound `send` (Automation TCC); reading incoming messages requires Full Disk Access against `chat.db`. |
| Inline reply — WhatsApp | **NO-GO** | No public read/reply API for personal accounts; URL scheme only opens the composer. |
| Inline reply — Slack (via Notification Center) | **NO-GO** | Same macOS public-API boundary as all third-party notifications. |
| Slack mentions & thread replies (via Slack Web API + Keychain) | **GO (separate plugin `PLG-COM-03`)** | Official, stable public API; requires user-configured OAuth token in Keychain and belongs in its own opt-in plugin rather than `PluginNotifications`. |

---

## 4. What `PluginNotifications` Ships Now

1. **Zero-permission, zero-private-API SPM module** (`Sources/PluginNotifications/`, category `.communication`, `isEnabledByDefault = true`).
2. **Pure Swift core (Linux-compatible):**
   - `NotificationItem`: sanitized, length-capped notification model.
   - `NotificationFilterPolicy`: `.all` / `.allowList` / `.denyList` with lowercased, trimmed bundle ID matching persisted via `KeyValueStore`.
   - `NotificationQueue`: bounded, deduplicated, newest-first queue with dismiss, dismiss-all, mark-read, mark-all-read, and unread count.
   - `NotificationIngestor`: public protocol with safe `NoOpNotificationIngestor` default (no fake feed, no background polling, no Accessibility prompt).
   - Focus-aware suppression hook plus `.communication` manifest category so `NotchCore`'s `FocusFilterPolicy` automatically hides tabs and non-critical Live Activities when filtered.
   - Optional transient Live Activity for the newest unread notification, auto-expiring via an injectable `NotificationClock` with a single sleeping task (zero idle polling).
   - Command Palette actions (`Dismiss All Notifications`, `Mark All Notifications Read`) registered at `start()` and removed synchronously in `stop()`.
3. **Honest macOS UI** (`NotificationsView`, `NotificationsSettingsView`):
   - Empty state explicitly explains that macOS provides no public API to read third-party app notifications and requests no Accessibility permission.
   - Settings expose per-app filter mode and bundle ID list, queue capacity, optional Live Activity toggle and duration, and the same public-API disclosure.

## 5. Future Safe Extension Points

- **`PLG-COM-01` (Local Unix Socket / CLI API):** Attach an opt-in local ingestor conforming to `NotificationIngestor` so scripts, CI hooks, and developer tools can push notifications into the queue cleanly.
- **`PLG-COM-03` (Slack Plugin):** Implement Slack mentions and thread replies using the official Slack Web API with user tokens stored in `PluginKeychain`, optionally forwarding items to `PluginNotifications`.
- **Verification note:** `WhatsApp.app` and `Slack.app` were not installed in `/Applications` during this spike; findings for those apps rely on documented public interfaces rather than local `.sdef` inspection.
