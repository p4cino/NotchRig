import Foundation
import Testing

/// `Packaging/Info.plist.template` has to declare the languages the String Catalogs (`CORE-09`)
/// translate, or the system treats the app as English-only. They are plain files, so this runs
/// wherever the tests do.
@Suite("Info.plist localizations")
struct InfoPlistLocalizationTests {
  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  private static let catalogPaths = [
    "Sources/NotchCore/Resources/Localizable.xcstrings",
    "Sources/NotchHubApp/Resources/Localizable.xcstrings",
  ]

  private static func template() throws -> [String: Any] {
    let data = try Data(
      contentsOf: repositoryRoot.appending(path: "Packaging/Info.plist.template"))
    return try #require(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  }

  /// Every language that has a translation in the catalog, plus its source language.
  private static func catalogLanguages(_ path: String) throws -> Set<String> {
    let data = try Data(contentsOf: repositoryRoot.appending(path: path))
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    var languages: Set<String> = [try #require(json["sourceLanguage"] as? String)]
    let strings = try #require(json["strings"] as? [String: [String: Any]])
    for entry in strings.values {
      let localizations = entry["localizations"] as? [String: Any] ?? [:]
      languages.formUnion(localizations.keys)
    }
    return languages
  }

  @Test func developmentRegionIsEnglish() throws {
    #expect(try Self.template()["CFBundleDevelopmentRegion"] as? String == "en")
  }

  @Test func declaresEnglishAndPolish() throws {
    let declared = try #require(try Self.template()["CFBundleLocalizations"] as? [String])
    #expect(declared == ["en", "pl"])
  }

  @Test func declaredLanguagesAreExactlyTheCatalogLanguages() throws {
    let declared = Set(try #require(try Self.template()["CFBundleLocalizations"] as? [String]))
    for path in Self.catalogPaths {
      #expect(try Self.catalogLanguages(path) == declared, "\(path)")
    }
  }
}
