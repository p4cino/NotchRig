import Foundation

/// Everything that can stop a screen recognition, as a message the user can act on.
enum ScreenOCRFailure: Error, Equatable, Sendable {
  /// Screen Recording is not allowed for Notch Hub.
  case permissionDenied
  /// The display the selection was made on is gone.
  case noDisplay
  case captureFailed(String)
  case noTextFound
  case recognitionFailed(String)

  /// ScreenCaptureKit reports a missing permission as `SCStreamError.userDeclined`.
  static let userDeclinedCaptureCode = -3801
  static let captureErrorDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"

  var message: String {
    switch self {
    case .permissionDenied:
      L10n.string(
        "Screen Recording is off for Notch Hub. Allow it in System Settings, then try again.")
    case .noDisplay:
      L10n.string("The display is no longer available.")
    case .captureFailed(let reason):
      L10n.format("Could not capture the screen: %@", reason)
    case .noTextFound:
      L10n.string("No text found in the selected area.")
    case .recognitionFailed(let reason):
      L10n.format("Text recognition failed: %@", reason)
    }
  }

  /// Maps an error raised by ScreenCaptureKit, given its domain, code and description.
  static func fromCapture(domain: String, code: Int, description: String) -> Self {
    if domain == captureErrorDomain, code == userDeclinedCaptureCode {
      return .permissionDenied
    }
    return .captureFailed(description)
  }

  /// Maps any error thrown while capturing or recognising. `nil` means the work was cancelled.
  static func map(_ error: any Error) -> Self? {
    if error is CancellationError { return nil }
    if let failure = error as? Self { return failure }
    if let ocr = error as? OCRError {
      switch ocr {
      case .noTextFound: return .noTextFound
      default: return .recognitionFailed(ocr.errorDescription ?? L10n.string("unknown error"))
      }
    }
    return .recognitionFailed(error.localizedDescription)
  }
}

/// Where a "Recognize Text from Screen" run is.
enum ScreenOCRState: Equatable, Sendable {
  case idle
  /// Waiting for the Screen Recording prompt the user's click caused.
  case requestingPermission
  /// The overlay is up and the user is dragging a rectangle.
  case selecting
  /// The region was captured and Vision is reading it.
  case recognizing
  case result(ScreenOCRText)
  case failed(ScreenOCRFailure)

  /// A run that can still be cancelled.
  var isBusy: Bool {
    switch self {
    case .requestingPermission, .selecting, .recognizing: true
    case .idle, .result, .failed: false
    }
  }
}
