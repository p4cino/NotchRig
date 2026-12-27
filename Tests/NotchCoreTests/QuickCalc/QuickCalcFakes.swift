import Foundation
import NotchCore
import NotchPluginSDK
import Synchronization
import Testing

@testable import PluginQuickCalc

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class QuickCalcFakeHTTPClient: CurrencyRateHTTPClient, Sendable {
  private struct State: Sendable {
    var requests: [URLRequest] = []
    var cancelCalls = 0
    var handler: (@Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse))?
  }

  private let state = Mutex(State())

  var requests: [URLRequest] { state.withLock { $0.requests } }
  var requestCount: Int { state.withLock { $0.requests.count } }
  var cancelCalls: Int { state.withLock { $0.cancelCalls } }

  func setHandler(
    _ handler: @escaping @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)
  ) {
    state.withLock { $0.handler = handler }
  }

  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
    let handler = state.withLock {
      s -> (@Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse))? in
      s.requests.append(request)
      return s.handler
    }
    guard let handler else {
      throw CurrencyError.network
    }
    return try await handler(request, maxBytes)
  }

  func cancelAll() {
    state.withLock { $0.cancelCalls += 1 }
  }

  static func jsonResponse(
    url: URL = FrankfurterRateSession.latestRatesURL,
    statusCode: Int = 200,
    contentType: String? = "application/json; charset=utf-8",
    body: String
  ) -> (Data, HTTPURLResponse) {
    var headers: [String: String] = [:]
    if let contentType {
      headers["Content-Type"] = contentType
    }
    let response = HTTPURLResponse(
      url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
    return (Data(body.utf8), response)
  }

  static let validFrankfurterJSON = """
    {"amount":1.0,"base":"EUR","date":"2026-12-20","rates":{"USD":1.10,"GBP":0.84,"PLN":4.25,"JPY":165.0,"CHF":0.95,"CAD":1.50,"AUD":1.66}}
    """
}

@MainActor
final class QuickCalcFakePasteboard: QuickCalcPasteboardWriter {
  private(set) var copied: [String] = []
  func copy(_ text: String) { copied.append(text) }
}

@MainActor
final class QuickCalcFakePresenter: QuickCalcPresenter {
  private(set) var presentCount = 0
  private(set) var dismissCount = 0
  private(set) var lastHideFromScreenCapture: Bool?
  private(set) var evaluateHandler:
    (@MainActor (String) -> Result<QuickCalcResult, QuickCalcEngine.EngineError>)?
  private(set) var commitHandler: (@MainActor (QuickCalcResult) -> Void)?

  func present(
    hideFromScreenCapture: Bool,
    evaluate: @escaping @MainActor (String) -> Result<QuickCalcResult, QuickCalcEngine.EngineError>,
    commit: @escaping @MainActor (QuickCalcResult) -> Void
  ) {
    presentCount += 1
    lastHideFromScreenCapture = hideFromScreenCapture
    evaluateHandler = evaluate
    commitHandler = commit
  }

  func dismiss() {
    dismissCount += 1
    evaluateHandler = nil
    commitHandler = nil
  }
}

@MainActor
final class QuickCalcFixture {
  let clock = TestClock()
  let httpClient = QuickCalcFakeHTTPClient()
  let pasteboard = QuickCalcFakePasteboard()
  let presenter = QuickCalcFakePresenter()
  let hub = NotchHub(store: InMemoryStore())

  var id: PluginID { QuickCalcPlugin.manifest.id }

  init() throws {
    try hub.plugins.register(QuickCalcPlugin.self) { [self] in
      QuickCalcPlugin(services: { [self] in
        QuickCalcServices(
          httpClient: httpClient,
          pasteboard: pasteboard,
          presenter: presenter,
          now: { [clock] in clock.now }
        )
      })
    }
  }

  func model() throws -> QuickCalcModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? QuickCalcPlugin)
    return try #require(plugin.model)
  }

  var commandKeys: [String] { hub.commands.search("").map(\.id.key).sorted() }
}
