import Foundation

/// An error whose `description` is written for the user.
public protocol UserFacingError: Error, CustomStringConvertible {}

extension Error {
  /// Text to show in the notch. `localizedDescription` alone hides the text of Swift errors.
  public var userMessage: String {
    (self as? any UserFacingError)?.description ?? localizedDescription
  }
}
