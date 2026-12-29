import Foundation
import NotchPluginSDK

enum L10n {
  #if os(macOS)
    private static let resourceBundle: Bundle = PluginStrings.resourceBundle(
      named: "NotchHub_PluginDownloadsActivity",
      fallback: .module
    )

    static func string(_ key: String) -> String {
      PluginStrings.string(key, bundle: resourceBundle)
    }

    static func format(_ key: String, _ arguments: any CVarArg...) -> String {
      PluginStrings.format(key, bundle: resourceBundle, arguments: arguments)
    }
  #else
    static func string(_ key: String) -> String {
      PluginStrings.string(key)
    }

    static func format(_ key: String, _ arguments: any CVarArg...) -> String {
      PluginStrings.format(key, arguments: arguments)
    }
  #endif
}
