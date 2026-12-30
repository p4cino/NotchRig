import Foundation
import Testing

@testable import NotchCore

/// Checks the String Catalogs across `NotchCore`, `NotchRigApp`, `PluginMediaCore`, and every
/// plugin module. They are plain JSON, so this runs wherever the tests do, whether or not
/// `xcstringstool` compiled them into the build.
@Suite("Localization catalogs")
struct LocalizationCatalogTests {
  private struct Catalog {
    let module: String
    let path: String
    let strings: [String: [String: Any]]
  }

  /// Every module catalog in `Sources/` must be populated with EN and PL translations.
  private static let requireNonEmptyForAll = true

  private static let requiredNonEmptyModules: Set<String> = [
    "NotchCore",
    "NotchRigApp",
    "PluginBattery",
    "PluginBluetoothBattery",
    "PluginCleaningLock",
    "PluginDisks",
    "PluginEyeBreak",
    "PluginHardwareAlerts",
    "PluginKeepAwake",
    "PluginSystemHUD",
    "PluginSystemMonitor",
    "PluginWindowSnapping",
  ]

  private static let excludedPluginModules: Set<String> = [
    "PluginKeychain"
  ]

  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  private static let sourcesRoot = repositoryRoot.appending(path: "Sources")

  private static func discoverCatalogPaths() -> [String] {
    let manager = FileManager.default
    guard
      let entries = try? manager.contentsOfDirectory(
        at: sourcesRoot, includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])
    else {
      return []
    }
    return entries.compactMap { url -> String? in
      let catalogURL = url.appending(path: "Resources/Localizable.xcstrings")
      guard manager.fileExists(atPath: catalogURL.path) else { return nil }
      return "Sources/\(url.lastPathComponent)/Resources/Localizable.xcstrings"
    }
    .sorted()
  }

  private static let catalogPaths: [String] = discoverCatalogPaths()

  private static func moduleName(for path: String) -> String {
    let components = path.split(separator: "/")
    guard components.count >= 2 else { return path }
    return String(components[1])
  }

  private static func load(_ path: String) throws -> Catalog {
    let module = moduleName(for: path)
    let data = try Data(contentsOf: repositoryRoot.appending(path: path))
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["sourceLanguage"] as? String == "en", "\(path): source language")
    #expect(json["version"] as? String == "1.0", "\(path): version")
    let strings = try #require(json["strings"] as? [String: [String: Any]], "\(path): strings")
    if requireNonEmptyForAll || requiredNonEmptyModules.contains(module) {
      #expect(!strings.isEmpty, "\(path): no strings")
    }
    return Catalog(module: module, path: path, strings: strings)
  }

  private static func stringUnit(
    _ entry: [String: Any], language: String
  ) -> (state: String?, value: String?)? {
    let localizations = entry["localizations"] as? [String: [String: Any]]
    guard let unit = localizations?[language]?["stringUnit"] as? [String: Any] else { return nil }
    return (unit["state"] as? String, unit["value"] as? String)
  }

  /// The `printf` placeholders of a format string as `position:conversion`, ordered by position.
  /// An unnumbered placeholder takes the next position, so `%@ %d` equals `%2$d %1$@`.
  /// Space flags are omitted so prose percentages like `"0% idle"` are not misread as `% i`.
  private static func placeholders(in text: String) -> [String] {
    let pattern =
      #"%(?:(\d+)\$)?[-+0#]*\d*(?:\.\d+)?(hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfeEgGcCsSaAp%])"#
    let regex = try! NSRegularExpression(pattern: pattern)
    let range = NSRange(text.startIndex..., in: text)
    var next = 1
    var found: [(position: Int, spec: String)] = []
    for match in regex.matches(in: text, range: range) {
      func group(_ index: Int) -> String? {
        Range(match.range(at: index), in: text).map { String(text[$0]) }
      }
      let conversion = group(3) ?? ""
      if conversion == "%" { continue }
      let position: Int
      if let explicit = group(1).flatMap({ Int($0) }) {
        position = explicit
      } else {
        position = next
        next += 1
      }
      found.append((position, (group(2) ?? "") + conversion))
    }
    return found.sorted { $0.position < $1.position }.map { "\($0.position):\($0.spec)" }
  }

  @Test func expectedModulesHaveStringCatalogs() throws {
    let manager = FileManager.default
    let entries = try manager.contentsOfDirectory(
      at: Self.sourcesRoot, includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles])
    let directories = entries.filter {
      (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
    var expected: Set<String> = ["NotchCore", "NotchRigApp", "PluginMediaCore"]
    for directory in directories {
      let name = directory.lastPathComponent
      if name.hasPrefix("Plugin") && !Self.excludedPluginModules.contains(name) {
        expected.insert(name)
      }
    }
    let discovered = Set(Self.catalogPaths.map(Self.moduleName(for:)))
    let missing = expected.subtracting(discovered).sorted()
    #expect(missing.isEmpty, "Missing Localizable.xcstrings for: \(missing)")
    #expect(!Self.catalogPaths.isEmpty)
  }

  @Test(arguments: catalogPaths)
  func catalogIsValidAndSourcedFromEnglish(path: String) throws {
    _ = try Self.load(path)
  }

  @Test(arguments: catalogPaths)
  func everyEntryIsTranslatedIntoEnglishAndPolish(path: String) throws {
    let catalog = try Self.load(path)
    for (key, entry) in catalog.strings {
      for language in ["en", "pl"] {
        let unit = try #require(
          Self.stringUnit(entry, language: language),
          "\(catalog.path): \"\(key)\" has no \(language) string unit")
        #expect(unit.state == "translated", "\(catalog.path): \"\(key)\" \(language) state")
        let value = unit.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!value.isEmpty, "\(catalog.path): \"\(key)\" has an empty \(language) value")
      }
    }
  }

  @Test(arguments: catalogPaths)
  func englishValueIsTheKeySoCodeAndCatalogAgree(path: String) throws {
    let catalog = try Self.load(path)
    for (key, entry) in catalog.strings {
      let english = Self.stringUnit(entry, language: "en")?.value
      #expect(english == key, "\(catalog.path): \"\(key)\" en value differs from its key")
    }
  }

  @Test(arguments: catalogPaths)
  func placeholdersMatchTheKeyInEveryLanguage(path: String) throws {
    let catalog = try Self.load(path)
    for (key, entry) in catalog.strings {
      let expected = Self.placeholders(in: key)
      for language in ["en", "pl"] {
        let value = Self.stringUnit(entry, language: language)?.value ?? ""
        #expect(
          Self.placeholders(in: value) == expected,
          "\(catalog.path): \"\(key)\" \(language) placeholders differ from \(expected)")
      }
    }
  }

  @Test func placeholderParserNumbersAndNormalizes() {
    #expect(Self.placeholders(in: "%@ of %lld, 100%%") == ["1:@", "2:lld"])
    #expect(Self.placeholders(in: "%2$@ then %1$d") == ["1:d", "2:@"])
    #expect(Self.placeholders(in: "%.1f%%") == ["1:f"])
    #expect(Self.placeholders(in: "0% idle polling") == [])
    #expect(Self.placeholders(in: "No placeholders") == [])
  }

  @Test func helperReadsAsEnglishWhereTheCatalogIsNotCompiledIn() {
    // The compiled catalog follows the language of the machine; the English text must always be
    // the fallback, so only an English environment can pin the exact text.
    let english = Locale.preferredLanguages.first?.hasPrefix("en") ?? true
    guard english else { return }
    #expect(NotchStrings.string("Command Palette") == "Command Palette")
    #expect(NotchStrings.string("Not in any catalog") == "Not in any catalog")
    #expect(
      NotchStrings.format("Simultaneous Live Activities: %lld", 3)
        == "Simultaneous Live Activities: 3")
    #expect(NotchStrings.format("%2$lld then %1$lld", 1, 2) == "2 then 1")
    #expect(UpdateChannel.beta.displayName == "Beta")
  }

  @Test func resourceBundleLookupsMatchPackageManifest() throws {
    let manifestURL = Self.repositoryRoot.appending(path: "Package.swift")
    let manifest = try String(contentsOf: manifestURL, encoding: .utf8)
    let packageMatch = try #require(
      manifest.firstMatch(of: /let package = Package\(\s*name:\s*"([^"]+)"/)
    )
    let packageName = String(packageMatch.1)

    var checks: [(module: String, path: String, expected: String)] = [
      (
        module: "NotchCore",
        path: "Sources/NotchCore/Localization/NotchStrings.swift",
        expected: "\(packageName)_NotchCore.bundle"
      ),
      (
        module: "NotchRigApp",
        path: "Sources/NotchRigApp/AppStrings.swift",
        expected: "\(packageName)_NotchRigApp.bundle"
      ),
    ]

    let sourceDirs = try FileManager.default.contentsOfDirectory(
      at: Self.sourcesRoot, includingPropertiesForKeys: nil
    )
    for dir in sourceDirs {
      let module = dir.lastPathComponent
      let l10nURL = dir.appending(path: "L10n.swift")
      guard FileManager.default.fileExists(atPath: l10nURL.path) else { continue }
      checks.append(
        (
          module: module,
          path: "Sources/\(module)/L10n.swift",
          expected: "\(packageName)_\(module)"
        ))
    }

    #expect(checks.count == Self.catalogPaths.count)
    for check in checks {
      let contents = try String(
        contentsOf: Self.repositoryRoot.appending(path: check.path),
        encoding: .utf8
      )
      #expect(
        contents.contains("\"\(check.expected)\""),
        "\(check.path): expected resource bundle lookup for \(check.expected)"
      )
    }
  }
}
