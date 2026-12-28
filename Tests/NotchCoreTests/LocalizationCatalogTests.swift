import Foundation
import Testing

@testable import NotchCore

/// Checks the String Catalogs of `NotchCore` and `NotchHubApp`. They are plain JSON, so this runs
/// wherever the tests do, whether or not `xcstringstool` compiled them into the build.
@Suite("Localization catalogs")
struct LocalizationCatalogTests {
  private struct Catalog {
    let name: String
    let strings: [String: [String: Any]]
  }

  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  private static let catalogPaths = [
    "Sources/NotchCore/Resources/Localizable.xcstrings",
    "Sources/NotchHubApp/Resources/Localizable.xcstrings",
  ]

  private static func load(_ path: String) throws -> Catalog {
    let data = try Data(contentsOf: repositoryRoot.appending(path: path))
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["sourceLanguage"] as? String == "en", "\(path): source language")
    #expect(json["version"] as? String == "1.0", "\(path): version")
    let strings = try #require(json["strings"] as? [String: [String: Any]], "\(path): strings")
    #expect(!strings.isEmpty, "\(path): no strings")
    return Catalog(name: path, strings: strings)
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
  private static func placeholders(in text: String) -> [String] {
    let pattern =
      #"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfeEgGcCsSaAp%])"#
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
          "\(catalog.name): \"\(key)\" has no \(language) string unit")
        #expect(unit.state == "translated", "\(catalog.name): \"\(key)\" \(language) state")
        let value = unit.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!value.isEmpty, "\(catalog.name): \"\(key)\" has an empty \(language) value")
      }
    }
  }

  @Test(arguments: catalogPaths)
  func englishValueIsTheKeySoCodeAndCatalogAgree(path: String) throws {
    let catalog = try Self.load(path)
    for (key, entry) in catalog.strings {
      let english = Self.stringUnit(entry, language: "en")?.value
      #expect(english == key, "\(catalog.name): \"\(key)\" en value differs from its key")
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
          "\(catalog.name): \"\(key)\" \(language) placeholders differ from \(expected)")
      }
    }
  }

  @Test func placeholderParserNumbersAndNormalizes() {
    #expect(Self.placeholders(in: "%@ of %lld, 100%%") == ["1:@", "2:lld"])
    #expect(Self.placeholders(in: "%2$@ then %1$d") == ["1:d", "2:@"])
    #expect(Self.placeholders(in: "%.1f%%") == ["1:f"])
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
}
