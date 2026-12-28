import Foundation

/// Looks up the user-facing text of the core in its String Catalog
/// (`Resources/Localizable.xcstrings`).
///
/// A key is the English text itself, with `printf` placeholders (`%@`, `%lld`) for the values
/// that vary. A key missing from the catalog, or any platform without the compiled catalog (the
/// Linux build), therefore reads as English, which is the text the code always had.
public enum NotchStrings {
  /// The localized text for `key`.
  public static func string(_ key: String) -> String {
    #if os(macOS)
      resourceBundle.localizedString(forKey: key, value: key, table: nil)
    #else
      key
    #endif
  }

  /// The localized text for `key` with its `printf` placeholders filled by `arguments`, in the
  /// order of the placeholders (or by position for `%1$@` style ones, which translations may
  /// reorder).
  public static func format(_ key: String, _ arguments: any CVarArg...) -> String {
    String(format: string(key), locale: Locale.current, arguments: arguments)
  }
}

#if os(macOS)
  extension NotchStrings {
    /// SwiftPM's generated `Bundle.module` only looks next to the app bundle and at the build
    /// path of the machine that built it. A packaged app keeps its resource bundles in
    /// `Contents/Resources`, so that is searched first.
    fileprivate static let resourceBundle: Bundle = {
      let name = "NotchHub_NotchCore.bundle"
      if let url = Bundle.main.resourceURL?.appending(path: name, directoryHint: .isDirectory),
        let bundle = Bundle(url: url)
      {
        return bundle
      }
      return Bundle.module
    }()
  }
#endif
