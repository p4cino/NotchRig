#if os(macOS)
  import AppKit
  import CoreGraphics
  import Foundation
  import ScreenCaptureKit
  import Synchronization

  extension ScreenOCRServices {
    /// The real adapters. `hidesFromScreenCapture` is the host's setting, read when the overlay opens.
    @MainActor static func system(
      hidesFromScreenCapture: @escaping @MainActor @Sendable () -> Bool
    ) -> Self {
      Self(
        permission: MacScreenOCRPermission(),
        selector: MacScreenOCRRegionSelector(),
        capturer: MacScreenOCRCapturer(),
        recognizer: VisionScreenTextRecognizer(),
        systemSettings: MacScreenOCRSystemSettings(),
        hidesFromScreenCapture: hidesFromScreenCapture
      )
    }
  }

  /// Screen Recording state through CoreGraphics. Asking shows the system prompt the first time and
  /// returns at once; it does not wait for the user to flip the switch in System Settings.
  @MainActor
  final class MacScreenOCRPermission: ScreenOCRPermission {
    var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    func requestAccess() async -> Bool {
      if CGPreflightScreenCaptureAccess() { return true }
      return CGRequestScreenCaptureAccess()
    }
  }

  @MainActor
  final class MacScreenOCRSystemSettings: ScreenOCRSystemSettings {
    @discardableResult
    func openScreenRecordingSettings() -> Bool {
      NSWorkspace.shared.open(ScreenOCRServices.screenRecordingSettingsURL)
    }
  }

  /// A captured region. The pixels are dropped by ``release()``; they are never encoded or saved.
  final class MacScreenOCRImage: ScreenOCRImage {
    let pixelWidth: Int
    let pixelHeight: Int
    private let storage: Mutex<CGImage?>

    init(_ image: CGImage) {
      pixelWidth = image.width
      pixelHeight = image.height
      storage = Mutex(image)
    }

    /// The pixels, or `nil` once released.
    var cgImage: CGImage? {
      storage.withLock { $0 }
    }

    func release() {
      storage.withLock { $0 = nil }
    }
  }

  /// One still image of the selected rectangle through ScreenCaptureKit's single-shot capture.
  struct MacScreenOCRCapturer: ScreenOCRCapturer {
    func capture(_ selection: ScreenOCRSelection) async throws -> any ScreenOCRImage {
      try Task.checkCancellation()
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == selection.displayID })
        else {
          throw ScreenOCRFailure.noDisplay
        }
        // Whatever is left of the overlay must not end up in the picture.
        let overlayWindows = content.windows.filter {
          selection.excludedWindowIDs.contains(UInt32($0.windowID))
        }
        let filter = SCContentFilter(display: display, excludingWindows: overlayWindows)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(
          x: selection.sourceRect.x, y: selection.sourceRect.y,
          width: selection.sourceRect.width, height: selection.sourceRect.height)
        configuration.width = selection.pixelWidth
        configuration.height = selection.pixelHeight
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: configuration)
        try Task.checkCancellation()
        return MacScreenOCRImage(image)
      } catch let failure as ScreenOCRFailure {
        throw failure
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        let nsError = error as NSError
        throw ScreenOCRFailure.fromCapture(
          domain: nsError.domain, code: nsError.code, description: nsError.localizedDescription)
      }
    }
  }

  /// The existing on-device Vision recogniser, fed with the captured pixels directly.
  struct VisionScreenTextRecognizer: ScreenOCRRecognizer {
    func recognizeText(in image: any ScreenOCRImage, languages: [String]) async throws -> OCRResult
    {
      guard let cgImage = (image as? MacScreenOCRImage)?.cgImage else {
        throw OCRError.unreadableImage
      }
      return try await VisionTextRecognizer().recognizeText(in: cgImage, languages: languages)
    }
  }
#endif
