import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@testable import PluginColorPickerQR

@Suite("ColorPickerQR model lifecycle and permissions")
@MainActor
struct ColorPickerQRModelTests {
  @Test func startNeverPromptsAndPickColorNeverRequestsScreenRecording() async throws {
    let fixture = try ColorPickerQRFixture()
    #expect(ColorPickerQRPlugin.manifest.permissions == [.screenRecording])
    #expect(!ColorPickerQRPlugin.manifest.isEnabledByDefault)
    #expect(ColorPickerQRPlugin.manifest.tabGroup == .tools)

    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()
    #expect(fixture.permission.promptCount == 0)
    #expect(await fixture.scannerState.scanCount == 0)

    fixture.sampler.nextColor = ColorValue(red8: 12, green8: 34, blue8: 56)
    model.pickColor()
    await fixture.awaitIdle()

    #expect(fixture.permission.promptCount == 0)
    #expect(model.currentColor?.hex == "#0C2238")
    #expect(fixture.pasteboard.copied == ["#0C2238"])
    #expect(model.recentSwatches.count == 1)
  }

  @Test func scanQRPermissionDeniedBlocksScanner() async throws {
    let fixture = try ColorPickerQRFixture()
    fixture.permission.grantsAccess = false
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.scanQR()
    await fixture.awaitIdle()

    #expect(fixture.permission.promptCount == 1)
    #expect(await fixture.scannerState.scanCount == 0)
    #expect(model.scanState == .permissionDenied)
    #expect(fixture.urlOpener.opened.isEmpty)
  }

  @Test func scanQRNeverAutoOpensAndOnlyOpensValidatedURLOnExplicitClick() async throws {
    let fixture = try ColorPickerQRFixture()
    await fixture.scannerState.setPayloads([
      "https://example.com/safe",
      "https://example.com/safe",
      "javascript:alert(1)",
      "https://user:pass@evil.example/",
    ])
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.scanQR()
    await fixture.awaitIdle()

    #expect(model.scanState == .found(3))
    #expect(model.qrResults.count == 3)
    #expect(fixture.urlOpener.opened.isEmpty)

    // Explicit open succeeds ONLY for safe URL.
    let safe = model.qrResults[0]
    let js = model.qrResults[1]
    let creds = model.qrResults[2]
    #expect(model.openQRURL(js) == false)
    #expect(model.openQRURL(creds) == false)
    #expect(model.openQRURL(safe) == true)
    #expect(fixture.urlOpener.opened == [URL(string: "https://example.com/safe")!])
  }

  @Test func stopDropsLatePickAndLateScanCallbacks() async throws {
    let fixture = try ColorPickerQRFixture()
    fixture.sampler.holdsPick = true
    await fixture.scannerState.setHoldsScan(true)
    fixture.hub.plugins.setEnabled(true, for: fixture.id)
    let model = try fixture.model()

    model.pickColor()
    model.scanQR()
    await fixture.awaitIdle()

    fixture.hub.plugins.setEnabled(false, for: fixture.id)
    fixture.sampler.finishPick(with: ColorValue(red8: 255, green8: 0, blue8: 0))
    await fixture.scannerState.finishScan(with: ["https://example.com/late"])
    await fixture.awaitIdle()

    #expect(model.currentColor == nil)
    #expect(model.recentSwatches.isEmpty)
    #expect(model.qrResults.isEmpty)
    #expect(fixture.pasteboard.copied.isEmpty)
    #expect(fixture.urlOpener.opened.isEmpty)
  }

  @Test func persistedSwatchesAreCappedAndSanitizedOnLoad() async throws {
    let id = ColorPickerQRPlugin.manifest.id
    let oversized = (0..<20).map { ColorValue(red8: $0 * 5, green8: 10, blue8: 20) }
    let fixture = try ColorPickerQRFixture { store in
      try store.setValue(
        oversized, forKey: "plugin.\(id).\(ColorPickerQRModel.recentSwatchesPreferenceKey)")
    }
    let model = try fixture.model()
    #expect(model.recentSwatches.count == ColorValue.maxRecentSwatches)
  }

  @Test func disabledPluginNeverInstantiatesOrPrompts() async throws {
    let fixture = try ColorPickerQRFixture(isEnabledInitially: false)
    #expect(fixture.hub.plugins.activePlugin(fixture.id) == nil)
    #expect(fixture.permission.promptCount == 0)
    #expect(fixture.sampler.pickCount == 0)
    #expect(await fixture.scannerState.scanCount == 0)
  }
}
