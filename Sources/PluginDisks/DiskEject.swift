import Foundation

/// The result of asking macOS to eject one volume.
enum DiskEjectOutcome: Hashable, Sendable {
  /// The volume was unmounted and, if it has a device, ejected. The user may unplug it.
  case safeToRemove
  /// macOS refused. The text is what macOS said, never a guess.
  case failed(String)

  static let fallbackFailure = L10n.string("macOS could not eject this volume.")
  static let maxMessageLength = 200

  /// Maps what the ejector threw to text for the user.
  ///
  /// macOS does not name the process that keeps a volume busy through a public API, so the error's
  /// own description is all there is.
  static func failure(from error: any Error) -> Self {
    let nsError = error as NSError
    var message = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    if let reason = nsError.localizedFailureReason?.trimmingCharacters(in: .whitespacesAndNewlines),
      !reason.isEmpty, !message.localizedCaseInsensitiveContains(reason)
    {
      message = message.isEmpty ? reason : "\(message) \(reason)"
    }
    if message.isEmpty { message = fallbackFailure }
    if message.count > maxMessageLength {
      message = String(message.prefix(maxMessageLength - 1)) + "…"
    }
    return .failed(message)
  }
}

/// What the Eject button shows for one volume.
enum DiskEjectState: Hashable, Sendable {
  case ejecting
  case failed(String)
}

/// A message that stays after the volume itself is gone from the list.
struct DiskEjectNotice: Hashable, Sendable {
  let volumeName: String
  let text: String
  let isSuccess: Bool
}

/// Unmounts and ejects one volume, never forcibly. Implemented over `NSWorkspace` on macOS; tests
/// use a fake, so nothing real is ever ejected.
@MainActor
protocol DiskEjecting: AnyObject {
  /// Throws what macOS reports when the volume cannot be ejected, for example because a file on it
  /// is open.
  func eject(mountPath: String) async throws
}
