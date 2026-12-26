import Foundation

extension String {
  /// Makes text from Jira or an agent safe to show next to an **Approve** button or in a log.
  ///
  /// Removes control characters (terminal escapes) and invisible formatting characters.
  /// Bidirectional overrides could otherwise make a command read differently from what it does.
  public var sanitizedForDisplay: String {
    var scalars = String.UnicodeScalarView()
    for scalar in unicodeScalars {
      switch scalar.properties.generalCategory {
      case .control where scalar != "\n" && scalar != "\t": continue
      case .format where scalar != "\u{200D}": continue  // Keeps emoji sequences intact.
      default: scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  /// The first `limit` characters, with a visible marker when something was cut.
  public func truncated(to limit: Int, marker: String = "…") -> String {
    guard let end = index(startIndex, offsetBy: limit, limitedBy: endIndex), end < endIndex else {
      return self
    }
    return self[..<end] + marker
  }
}
