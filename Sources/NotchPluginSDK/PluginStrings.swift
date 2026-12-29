import Foundation

/// Cross-platform helper for resolving localized strings inside a plugin's String Catalog
/// (`Resources/Localizable.xcstrings`).
///
/// Keys are the English strings themselves with `printf` placeholders (`%@`, `%lld`). On platforms
/// without Xcode's `xcstringstool` (such as Linux), keys fall back directly to English.
public enum PluginStrings {
  #if os(macOS)
    /// Looks up a SwiftPM resource bundle inside the packaged app's `Contents/Resources` first,
    /// falling back to SwiftPM's generated `Bundle.module` during development and testing.
    public static func resourceBundle(named bundleName: String, fallback: Bundle) -> Bundle {
      let fullName = bundleName.hasSuffix(".bundle") ? bundleName : "\(bundleName).bundle"
      if let url = Bundle.main.resourceURL?.appending(path: fullName, directoryHint: .isDirectory),
        let bundle = Bundle(url: url)
      {
        return bundle
      }
      return fallback
    }

    /// Returns the localized text for `key` from `bundle`.
    public static func string(_ key: String, bundle: Bundle) -> String {
      bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// Returns the localized text for `key` formatted with `arguments`.
    public static func format(
      _ key: String, bundle: Bundle, arguments: [any CVarArg]
    ) -> String {
      String(format: string(key, bundle: bundle), locale: Locale.current, arguments: arguments)
    }

    /// Returns the localized text for `key` formatted with variadic `arguments`.
    public static func format(
      _ key: String, bundle: Bundle, _ arguments: any CVarArg...
    ) -> String {
      format(key, bundle: bundle, arguments: arguments)
    }
  #else
    /// Returns `key` unchanged on platforms where String Catalogs are not compiled.
    public static func string(_ key: String) -> String {
      key
    }

    /// Formats `key` directly with `arguments` on platforms where String Catalogs are not compiled.
    public static func format(_ key: String, arguments: [any CVarArg]) -> String {
      String(format: key, locale: Locale.current, arguments: arguments)
    }

    /// Formats `key` directly with variadic `arguments`.
    public static func format(_ key: String, _ arguments: any CVarArg...) -> String {
      format(key, arguments: arguments)
    }
  #endif
}
