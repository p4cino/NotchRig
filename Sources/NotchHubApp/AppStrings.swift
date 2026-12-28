import Foundation

/// Looks up the user-facing text of the app in its String Catalog
/// (`Resources/Localizable.xcstrings`).
///
/// A key is the English text itself, so a key missing from the catalog reads as English.
enum AppStrings {
  /// The localized text for `key`.
  static func string(_ key: String) -> String {
    resourceBundle.localizedString(forKey: key, value: key, table: nil)
  }

  /// The localized text for `key` with its `printf` placeholders filled by `arguments`.
  static func format(_ key: String, _ arguments: any CVarArg...) -> String {
    String(format: string(key), locale: Locale.current, arguments: arguments)
  }

  /// SwiftPM's generated `Bundle.module` only looks next to the app bundle and at the build path
  /// of the machine that built it. A packaged app keeps its resource bundles in
  /// `Contents/Resources`, so that is searched first.
  private static let resourceBundle: Bundle = {
    let name = "NotchHub_NotchHubApp.bundle"
    if let url = Bundle.main.resourceURL?.appending(path: name, directoryHint: .isDirectory),
      let bundle = Bundle(url: url)
    {
      return bundle
    }
    return Bundle.module
  }()
}
