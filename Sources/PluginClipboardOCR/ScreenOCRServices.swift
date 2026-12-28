import Foundation

/// A captured region held in memory only. Whoever receives one calls ``release()`` as soon as it
/// has read it; nothing writes it to disk.
protocol ScreenOCRImage: AnyObject, Sendable {
  var pixelWidth: Int { get }
  var pixelHeight: Int { get }
  /// Drops the pixels. Safe to call more than once.
  func release()
}

/// Reads the Screen Recording state and asks for it. Only the user's click may reach `requestAccess`.
@MainActor
protocol ScreenOCRPermission: AnyObject {
  /// Whether capture is allowed right now. It never prompts.
  var isGranted: Bool { get }
  /// Shows the system prompt the first time. It does not wait for the user to flip the switch in
  /// System Settings, so a `false` answer means "not yet".
  func requestAccess() async -> Bool
}

/// The full-screen overlay where the user drags a rectangle.
@MainActor
protocol ScreenOCRRegionSelector: AnyObject {
  /// Shows the overlay and returns the selection, or `nil` when the user cancels (Escape) or the
  /// overlay is dismissed. Also returns when the calling task is cancelled.
  func selectRegion(hidesFromScreenCapture: Bool) async -> ScreenOCRSelection?
  /// Closes the overlay at once and makes a pending ``selectRegion(hidesFromScreenCapture:)`` return.
  func dismiss()
}

/// Takes one still image of a selected region.
protocol ScreenOCRCapturer: Sendable {
  func capture(_ selection: ScreenOCRSelection) async throws -> any ScreenOCRImage
}

/// Reads text from a captured region on the device.
protocol ScreenOCRRecognizer: Sendable {
  func recognizeText(in image: any ScreenOCRImage, languages: [String]) async throws -> OCRResult
}

/// Opens the Screen Recording pane of System Settings.
@MainActor
protocol ScreenOCRSystemSettings: AnyObject {
  @discardableResult func openScreenRecordingSettings() -> Bool
}

/// Dependencies of "Recognize Text from Screen". Real ones live under `macOS/`.
struct ScreenOCRServices {
  var permission: any ScreenOCRPermission
  var selector: any ScreenOCRRegionSelector
  var capturer: any ScreenOCRCapturer
  var recognizer: any ScreenOCRRecognizer
  var systemSettings: any ScreenOCRSystemSettings
  /// The host's "Hide from screen capture" setting, read each time the overlay is shown.
  var hidesFromScreenCapture: @MainActor @Sendable () -> Bool
}

extension ScreenOCRServices {
  /// Deep link to Privacy & Security › Screen & System Audio Recording.
  static let screenRecordingSettingsURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
}
