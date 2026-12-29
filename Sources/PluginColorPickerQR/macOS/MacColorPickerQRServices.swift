#if os(macOS)
  import AppKit
  import CoreGraphics
  import Foundation
  import ScreenCaptureKit
  import Synchronization
  import Vision

  @MainActor
  final class MacColorPickerQRPasteboardWriter: ColorPickerQRPasteboardWriter {
    func copy(_ text: String) {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }

  @MainActor
  final class MacColorSampler: ColorSampler {
    private var activeSampler: NSColorSampler?

    func pickColor() async -> ColorValue? {
      let sampler = NSColorSampler()
      activeSampler = sampler
      defer { activeSampler = nil }
      return await withCheckedContinuation { continuation in
        sampler.show { picked in
          guard let srgb = picked?.usingColorSpace(.sRGB) else {
            continuation.resume(returning: nil)
            return
          }
          continuation.resume(
            returning: ColorValue(
              red: Double(srgb.redComponent),
              green: Double(srgb.greenComponent),
              blue: Double(srgb.blueComponent),
              alpha: Double(srgb.alphaComponent)
            )
          )
        }
      }
    }
  }

  /// Note: macOS `CGRequestScreenCaptureAccess()` returns immediately without waiting for
  /// the user to toggle the switch in System Settings.
  @MainActor
  final class MacScreenCapturePermissionPrompt: ScreenCapturePermissionPrompt {
    func requestAccess() async -> Bool {
      if CGPreflightScreenCaptureAccess() {
        return true
      }
      return CGRequestScreenCaptureAccess()
    }
  }

  @MainActor
  final class MacColorPickerQRURLOpener: ColorPickerQRURLOpener {
    func open(_ url: URL) -> Bool {
      NSWorkspace.shared.open(url)
    }
  }

  /// Captures active displays via `ScreenCaptureKit` (excluding Notch Hub itself) and runs
  /// offline `Vision` QR barcode detection.
  struct MacScreenQRScanner: ScreenQRScanner {
    private static let maxCaptureWidth = 2560

    enum ScanError: LocalizedError {
      case noDisplaysFound
      case captureFailed(String)

      var errorDescription: String? {
        switch self {
        case .noDisplaysFound: L10n.string("No active displays found.")
        case .captureFailed(let message): L10n.format("Screen capture failed: %@", message)
        }
      }
    }

    func scanScreen() async throws -> [String] {
      try Task.checkCancellation()
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard !content.displays.isEmpty else {
        throw ScanError.noDisplaysFound
      }

      let currentPID = ProcessInfo.processInfo.processIdentifier
      let excludedApps = content.applications.filter { $0.processID == currentPID }

      var discovered: [String] = []
      var seen: Set<String> = []

      for display in content.displays {
        try Task.checkCancellation()
        let filter = SCContentFilter(
          display: display,
          excludingApplications: excludedApps,
          exceptingWindows: []
        )
        let config = SCScreenshotConfiguration()
        config.showsCursor = false
        config.displayIntent = .local
        config.dynamicRange = .sdr
        // `display.width` and `display.height` are points, while `config.width` and `config.height`
        // are pixels. Using points captured a Retina display at half its native resolution, which
        // is exactly where a small on-screen QR code drops below Vision's detection threshold.
        let scale = Self.backingScale(for: display)
        let width = max(1, Int((CGFloat(display.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(display.height) * scale).rounded()))
        if width > Self.maxCaptureWidth {
          let scale = Double(Self.maxCaptureWidth) / Double(width)
          config.width = Self.maxCaptureWidth
          config.height = max(1, Int((Double(height) * scale).rounded()))
        } else {
          config.width = width
          config.height = height
        }

        let image = try await Self.captureImage(filter: filter, configuration: config)
        try Task.checkCancellation()
        let payloads = try await Self.detectQRCodes(in: image)
        for payload in payloads where !payload.isEmpty && seen.insert(payload).inserted {
          discovered.append(payload)
        }
      }

      return discovered
    }

    /// Pixels per point for a display. `SCDisplay` reports its frame in points; the screenshot
    /// configuration expects pixels.
    private static func backingScale(for display: SCDisplay) -> CGFloat {
      let key = NSDeviceDescriptionKey("NSScreenNumber")
      return NSScreen.screens
        .first { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == display.displayID }?
        .backingScaleFactor ?? 2
    }

    private nonisolated static func captureImage(
      filter: SCContentFilter,
      configuration: SCScreenshotConfiguration
    ) async throws -> CGImage {
      try await withCheckedThrowingContinuation { continuation in
        SCScreenshotManager.captureScreenshot(
          contentFilter: filter,
          configuration: configuration
        ) { output, error in
          if let error {
            continuation.resume(throwing: error)
          } else if let image = output?.sdrImage {
            continuation.resume(returning: image)
          } else {
            continuation.resume(
              throwing: ScanError.captureFailed(L10n.string("Empty screenshot.")))
          }
        }
      }
    }

    private nonisolated static func detectQRCodes(in cgImage: CGImage) async throws -> [String] {
      let cancellation = ColorPickerQRCancellationFlag()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          DispatchQueue.global(qos: .userInitiated).async {
            if cancellation.isCancelled {
              continuation.resume(throwing: CancellationError())
              return
            }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            do {
              try handler.perform([request])
            } catch {
              if cancellation.isCancelled {
                continuation.resume(throwing: CancellationError())
              } else {
                continuation.resume(throwing: error)
              }
              return
            }
            if cancellation.isCancelled {
              continuation.resume(throwing: CancellationError())
              return
            }
            let results = request.results ?? []
            let strings = results.compactMap { $0.payloadStringValue }
            continuation.resume(returning: strings)
          }
        }
      } onCancel: {
        cancellation.cancel()
      }
    }
  }

  private final class ColorPickerQRCancellationFlag: Sendable {
    private let cancelled = Mutex(false)

    var isCancelled: Bool {
      cancelled.withLock { $0 }
    }

    func cancel() {
      cancelled.withLock { $0 = true }
    }
  }
#endif
