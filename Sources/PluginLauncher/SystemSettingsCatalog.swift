import Foundation

/// Curated macOS 26/27 System Settings panes with validated `x-apple.systempreferences:` URLs.
public struct SystemSettingPane: Identifiable, Equatable, Hashable, Sendable {
  public let id: String
  public let title: String
  public let section: String
  public let urlString: String
  public let keywords: [String]
  public let systemImage: String

  public var url: URL? {
    SystemSettingsCatalog.validatedURL(from: urlString)
  }

  func asItem() -> LauncherItem {
    LauncherItem(
      id: "setting:\(id)",
      kind: .systemSetting,
      title: title,
      subtitle: L10n.format("System Settings · %@", L10n.string(section)),
      keywords: keywords,
      systemImage: systemImage,
      payload: .systemSetting(urlString: urlString)
    )
  }
}

/// Static offline catalog of macOS 26/27 System Settings extension panes.
public enum SystemSettingsCatalog {
  public static let scheme = "x-apple.systempreferences"

  /// Curated panes using extension bundle identifiers verified on macOS 27.
  public static let panes: [SystemSettingPane] = [
    SystemSettingPane(
      id: "wifi",
      title: "Wi-Fi",
      section: "Connectivity",
      urlString: "x-apple.systempreferences:com.apple.wifi-settings-extension",
      keywords: ["wireless", "internet", "network", "ssid"],
      systemImage: "wifi"
    ),
    SystemSettingPane(
      id: "bluetooth",
      title: "Bluetooth",
      section: "Connectivity",
      urlString: "x-apple.systempreferences:com.apple.BluetoothSettings",
      keywords: ["headphones", "airpods", "mouse", "keyboard", "wireless"],
      systemImage: "dot.radiowaves.left.and.right"
    ),
    SystemSettingPane(
      id: "network",
      title: "Network",
      section: "Connectivity",
      urlString: "x-apple.systempreferences:com.apple.Network-Settings.extension",
      keywords: ["ethernet", "dns", "proxy", "firewall", "ip"],
      systemImage: "network"
    ),
    SystemSettingPane(
      id: "vpn",
      title: "VPN",
      section: "Connectivity",
      urlString:
        "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
      keywords: ["tunnel", "wireguard", "network"],
      systemImage: "lock.shield"
    ),
    SystemSettingPane(
      id: "battery",
      title: "Battery",
      section: "Power",
      urlString: "x-apple.systempreferences:com.apple.Battery-Settings.extension",
      keywords: ["energy", "power", "charging", "low power mode"],
      systemImage: "battery.100percent"
    ),
    SystemSettingPane(
      id: "general",
      title: "General",
      section: "System",
      urlString: "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings",
      keywords: ["system", "mac", "settings"],
      systemImage: "gear"
    ),
    SystemSettingPane(
      id: "about",
      title: "About",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension",
      keywords: ["version", "chip", "serial", "memory", "macos"],
      systemImage: "info.circle"
    ),
    SystemSettingPane(
      id: "software-update",
      title: "Software Update",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
      keywords: ["macos", "upgrade", "patch", "beta"],
      systemImage: "arrow.triangle.2.circlepath"
    ),
    SystemSettingPane(
      id: "storage",
      title: "Storage",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.settings.Storage",
      keywords: ["disk", "space", "ssd", "files", "cleanup"],
      systemImage: "internaldrive"
    ),
    SystemSettingPane(
      id: "airdrop-handoff",
      title: "AirDrop & Handoff",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
      keywords: ["airplay", "continuity", "universal clipboard"],
      systemImage: "airplayaudio"
    ),
    SystemSettingPane(
      id: "login-items",
      title: "Login Items & Extensions",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
      keywords: ["startup", "launch", "background"],
      systemImage: "arrow.right.circle"
    ),
    SystemSettingPane(
      id: "language-region",
      title: "Language & Region",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Localization-Settings.extension",
      keywords: ["locale", "translation", "polish", "english", "date format"],
      systemImage: "globe"
    ),
    SystemSettingPane(
      id: "date-time",
      title: "Date & Time",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
      keywords: ["clock", "timezone", "ntp"],
      systemImage: "clock"
    ),
    SystemSettingPane(
      id: "sharing",
      title: "Sharing",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
      keywords: ["ssh", "screen sharing", "file sharing", "remote login"],
      systemImage: "person.2.wave.2"
    ),
    SystemSettingPane(
      id: "time-machine",
      title: "Time Machine",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension",
      keywords: ["backup", "restore", "snapshot"],
      systemImage: "clock.arrow.circlepath"
    ),
    SystemSettingPane(
      id: "startup-disk",
      title: "Startup Disk",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension",
      keywords: ["boot", "volume"],
      systemImage: "externaldrive"
    ),
    SystemSettingPane(
      id: "transfer-reset",
      title: "Transfer or Reset",
      section: "General",
      urlString: "x-apple.systempreferences:com.apple.Transfer-Reset-Settings.extension",
      keywords: ["erase", "migration", "factory reset"],
      systemImage: "arrow.counterclockwise"
    ),
    SystemSettingPane(
      id: "accessibility",
      title: "Accessibility",
      section: "System",
      urlString: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
      keywords: ["voiceover", "zoom", "contrast", "reduce motion", "captions"],
      systemImage: "accessibility"
    ),
    SystemSettingPane(
      id: "appearance",
      title: "Appearance",
      section: "Interface",
      urlString: "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
      keywords: ["dark mode", "light mode", "accent", "theme"],
      systemImage: "circle.lefthalf.filled"
    ),
    SystemSettingPane(
      id: "control-center",
      title: "Control Center",
      section: "Interface",
      urlString: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
      keywords: ["menu bar", "widgets", "toggles"],
      systemImage: "switch.2"
    ),
    SystemSettingPane(
      id: "desktop-dock",
      title: "Desktop & Dock",
      section: "Interface",
      urlString: "x-apple.systempreferences:com.apple.Desktop-Settings.extension",
      keywords: ["stage manager", "mission control", "hot corners", "windows"],
      systemImage: "dock.rectangle"
    ),
    SystemSettingPane(
      id: "displays",
      title: "Displays",
      section: "Hardware",
      urlString: "x-apple.systempreferences:com.apple.Displays-Settings.extension",
      keywords: ["monitor", "resolution", "brightness", "night shift", "refresh rate"],
      systemImage: "display"
    ),
    SystemSettingPane(
      id: "focus",
      title: "Focus",
      section: "Notifications",
      urlString: "x-apple.systempreferences:com.apple.Focus-Settings.extension",
      keywords: ["do not disturb", "dnd", "modes", "filters"],
      systemImage: "moon.fill"
    ),
    SystemSettingPane(
      id: "notifications",
      title: "Notifications",
      section: "Notifications",
      urlString: "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
      keywords: ["alerts", "banners", "badges"],
      systemImage: "bell.badge"
    ),
    SystemSettingPane(
      id: "sound",
      title: "Sound",
      section: "Hardware",
      urlString: "x-apple.systempreferences:com.apple.Sound-Settings.extension",
      keywords: ["audio", "volume", "microphone", "input", "output", "speakers"],
      systemImage: "speaker.wave.2"
    ),
    SystemSettingPane(
      id: "lock-screen",
      title: "Lock Screen",
      section: "Security",
      urlString: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension",
      keywords: ["screensaver", "sleep", "password"],
      systemImage: "lock"
    ),
    SystemSettingPane(
      id: "privacy-security",
      title: "Privacy & Security",
      section: "Security",
      urlString: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
      keywords: [
        "permissions", "tcc", "camera", "microphone", "accessibility", "files and folders",
        "screen recording", "full disk access",
      ],
      systemImage: "hand.raised"
    ),
    SystemSettingPane(
      id: "touch-id-password",
      title: "Touch ID & Password",
      section: "Security",
      urlString: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension",
      keywords: ["fingerprint", "biometrics", "login password"],
      systemImage: "touchid"
    ),
    SystemSettingPane(
      id: "users-groups",
      title: "Users & Groups",
      section: "Security",
      urlString: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
      keywords: ["accounts", "admin", "guest"],
      systemImage: "person.2"
    ),
    SystemSettingPane(
      id: "wallpaper",
      title: "Wallpaper",
      section: "Interface",
      urlString: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
      keywords: ["background", "screen saver"],
      systemImage: "photo"
    ),
    SystemSettingPane(
      id: "keyboard",
      title: "Keyboard",
      section: "Input",
      urlString: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
      keywords: ["shortcuts", "input sources", "dictation", "key repeat"],
      systemImage: "keyboard"
    ),
    SystemSettingPane(
      id: "trackpad",
      title: "Trackpad",
      section: "Input",
      urlString: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
      keywords: ["gestures", "scroll", "tap to click"],
      systemImage: "rectangle.and.hand.point.up.left"
    ),
    SystemSettingPane(
      id: "mouse",
      title: "Mouse",
      section: "Input",
      urlString: "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
      keywords: ["pointer", "tracking speed", "scroll"],
      systemImage: "computermouse"
    ),
    SystemSettingPane(
      id: "printers-scanners",
      title: "Printers & Scanners",
      section: "Hardware",
      urlString: "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
      keywords: ["print", "scan", "queue"],
      systemImage: "printer"
    ),
    SystemSettingPane(
      id: "spotlight",
      title: "Spotlight",
      section: "Search",
      urlString: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension",
      keywords: ["search", "indexing", "privacy"],
      systemImage: "magnifyingglass"
    ),
    SystemSettingPane(
      id: "siri",
      title: "Apple Intelligence & Siri",
      section: "Search",
      urlString: "x-apple.systempreferences:com.apple.Siri-Settings.extension",
      keywords: ["assistant", "voice", "intelligence"],
      systemImage: "sparkles"
    ),
    SystemSettingPane(
      id: "screen-time",
      title: "Screen Time",
      section: "Notifications",
      urlString: "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension",
      keywords: ["downtime", "app limits"],
      systemImage: "hourglass"
    ),
    SystemSettingPane(
      id: "apple-account",
      title: "Apple Account",
      section: "Accounts",
      urlString: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings",
      keywords: ["icloud", "apple id", "sign in"],
      systemImage: "person.crop.circle"
    ),
    SystemSettingPane(
      id: "family",
      title: "Family",
      section: "Accounts",
      urlString: "x-apple.systempreferences:com.apple.Family-Settings.extension",
      keywords: ["family sharing", "subscriptions"],
      systemImage: "figure.2.and.child.holdinghands"
    ),
    SystemSettingPane(
      id: "wallet",
      title: "Wallet & Apple Pay",
      section: "Accounts",
      urlString: "x-apple.systempreferences:com.apple.WalletSettingsExtension",
      keywords: ["cards", "payment"],
      systemImage: "creditcard"
    ),
  ]

  public static let knownURLStrings: Set<String> = Set(panes.map(\.urlString))

  /// Validates that `raw` is a well-formed `x-apple.systempreferences:<pane-id>[?<anchor>]` URL
  /// with no host, credentials, port, fragment, traversal, or unexpected characters.
  public static func validatedURL(from raw: String) -> URL? {
    guard !raw.isEmpty,
      raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }),
      let components = URLComponents(string: raw),
      components.scheme?.lowercased() == scheme,
      components.host == nil || components.host?.isEmpty == true,
      components.user == nil,
      components.password == nil,
      components.port == nil,
      components.fragment == nil
    else {
      return nil
    }
    let path = components.path
    guard !path.isEmpty,
      !path.contains(".."),
      !path.contains("/"),
      path.unicodeScalars.allSatisfy(isAllowedPathScalar)
    else {
      return nil
    }
    if let query = components.query {
      guard !query.isEmpty, query.unicodeScalars.allSatisfy(isAllowedQueryScalar) else {
        return nil
      }
    }
    return components.url
  }

  /// Returns `true` only when `raw` passes syntax validation and matches the curated catalog.
  public static func isKnownPaneURL(_ raw: String) -> Bool {
    validatedURL(from: raw) != nil && knownURLStrings.contains(raw)
  }

  static var asItems: [LauncherItem] {
    panes.map { $0.asItem() }
  }

  private static func isAllowedPathScalar(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (v >= 0x30 && v <= 0x39)
      || (v >= 0x41 && v <= 0x5A)
      || (v >= 0x61 && v <= 0x7A)
      || scalar == "." || scalar == "-" || scalar == "_"
  }

  private static func isAllowedQueryScalar(_ scalar: Unicode.Scalar) -> Bool {
    isAllowedPathScalar(scalar) || scalar == "=" || scalar == "&"
  }
}
