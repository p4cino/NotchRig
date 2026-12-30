import Foundation
import NotchPluginSDK
import Testing

@testable import NotchCore

@Suite("ExternalPluginCatalog")
struct ExternalPluginCatalogTests {
  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func makeEntry(
    overrides: [String: Any] = [:]
  ) -> [String: Any] {
    var entry: [String: Any] = [
      "id": "com.example.widget",
      "name": "Example Widget",
      "shortName": "Widget",
      "summary": "A sample community catalog entry.",
      "author": "Example Author",
      "category": "developer",
      "systemImage": "hammer",
      "version": "1.2.0",
      "minSDKVersion": "1.0.0",
      "repositoryURL": "https://github.com/example/widget",
      "homepageURL": "https://example.com/widget",
      "license": "MIT",
      "sha256": String(repeating: "a", count: 64),
      "permissions": ["notifications"],
    ]
    for (key, value) in overrides {
      entry[key] = value
    }
    return entry
  }

  private func makeCatalogData(
    schemaVersion: Int = 1,
    updatedAt: String = "2026-12-29",
    plugins: [[String: Any]]? = nil
  ) throws -> Data {
    let payload: [String: Any] = [
      "schemaVersion": schemaVersion,
      "updatedAt": updatedAt,
      "plugins": plugins ?? [makeEntry()],
    ]
    return try JSONSerialization.data(withJSONObject: payload)
  }

  private func makeManagedPlugin(
    id: String = "com.example.widget",
    version: String = "1.2.0",
    trustStatus: ExternalPluginTrustStore.TrustStatus = .untrusted
  ) -> ExternalPluginSupervisor.ManagedPlugin {
    let manifest = ExternalPluginManifest(
      id: PluginID(id),
      name: "Example Widget",
      shortName: "Widget",
      summary: "A sample community catalog entry.",
      category: .developer,
      systemImage: "hammer",
      version: version,
      sdkVersion: "1.0.0",
      executable: "widget",
      permissions: []
    )
    let discovered = DiscoveredExternalPlugin(
      manifest: manifest,
      bundleURL: URL(fileURLWithPath: "/tmp/Widget.notchplugin"),
      executableURL: URL(fileURLWithPath: "/tmp/Widget.notchplugin/widget"),
      executableSHA256: String(repeating: "a", count: 64)
    )
    return ExternalPluginSupervisor.ManagedPlugin(
      discovered: discovered,
      trustStatus: trustStatus,
      runtimeState: .stopped,
      expandedCard: nil
    )
  }

  @Test("Validates the repository Catalog/plugins.json file")
  func validatesRepositoryCatalog() throws {
    let catalogURL = Self.repositoryRoot.appending(path: "Catalog/plugins.json")
    let data = try Data(contentsOf: catalogURL)
    let catalog = try ExternalPluginCatalogLoader.decode(
      from: data,
      reservedIDs: [PluginID("dev.notchrig.timers")],
      hostSDKVersion: .current
    )

    #expect(catalog.schemaVersion == 1)
    #expect(!catalog.updatedAt.isEmpty)
    let sample = try #require(
      catalog.plugins.first { $0.id == PluginID("com.example.notchrig.sample") })
    #expect(sample.isCompatible(with: .current))
    #expect(sample.license == "AGPL-3.0-only")
    #expect(sample.permissions.isEmpty)
    #expect(sample.repositoryURL.absoluteString == "https://github.com/p4cino/NotchRig")
  }

  @Test("Rejects oversized catalogs exceeding 256 KiB")
  func rejectsOversizedCatalog() {
    let oversized = Data(repeating: 0x20, count: ExternalPluginCatalog.maxCatalogBytes + 1)
    #expect(
      throws: ExternalPluginCatalogError.catalogTooLarge(
        ExternalPluginCatalog.maxCatalogBytes + 1)
    ) {
      _ = try ExternalPluginCatalogLoader.decode(from: oversized)
    }
  }

  @Test("Rejects unsupported schema version")
  func rejectsUnsupportedSchemaVersion() throws {
    let data = try makeCatalogData(schemaVersion: 2)
    #expect(throws: ExternalPluginCatalogError.unsupportedSchemaVersion(2)) {
      _ = try ExternalPluginCatalogLoader.decode(from: data)
    }
  }

  @Test("Rejects duplicate IDs and reserved built-in IDs")
  func rejectsDuplicateAndReservedIDs() throws {
    let duplicateData = try makeCatalogData(plugins: [makeEntry(), makeEntry()])
    #expect(throws: ExternalPluginCatalogError.duplicateID(PluginID("com.example.widget"))) {
      _ = try ExternalPluginCatalogLoader.decode(from: duplicateData)
    }

    let reservedData = try makeCatalogData(plugins: [
      makeEntry(overrides: ["id": "com.notchrig.ai"])
    ])
    #expect(throws: ExternalPluginCatalogError.reservedID(PluginID("com.notchrig.ai"))) {
      _ = try ExternalPluginCatalogLoader.decode(
        from: reservedData,
        reservedIDs: [PluginID("com.notchrig.ai")]
      )
    }
  }

  @Test(
    "Rejects non-HTTPS, missing-host, and credential-bearing URLs",
    arguments: [
      "http://github.com/example/widget",
      "file:///etc/passwd",
      "https://user:pass@github.com/example/widget",
      "https://user@github.com/example/widget",
      "https:///no-host",
      "not-a-url",
    ]
  )
  func rejectsUnsafeURLs(_ urlString: String) throws {
    let data = try makeCatalogData(plugins: [makeEntry(overrides: ["repositoryURL": urlString])])
    #expect(
      throws: ExternalPluginCatalogError.invalidURL(field: "repositoryURL", value: urlString)
    ) {
      _ = try ExternalPluginCatalogLoader.decode(from: data)
    }
  }

  @Test(
    "Rejects invalid SHA-256 digests",
    arguments: [
      "abc",
      String(repeating: "A", count: 64),
      String(repeating: "g", count: 64),
      String(repeating: "a", count: 63),
      String(repeating: "a", count: 65),
    ]
  )
  func rejectsInvalidSHA256(_ digest: String) throws {
    let data = try makeCatalogData(plugins: [makeEntry(overrides: ["sha256": digest])])
    #expect(throws: ExternalPluginCatalogError.invalidSHA256(digest)) {
      _ = try ExternalPluginCatalogLoader.decode(from: data)
    }
  }

  @Test("Rejects control, bidi, format, and separator characters in metadata fields")
  func rejectsControlAndBidiCharacters() throws {
    let badName = "Widget\u{202E}Spoof"
    let badNameData = try makeCatalogData(plugins: [makeEntry(overrides: ["name": badName])])
    do {
      _ = try ExternalPluginCatalogLoader.decode(from: badNameData)
      Issue.record("Expected bidi control character in name to be rejected")
    } catch .invalidDisplayText(let field, _) {
      #expect(field == "name")
    }

    let badAuthor = "Author\u{0007}"
    let badAuthorData = try makeCatalogData(plugins: [makeEntry(overrides: ["author": badAuthor])])
    do {
      _ = try ExternalPluginCatalogLoader.decode(from: badAuthorData)
      Issue.record("Expected control character in author to be rejected")
    } catch .invalidDisplayText(let field, _) {
      #expect(field == "author")
    }

    let badUpdatedAtData = try makeCatalogData(updatedAt: "2026-12-29\u{2028}")
    do {
      _ = try ExternalPluginCatalogLoader.decode(from: badUpdatedAtData)
      Issue.record("Expected line separator in updatedAt to be rejected")
    } catch .invalidDisplayText(let field, _) {
      #expect(field == "updatedAt")
    }
  }

  @Test("Rejects invalid semantic versions")
  func rejectsInvalidSemver() throws {
    let badVersion = try makeCatalogData(plugins: [makeEntry(overrides: ["version": "v1.0.0"])])
    #expect(
      throws: ExternalPluginCatalogError.invalidVersion(field: "version", value: "v1.0.0")
    ) {
      _ = try ExternalPluginCatalogLoader.decode(from: badVersion)
    }

    let badSDK = try makeCatalogData(plugins: [makeEntry(overrides: ["minSDKVersion": "1.0"])])
    #expect(
      throws: ExternalPluginCatalogError.invalidVersion(field: "minSDKVersion", value: "1.0")
    ) {
      _ = try ExternalPluginCatalogLoader.decode(from: badSDK)
    }
  }

  @Test("Checks SDK compatibility, filters entries, and computes install status")
  func compatibilityFilterAndInstallStatus() throws {
    let compatible = makeEntry(
      overrides: ["id": "com.example.ok", "name": "Alpha", "minSDKVersion": "1.0.0"])
    let future = makeEntry(
      overrides: [
        "id": "com.example.future", "name": "Beta", "category": "media",
        "minSDKVersion": "2.0.0",
      ])
    let catalog = try ExternalPluginCatalogLoader.decode(
      from: makeCatalogData(plugins: [compatible, future])
    )
    let hostSDK = NotchPluginSDKVersion(major: 1, minor: 1, patch: 0)

    #expect(catalog.plugins[0].isCompatible(with: hostSDK) == true)
    #expect(catalog.plugins[1].isCompatible(with: hostSDK) == false)

    #expect(catalog.filter(compatibleOnly: true, hostSDKVersion: hostSDK).count == 1)
    #expect(catalog.filter(category: .media).map(\.id) == [PluginID("com.example.future")])
    #expect(catalog.filter(query: "alpha").map(\.id) == [PluginID("com.example.ok")])

    let entry = catalog.plugins[0]
    #expect(ExternalPluginCatalog.installStatus(for: entry, installed: []) == .notInstalled)

    let trustedRecord = ExternalPluginTrustStore.TrustRecord(
      executableSHA256: String(repeating: "a", count: 64),
      approvedAt: Date(timeIntervalSince1970: 0),
      isEnabled: true
    )
    let installedSame = makeManagedPlugin(
      id: "com.example.ok", version: "1.2.0", trustStatus: .trusted(trustedRecord))
    #expect(
      ExternalPluginCatalog.installStatus(for: entry, installed: [installedSame])
        == .installed(version: "1.2.0", trustStatus: .trusted(trustedRecord))
    )

    let installedOlder = makeManagedPlugin(id: "com.example.ok", version: "1.0.0")
    #expect(
      ExternalPluginCatalog.installStatus(for: entry, installed: [installedOlder])
        == .updateAvailable(installedVersion: "1.0.0", catalogVersion: "1.2.0")
    )
  }

  @Test("ExternalPluginCatalogStore never auto-fetches and handles refresh errors cleanly")
  @MainActor
  func storeManualRefreshAndErrors() async throws {
    let validData = try makeCatalogData()
    let mock = MockCatalogFetcher(result: .success(validData))
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    let store = ExternalPluginCatalogStore(
      fetcher: mock,
      now: { fixedDate }
    )

    #expect(await mock.callCount == 0)
    #expect(store.catalog == nil)
    #expect(store.lastRefreshedAt == nil)
    #expect(store.errorMessage == nil)

    await store.refresh()
    #expect(await mock.callCount == 1)
    #expect(store.catalog?.plugins.count == 1)
    #expect(store.lastRefreshedAt == fixedDate)
    #expect(store.errorMessage == nil)
    #expect(store.isLoading == false)

    await mock.setResult(.failure(ExternalPluginCatalogClientError.unexpectedStatusCode(503)))
    await store.refresh()
    #expect(await mock.callCount == 2)
    #expect(store.errorMessage == "The catalog server returned HTTP 503.")
    #expect(store.isLoading == false)
  }
}

private actor MockCatalogFetcher: ExternalPluginCatalogFetching {
  private var result: Result<Data, any Error>
  private(set) var callCount = 0

  init(result: Result<Data, any Error>) {
    self.result = result
  }

  func setResult(_ newResult: Result<Data, any Error>) {
    result = newResult
  }

  func fetchCatalog(from url: URL) async throws -> Data {
    callCount += 1
    return try result.get()
  }
}
