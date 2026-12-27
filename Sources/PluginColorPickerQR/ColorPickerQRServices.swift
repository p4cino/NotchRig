import Foundation

/// Writes plain text to the clipboard on explicit user action.
@MainActor
public protocol ColorPickerQRPasteboardWriter: AnyObject {
  func copy(_ text: String)
}

/// Interactive screen color eyedropper (uses `NSColorSampler` on macOS).
@MainActor
public protocol ColorSampler: AnyObject {
  /// Returns the sampled color in sRGB, or `nil` if cancelled or non-convertible.
  func pickColor() async -> ColorValue?
}

/// Requests macOS Screen Recording permission lazily for QR scanning only.
@MainActor
public protocol ScreenCapturePermissionPrompt: AnyObject {
  func requestAccess() async -> Bool
}

/// Captures active displays and detects QR codes offline.
public protocol ScreenQRScanner: Sendable {
  func scanScreen() async throws -> [String]
}

/// Opens a strictly validated `http`/`https` URL on explicit user click.
@MainActor
public protocol ColorPickerQRURLOpener: AnyObject {
  func open(_ url: URL) -> Bool
}

/// Dependency bundle for `ColorPickerQRModel`.
@MainActor
public struct ColorPickerQRServices {
  public let pasteboard: any ColorPickerQRPasteboardWriter
  public let sampler: any ColorSampler
  public let permissionPrompt: any ScreenCapturePermissionPrompt
  public let scanner: any ScreenQRScanner
  public let urlOpener: any ColorPickerQRURLOpener
  public let now: () -> Date
  public let makeID: () -> UUID

  public init(
    pasteboard: any ColorPickerQRPasteboardWriter,
    sampler: any ColorSampler,
    permissionPrompt: any ScreenCapturePermissionPrompt,
    scanner: any ScreenQRScanner,
    urlOpener: any ColorPickerQRURLOpener,
    now: @escaping () -> Date = { Date() },
    makeID: @escaping () -> UUID = { UUID() }
  ) {
    self.pasteboard = pasteboard
    self.sampler = sampler
    self.permissionPrompt = permissionPrompt
    self.scanner = scanner
    self.urlOpener = urlOpener
    self.now = now
    self.makeID = makeID
  }
}
