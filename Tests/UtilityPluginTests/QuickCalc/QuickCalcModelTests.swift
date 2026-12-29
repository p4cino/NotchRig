import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginQuickCalc

@Suite("QuickCalcModel")
@MainActor
struct QuickCalcModelTests {
  @Test("Disabled plugin is never built, zero network calls at start() and while OFF")
  func zeroNetworkByDefaultAndDisabledGate() async throws {
    var built = 0
    let disabledHub = NotchHub(store: InMemoryStore())
    disabledHub.settings.setEnabled(false, for: QuickCalcPlugin.manifest.id)
    try disabledHub.plugins.register(QuickCalcPlugin.self) {
      QuickCalcPlugin(services: {
        built += 1
        fatalError("services of a disabled plugin must not be built")
      })
    }
    #expect(built == 0)
    #expect(disabledHub.plugins.activePlugin(QuickCalcPlugin.manifest.id) == nil)
    #expect(disabledHub.commands.search("").isEmpty)

    let fixture = try QuickCalcFixture()
    let model = try fixture.model()
    #expect(fixture.httpClient.requestCount == 0)
    #expect(!model.settings.values.allowManualCurrencyRefresh)
    #expect(!fixture.commandKeys.contains(QuickCalcModel.CommandKey.refreshRates))

    // Direct call to refreshCurrencyRates() must be blocked when toggle is OFF.
    model.refreshCurrencyRates()
    await Task.yield()
    #expect(fixture.httpClient.requestCount == 0)
    #expect(model.statusMessage == CurrencyError.refreshDisabled.userMessage)
  }

  @Test("Evaluates math, units, and offline currency with 1-click copy and bounded history")
  func evaluationCopyAndHistory() throws {
    let fixture = try QuickCalcFixture()
    let model = try fixture.model()

    let mathResult = try model.submit("2 + 2 * 5").get()
    #expect(mathResult.kind == .math)
    #expect(mathResult.value == "12")
    #expect(fixture.pasteboard.copied == ["12"])

    let unitResult = try model.submit("1 GiB to MB").get()
    #expect(unitResult.kind == .unit)
    #expect(unitResult.value.contains("1073.741824 MB"))

    let fxResult = try model.submit("108 USD to EUR").get()
    #expect(fxResult.kind == .currency)
    #expect(fxResult.value == "100.00 EUR")

    // Custom rate validation rejects invalid values without overwriting valid ones.
    #expect(model.updateCustomRate("-5", for: .pln) != nil)
    #expect(model.activeRates.rate(for: .pln) == CurrencyRates.bundledReference.rate(for: .pln))
    #expect(model.updateCustomRate("4.50", for: .pln) == nil)
    #expect(model.activeRates.rate(for: .pln) == 4.50)

    for i in 1...25 {
      _ = model.submit("\(i) + 1", copyToPasteboard: false)
    }
    #expect(model.history.count == QuickCalcModel.maximumHistoryEntries)
  }

  @Test("Manual refresh works only when opted in, and stop() clears history & cancels client")
  func manualRefreshAndStopCleanup() async throws {
    let fixture = try QuickCalcFixture()
    let model = try fixture.model()

    model.presentQuickInput()
    #expect(fixture.presenter.presentCount == 1)
    #expect(fixture.presenter.lastHideFromScreenCapture == true)

    fixture.httpClient.setHandler { _, _ in
      QuickCalcFakeHTTPClient.jsonResponse(body: QuickCalcFakeHTTPClient.validFrankfurterJSON)
    }
    model.settings.values.allowManualCurrencyRefresh = true
    #expect(fixture.commandKeys.contains(QuickCalcModel.CommandKey.refreshRates))

    model.refreshCurrencyRates()
    await settle()
    #expect(!model.isRefreshingRates)
    #expect(fixture.httpClient.requestCount == 1)
    #expect(model.activeRates.source == .manualRefresh)
    #expect(model.activeRates.dateLabel == "2026-12-20")

    _ = model.submit("3 * 3")
    #expect(!model.history.isEmpty)

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    #expect(fixture.presenter.dismissCount == 1)
    #expect(fixture.httpClient.cancelCalls == 1)
    #expect(fixture.commandKeys.isEmpty)
    #expect(model.history.isEmpty)
    #expect(model.lastResult == nil)
  }
}
