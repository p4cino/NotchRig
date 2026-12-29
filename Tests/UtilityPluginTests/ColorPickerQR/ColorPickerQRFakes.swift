import Foundation
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import NotchCore
@testable import PluginColorPickerQR

@MainActor
final class ColorPickerQRFakePasteboard: ColorPickerQRPasteboardWriter {
  private(set) var copied: [String] = []
  func copy(_ text: String) { copied.append(text) }
}

@MainActor
final class ColorPickerQRFakeSampler: ColorSampler {
  var nextColor: ColorValue?
  var holdsPick = false
  private(set) var pickCount = 0
  private var continuation: CheckedContinuation<ColorValue?, Never>?

  func pickColor() async -> ColorValue? {
    pickCount += 1
    if holdsPick {
      return await withCheckedContinuation { continuation = $0 }
    }
    return nextColor
  }

  func finishPick(with color: ColorValue?) {
    continuation?.resume(returning: color)
    continuation = nil
  }
}

@MainActor
final class ColorPickerQRFakePermissionPrompt: ScreenCapturePermissionPrompt {
  var grantsAccess = true
  var holdsPrompt = false
  private(set) var promptCount = 0
  private var continuation: CheckedContinuation<Bool, Never>?

  func requestAccess() async -> Bool {
    promptCount += 1
    if holdsPrompt {
      return await withCheckedContinuation { continuation = $0 }
    }
    return grantsAccess
  }

  func answerPrompt(granted: Bool) {
    continuation?.resume(returning: granted)
    continuation = nil
  }
}

final class ColorPickerQRFakeScanner: ScreenQRScanner, Sendable {
  private let state: ColorPickerQRFakeScannerState

  init(state: ColorPickerQRFakeScannerState) {
    self.state = state
  }

  func scanScreen() async throws -> [String] {
    try await state.scanScreen()
  }
}

actor ColorPickerQRFakeScannerState {
  var payloads: [String] = []
  var errorToThrow: (any Error)?
  var holdsScan = false
  private(set) var scanCount = 0
  private var continuation: CheckedContinuation<[String], any Error>?

  func setPayloads(_ values: [String]) { payloads = values }
  func setError(_ error: (any Error)?) { errorToThrow = error }
  func setHoldsScan(_ holds: Bool) { holdsScan = holds }

  func scanScreen() async throws -> [String] {
    scanCount += 1
    if holdsScan {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation = $0 }
      } onCancel: {
        Task { await self.cancelHeld() }
      }
    }
    if let errorToThrow { throw errorToThrow }
    return payloads
  }

  func finishScan(with values: [String]) {
    continuation?.resume(returning: values)
    continuation = nil
  }

  private func cancelHeld() {
    continuation?.resume(throwing: CancellationError())
    continuation = nil
  }
}

@MainActor
final class ColorPickerQRFakeURLOpener: ColorPickerQRURLOpener {
  private(set) var opened: [URL] = []
  var succeeds = true

  func open(_ url: URL) -> Bool {
    opened.append(url)
    return succeeds
  }
}

@MainActor
final class ColorPickerQRFixture {
  let store = InMemoryStore()
  let pasteboard = ColorPickerQRFakePasteboard()
  let sampler = ColorPickerQRFakeSampler()
  let permission = ColorPickerQRFakePermissionPrompt()
  let scannerState = ColorPickerQRFakeScannerState()
  let urlOpener = ColorPickerQRFakeURLOpener()
  let hub: NotchHub
  var now = Date(timeIntervalSince1970: 1_700_000_000)
  private var nextID = 1

  var id: PluginID { ColorPickerQRPlugin.manifest.id }

  init(
    isEnabledInitially: Bool = true,
    prepareStore: (InMemoryStore) throws -> Void = { _ in }
  ) throws {
    try prepareStore(store)
    hub = NotchHub(store: store)
    if !isEnabledInitially {
      hub.settings.setEnabled(false, for: ColorPickerQRPlugin.manifest.id)
    }
    let scanner = ColorPickerQRFakeScanner(state: scannerState)
    try hub.plugins.register(ColorPickerQRPlugin.self) { [self] in
      ColorPickerQRPlugin(services: { [self] in
        ColorPickerQRServices(
          pasteboard: pasteboard,
          sampler: sampler,
          permissionPrompt: permission,
          scanner: scanner,
          urlOpener: urlOpener,
          now: { [self] in now },
          makeID: { [self] in makeID() }
        )
      })
    }
    if isEnabledInitially {
      hub.plugins.setEnabled(true, for: id)
    }
  }

  func makeID() -> UUID {
    defer { nextID += 1 }
    return UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", nextID))!
  }

  func model() throws -> ColorPickerQRModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? ColorPickerQRPlugin)
    return try #require(plugin.model)
  }

  func awaitIdle() async {
    for _ in 0..<20 {
      await Task.yield()
    }
  }
}
