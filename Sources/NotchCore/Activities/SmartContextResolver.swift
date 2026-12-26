import NotchPluginSDK

/// Infers the Smart Context from the frontmost app. Needs no permission and stores nothing.
public enum SmartContextResolver {
  private static let contextsByBundlePrefix: [(prefix: String, context: SmartContext)] = [
    ("com.apple.dt.xcode", .development),
    ("com.apple.terminal", .development),
    ("com.github.wez.wezterm", .development),
    ("com.google.antigravity", .development),
    ("com.googlecode.iterm2", .development),
    ("com.jetbrains.", .development),
    ("com.microsoft.vscode", .development),
    ("com.mitchellh.ghostty", .development),
    ("com.todesktop.230313mzl4w4u92", .development),  // Cursor
    ("dev.warp.", .development),
    ("dev.zed.", .development),
    ("com.apple.facetime", .meeting),
    ("com.cisco.webexmeetingsapp", .meeting),
    ("com.microsoft.teams", .meeting),
    ("us.zoom.", .meeting),
    ("com.apple.music", .media),
    ("com.apple.podcasts", .media),
    ("com.apple.tv", .media),
    ("com.spotify.client", .media),
  ]

  public static func context(forBundleIdentifier bundleIdentifier: String?) -> SmartContext? {
    guard let bundleIdentifier = bundleIdentifier?.lowercased() else { return nil }
    return contextsByBundlePrefix.first { bundleIdentifier.hasPrefix($0.prefix) }?.context
  }
}
