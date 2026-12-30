#if os(macOS)
  import Foundation

  /// Wires the usage statistics to this Mac's real files and network.
  enum LiveUsage {
    static func service() -> UsageService {
      UsageService(
        sources: [AntigravityUsageSource(store: SQLiteAntigravityStore())],
        cacheStore: FileUsageDataStore(name: "usage-cache.json", maximumLoadBytes: 96 * 1_048_576),
        priceStore: FileUsageDataStore(name: "usage-prices.json", maximumLoadBytes: 8 * 1_048_576),
        http: URLSessionQuotaHTTPClient())
    }
  }
#endif
